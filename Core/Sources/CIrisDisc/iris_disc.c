#include "iris_disc.h"
#include "commentary.h"
#include "iris_bdj.h"

#include <Libbluray/bluray.h>
#include <Libbluray/filesystem.h>
#include <Libbluray/keys.h>
#include <Libbluray/overlay.h>
#include <Libbluray/player_settings.h>

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/time.h>

enum {
    UNIT = 6144,                 // one aligned unit: 32 source packets
    RING = 8 << 20,
    READ_AHEAD = 1 << 20,        // small, so menus answer at once; sources do the buffering
    SEGMENTS = 64,
    COMMANDS = 32,
};
#define TIMELINE_START 900000    // 10 s, leaves room for frames before a clip's in-time
#define PTS_MASK 0x1ffffffffLL

typedef struct { int kind, a, b; int64_t value; } command;
enum { CMD_KEY, CMD_TAP, CMD_SEEK, CMD_CHAPTER };

/// One uninterrupted run of a clip, and where it sits on the stream's timeline.
typedef struct { uint32_t generation; int64_t base, title_start, item_start; iris_bookmark mark; } segment;

struct iris_disc {
    iris_io io;
    iris_bdj bdj;
    iris_events events;
    BLURAY *bd;
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t wake;
    int quit, use_vm;

    command commands[COMMANDS];
    int command_count;

    uint8_t *ring;
    size_t head, used;
    iris_mix mix;
    uint32_t generation, cancelled;
    int ended, reader_done;

    iris_state state;
    iris_bookmark resume;
    BLURAY_TITLE_INFO *info;     // disc thread writes under the lock
    segment segments[SEGMENTS];
    unsigned segment_count;

    // Disc thread only.
    int item, item_changed, playlist_changed, seeked;
    int audio_index, subtitle_index, subtitle_on;
    int64_t delta, base, next_base, clip_ref;
    int jump;                    // the viewer did something and no data has come since
    double still_until;

    uint32_t *plane, *front;
    int width, height, front_visible, plane_used;
};

static double now(void) {
    struct timeval t;
    gettimeofday(&t, NULL);
    return t.tv_sec + t.tv_usec / 1e6;
}

static void wait_ms(iris_disc *d, int ms) {
    struct timeval t;
    gettimeofday(&t, NULL);
    int64_t us = (int64_t)t.tv_usec + ms * 1000LL;
    struct timespec until = { t.tv_sec + us / 1000000, (us % 1000000) * 1000 };
    pthread_cond_timedwait(&d->wake, &d->lock, &until);
}

static void changed(iris_disc *d) { if (d->events.changed) d->events.changed(d->events.ctx); }

static void fail(iris_disc *d, const char *text) {
    pthread_mutex_lock(&d->lock);
    snprintf(d->state.error, sizeof d->state.error, "%s", text);
    pthread_mutex_unlock(&d->lock);
    changed(d);
}

// ---- files ----

typedef struct { iris_disc *disc; void *file; int64_t position, size; } file_state;

static void file_close(BD_FILE_H *h) {
    file_state *f = h->internal;
    f->disc->io.close(f->disc->io.ctx, f->file);
    free(f);
    free(h);
}
static int64_t file_seek(BD_FILE_H *h, int64_t offset, int32_t origin) {
    file_state *f = h->internal;
    int64_t to = origin == SEEK_SET ? offset : origin == SEEK_CUR ? f->position + offset : f->size + offset;
    if (to < 0) return -1;
    return f->position = to;
}
static int64_t file_tell(BD_FILE_H *h) { return ((file_state *)h->internal)->position; }
static int file_eof(BD_FILE_H *h) { file_state *f = h->internal; return f->position >= f->size; }
static int64_t file_read(BD_FILE_H *h, uint8_t *buffer, int64_t length) {
    file_state *f = h->internal;
    int64_t done = 0;
    while (done < length && f->position < f->size) {
        int64_t n = f->disc->io.read(f->disc->io.ctx, f->file, f->position, buffer + done, length - done);
        if (n < 0) return done ? done : -1;
        if (n == 0) break;
        done += n;
        f->position += n;
    }
    return done;
}
static BD_FILE_H *open_file(void *handle, const char *path) {
    iris_disc *d = handle;
    int64_t size = 0;
    void *file = d->io.open(d->io.ctx, path, &size);
    if (!file) return NULL;
    file_state *f = calloc(1, sizeof *f);
    BD_FILE_H *h = calloc(1, sizeof *h);
    *f = (file_state){ d, file, 0, size };
    *h = (BD_FILE_H){ f, file_close, file_seek, file_tell, file_eof, file_read, NULL };
    return h;
}

typedef struct { char *names, *next; } dir_state;

static void dir_close(BD_DIR_H *h) {
    dir_state *s = h->internal;
    free(s->names);
    free(s);
    free(h);
}
static int dir_read(BD_DIR_H *h, BD_DIRENT *entry) {
    dir_state *s = h->internal;
    char *name = strsep(&s->next, "\n");
    if (!name || !*name) return 1;
    snprintf(entry->d_name, sizeof entry->d_name, "%s", name);
    return 0;
}
static BD_DIR_H *open_dir(void *handle, const char *path) {
    iris_disc *d = handle;
    char *names = d->io.list(d->io.ctx, path);
    if (!names) return NULL;
    dir_state *s = calloc(1, sizeof *s);
    BD_DIR_H *h = calloc(1, sizeof *h);
    *s = (dir_state){ names, names };
    *h = (BD_DIR_H){ s, dir_close, dir_read };
    return h;
}

// ---- menu graphics ----

static uint8_t clamp(double v) { return v < 0 ? 0 : v > 255 ? 255 : (uint8_t)(v + 0.5); }

/// BT.709 limited range to premultiplied BGRA.
static uint32_t colour(BD_PG_PALETTE_ENTRY e) {
    double y = 1.16438 * (e.Y - 16), cr = e.Cr - 128.0, cb = e.Cb - 128.0, a = e.T / 255.0;
    uint32_t r = clamp(clamp(y + 1.79274 * cr) * a);
    uint32_t g = clamp(clamp(y - 0.21325 * cb - 0.53291 * cr) * a);
    uint32_t b = clamp(clamp(y + 2.11240 * cb) * a);
    return (uint32_t)e.T << 24 | r << 16 | g << 8 | b;
}

static void overlay(void *handle, const BD_OVERLAY *ov) {
    iris_disc *d = handle;
    if (ov && ov->plane != BD_OVERLAY_IG) return;
    pthread_mutex_lock(&d->lock);
    int flush = 0;
    if (!ov || ov->cmd == BD_OVERLAY_CLOSE) {
        free(d->plane); free(d->front);
        d->plane = d->front = NULL;
        d->width = d->height = d->plane_used = d->front_visible = 0;
        flush = 1;
    } else if (ov->cmd == BD_OVERLAY_INIT) {
        free(d->plane); free(d->front);
        d->width = ov->w; d->height = ov->h;
        d->plane = calloc((size_t)ov->w * ov->h, 4);
        d->front = calloc((size_t)ov->w * ov->h, 4);
        d->plane_used = d->front_visible = 0;
    } else if (d->plane) {
        size_t size = (size_t)d->width * d->height * 4;
        int fits = ov->x + ov->w <= d->width && ov->y + ov->h <= d->height;
        switch (ov->cmd) {
            case BD_OVERLAY_CLEAR:
            case BD_OVERLAY_HIDE:
                memset(d->plane, 0, size);
                d->plane_used = 0;
                if (ov->cmd == BD_OVERLAY_HIDE) { d->front_visible = 0; flush = 1; }
                break;
            case BD_OVERLAY_WIPE:
                if (fits) for (int y = 0; y < ov->h; y++) memset(d->plane + (size_t)(ov->y + y) * d->width + ov->x, 0, ov->w * 4u);
                break;
            case BD_OVERLAY_DRAW:
                if (fits && ov->palette && ov->img) {
                    uint32_t table[256];
                    for (int i = 0; i < 256; i++) table[i] = colour(ov->palette[i]);
                    const BD_PG_RLE_ELEM *run = ov->img;
                    size_t total = (size_t)ov->w * ov->h;
                    for (size_t at = 0; at < total; run++) {
                        uint32_t value = table[run->color & 0xff];
                        for (unsigned n = run->len; n && at < total; n--, at++)
                            d->plane[(ov->y + at / ov->w) * d->width + ov->x + at % ov->w] = value;
                    }
                    d->plane_used = 1;
                }
                break;
            case BD_OVERLAY_FLUSH:
                memcpy(d->front, d->plane, size);
                d->front_visible = d->plane_used;
                flush = 1;
                break;
        }
    }
    if (flush) d->state.overlay_serial++;
    pthread_mutex_unlock(&d->lock);
    if (flush) changed(d);
}

/// Java menus draw finished ARGB pictures instead of palette runs, on the same plane.
static void java_overlay(void *handle, const BD_ARGB_OVERLAY *ov) {
    iris_disc *d = handle;
    if (ov && ov->plane != BD_OVERLAY_IG) return;
    if (!ov || ov->cmd != BD_ARGB_OVERLAY_DRAW) {
        BD_OVERLAY same = { .plane = BD_OVERLAY_IG };
        if (ov) { same.cmd = ov->cmd; same.x = ov->x; same.y = ov->y; same.w = ov->w; same.h = ov->h; }
        overlay(d, ov ? &same : NULL);
        return;
    }
    pthread_mutex_lock(&d->lock);
    if (d->plane && ov->argb && ov->x + ov->w <= d->width && ov->y + ov->h <= d->height) {
        for (int y = 0; y < ov->h; y++) {
            const uint32_t *from = ov->argb + (size_t)y * ov->stride;
            uint32_t *to = d->plane + (size_t)(ov->y + y) * d->width + ov->x;
            for (int x = 0; x < ov->w; x++) {
                uint32_t p = from[x], a = p >> 24;
                to[x] = a == 255 ? p : a << 24 | ((p >> 16 & 255) * a + 127) / 255 << 16 | ((p >> 8 & 255) * a + 127) / 255 << 8 | ((p & 255) * a + 127) / 255;
            }
        }
        d->plane_used = 0;
        for (size_t i = 0, n = (size_t)d->width * d->height; i < n; i++) if (d->plane[i]) { d->plane_used = 1; break; }
    }
    pthread_mutex_unlock(&d->lock);
}

// ---- timeline ----

static const BLURAY_CLIP_INFO *clip(iris_disc *d) {
    return d->info && d->item >= 0 && (uint32_t)d->item < d->info->clip_count ? &d->info->clips[d->item] : NULL;
}

static void shift_timestamp(uint8_t *p, int64_t delta) {
    int64_t t = (int64_t)(p[0] >> 1 & 7) << 30 | p[1] << 22 | (p[2] >> 1) << 15 | p[3] << 7 | p[4] >> 1;
    t = (t + delta) & PTS_MASK;
    p[0] = (p[0] & 0xf1) | (t >> 30 & 7) << 1;
    p[1] = t >> 22; p[2] = (t >> 15 & 0x7f) << 1 | 1;
    p[3] = t >> 7;  p[4] = (t & 0x7f) << 1 | 1;
}

/// Every clip has its own clock. Moves PCR, PTS and DTS onto the stream's one
/// timeline, so loops and clip changes reach the decoder as ordinary video.
static void retime(uint8_t *unit, int length, int64_t delta) {
    for (uint8_t *s = unit; s + 192 <= unit + length; s += 192) {
        uint8_t *p = s + 4, *end = p + 188;
        if (p[0] != 0x47) continue;
        uint8_t *q = p + 4;
        if (p[3] & 0x20) {
            if (q[0] >= 7 && q[1] & 0x10) {
                int64_t pcr = (int64_t)q[2] << 25 | q[3] << 17 | q[4] << 9 | q[5] << 1 | q[6] >> 7;
                pcr = (pcr + delta) & PTS_MASK;
                q[2] = pcr >> 25; q[3] = pcr >> 17; q[4] = pcr >> 9; q[5] = pcr >> 1;
                q[6] = (q[6] & 0x7f) | (pcr & 1) << 7;
            }
            q += 1 + q[0];
        }
        if (!(p[1] & 0x40) || !(p[3] & 0x10) || q + 19 > end) continue;
        if (q[0] || q[1] || q[2] != 1 || (q[6] & 0xc0) != 0x80) continue;
        if (q[7] & 0x80) shift_timestamp(q + 9, delta);
        if ((q[7] & 0xc0) == 0xc0) shift_timestamp(q + 14, delta);
    }
}

static void ring_write(iris_disc *d, const uint8_t *data, size_t length) {
    pthread_mutex_lock(&d->lock);
    if (d->used + length <= RING) {
        size_t tail = (d->head + d->used) % RING, first = RING - tail < length ? RING - tail : length;
        memcpy(d->ring + tail, data, first);
        memcpy(d->ring, data + first, length - first);
        if (d->mix.lead && d->mix.playlist == d->state.playlist) {
            for (size_t i=0; i+192<=length; i+=192)
                mix_packet(&d->mix,data+i,d->ring,tail+i,RING,READ_AHEAD/2);
        } else mix_clear(&d->mix);
        d->used += length;
    }
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
}

/// Wraps one PSI table in source packets.
static void write_section(iris_disc *d, uint16_t pid, uint8_t *section, int length) {
    uint32_t crc = 0xffffffff;
    section[1] = 0xb0 | (length + 1) >> 8;      // the length counts from here, with the CRC
    section[2] = (uint8_t)(length + 1);
    for (int i = 0; i < length; i++) {
        crc ^= (uint32_t)section[i] << 24;
        for (int bit = 0; bit < 8; bit++) crc = crc & 0x80000000 ? crc << 1 ^ 0x04c11db7 : crc << 1;
    }
    for (int i = 0; i < 4; i++) section[length++] = (uint8_t)(crc >> (24 - 8 * i));
    for (int done = 0, counter = 0; done < length; counter++) {
        uint8_t packet[192];
        memset(packet, 0xff, sizeof packet);
        memset(packet, 0, 4);
        int at = 8;
        packet[4] = 0x47;
        packet[5] = (uint8_t)((done ? 0 : 0x40) | pid >> 8);
        packet[6] = (uint8_t)pid;
        packet[7] = 0x10 | (counter & 15);
        if (!done) packet[at++] = 0;
        int n = length - done < 192 - at ? length - done : 192 - at;
        memcpy(packet + at, section + done, (size_t)n);
        done += n;
        ring_write(d, packet, sizeof packet);
    }
}

/// Says which tracks follow, from the playlist. The disc repeats its own tables, but
/// after a jump the first picture would be gone before they come round.
static void announce_tracks(iris_disc *d) {
    const BLURAY_CLIP_INFO *c = clip(d);
    if (!c) return;
    uint8_t pat[32] = { 0x00, 0, 0, 0, 1, 0xc1, 0, 0, 0, 1, 0xe1, 0x00 };
    uint8_t pmt[1024] = { 0x02, 0, 0, 0, 1, 0xc1, 0, 0, 0xf0, 0x01, 0xf0, 6, 5, 4, 'H', 'D', 'M', 'V' };
    int at = 18;
    const struct { const BLURAY_STREAM_INFO *streams; int count; } groups[] = {
        { c->video_streams, c->video_stream_count },
        { c->audio_streams, c->audio_stream_count },
        { c->pg_streams, c->pg_stream_count },
    };
    int remaining = c->video_stream_count + c->audio_stream_count + c->pg_stream_count;
    for (int g = 0; g < 3; g++) for (int i = 0; i < groups[g].count && at + 9 <= (int)sizeof pmt; i++) {
        BLURAY_STREAM_INFO s = groups[g].streams[i];
        uint8_t entry[] = { s.coding_type, (uint8_t)(0xe0 | s.pid >> 8), (uint8_t)s.pid, 0xf0, 0 };
        memcpy(pmt + at, entry, sizeof entry);
        at += sizeof entry;
        remaining--;
        // ISO 639 descriptor. Reserve all remaining stream entries and the section CRC.
        if (g && s.lang[0] && s.lang[1] && s.lang[2] && at + 6 + remaining * 5 + 4 <= (int)sizeof pmt) {
            uint8_t descriptor[] = { 0x0a, 4, s.lang[0], s.lang[1], s.lang[2], 0 };
            pmt[at - 1] = sizeof descriptor;
            memcpy(pmt + at, descriptor, sizeof descriptor);
            at += sizeof descriptor;
        }
    }
    write_section(d, 0, pat, 12);
    write_section(d, 0x100, pmt, at);
}

static void begin_generation(iris_disc *d, int replace) {
    pthread_mutex_lock(&d->lock);
    // Without a jump the old stream plays out first, so the ring only ever holds one.
    while (!replace && d->generation && !d->reader_done && d->cancelled != d->generation && !d->quit && !d->command_count) {
        d->ended = 1;
        pthread_cond_broadcast(&d->wake);
        wait_ms(d, 100);
    }
    d->generation++;
    d->head = d->used = 0;
    mix_clear(&d->mix);
    d->ended = d->reader_done = 0;
    uint32_t generation = d->generation;
    int quit = d->quit;
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
    if (!quit) d->events.stream(d->events.ctx, generation, replace);
}

static void begin_segment(iris_disc *d, int64_t base) {
    const BLURAY_CLIP_INFO *c = clip(d);
    int64_t in = c ? (int64_t)c->in_time : 0, start = c ? (int64_t)c->start_time : 0;
    int64_t reference = in;
    if (d->seeked) {
        int64_t offset = (int64_t)bd_tell_time(d->bd) - start;
        if (offset > 0) reference = in + offset;
    }
    d->clip_ref = reference;
    d->base = base;
    d->delta = base - reference;
    pthread_mutex_lock(&d->lock);
    iris_bookmark mark = { d->state.title, d->state.playlist, d->item, c ? atoi(c->clip_id) : -1, 0 };
    d->segments[d->segment_count++ % SEGMENTS] = (segment){ d->generation, base, start + reference - in, start, mark };
    pthread_mutex_unlock(&d->lock);
    announce_tracks(d);
}

static void publish_tracks(iris_disc *d) {
    const BLURAY_CLIP_INFO *c = clip(d);
    int audio = -1, subtitle = -1, chinese = -1;
    for (int i = 0; c && i < c->pg_stream_count; i++) {
        const BLURAY_STREAM_INFO *s = &c->pg_streams[i];
        const char *lang = (const char *)s->lang;
        if (s->coding_type == BLURAY_STREAM_TYPE_SUB_PG &&
            (!strncasecmp(lang, "zho", 3) || !strncasecmp(lang, "zh", 3) || !strncasecmp(lang, "chi", 3) || !strncasecmp(lang, "cmn", 3))) {
            chinese = s->pid;
            break;
        }
    }
    if (c && d->audio_index >= 1 && d->audio_index <= c->audio_stream_count) audio = c->audio_streams[d->audio_index - 1].pid;
    if (c && d->subtitle_on && d->subtitle_index >= 1 && d->subtitle_index <= c->pg_stream_count) subtitle = c->pg_streams[d->subtitle_index - 1].pid;
    pthread_mutex_lock(&d->lock);
    d->state.audio_pid = audio;
    d->state.subtitle_pid = subtitle;
    d->state.chinese_pg_pid = chinese;
    pthread_mutex_unlock(&d->lock);
}

static int is_java(iris_disc *d, int title) {
    const BLURAY_DISC_INFO *i = bd_get_disc_info(d->bd);
    if (!i || !i->titles) return 0;
    const BLURAY_TITLE *t = title == BLURAY_TITLE_FIRST_PLAY ? i->first_play : title >= 0 && (uint32_t)title <= i->num_titles ? i->titles[title] : NULL;
    return t && t->bdj;
}

static void handle_event(iris_disc *d, BD_EVENT ev) {
    int value = (int)ev.param;
    int *field = NULL;
    switch (ev.event) {
        case BD_EVENT_TITLE: {
            int java = is_java(d, value);
            pthread_mutex_lock(&d->lock);
            d->state.java_title = java;
            d->state.title = value;
            pthread_mutex_unlock(&d->lock);
            changed(d);
            return;
        }
        case BD_EVENT_MENU:     field = &d->state.menu_visible; break;
        case BD_EVENT_POPUP:    field = &d->state.popup_available; break;
        case BD_EVENT_STILL:    field = &d->state.paused_by_disc; break;
        case BD_EVENT_PLAYLIST: {
            BLURAY_TITLE_INFO *info = bd_get_playlist_info(d->bd, ev.param, 0);
            pthread_mutex_lock(&d->lock);
            BLURAY_TITLE_INFO *old = d->info;
            d->info = info;
            d->playlist_changed = d->state.playlist == value ? 1 : 2;
            d->state.playlist = value;
            d->state.duration_ms = info ? (int64_t)(info->duration / 90) : 0;
            d->state.chapter_count = info ? (int)info->chapter_count : 0;
            pthread_mutex_unlock(&d->lock);
            if (old) bd_free_title_info(old);
            d->item = 0;
            // Java starts a playlist some time after the key that caused it, and always means it at once.
            if (d->state.java_title) d->jump = 1;
            changed(d);
            return;
        }
        case BD_EVENT_PLAYITEM:         d->item = value; d->item_changed = 1; return;
        case BD_EVENT_SEEK:             d->seeked = 1; return;
        case BD_EVENT_AUDIO_STREAM:     d->audio_index = value; publish_tracks(d); changed(d); return;
        case BD_EVENT_PG_TEXTST_STREAM: d->subtitle_index = value; publish_tracks(d); changed(d); return;
        case BD_EVENT_PG_TEXTST:        d->subtitle_on = value; publish_tracks(d); changed(d); return;
        case BD_EVENT_ENCRYPTED:        fail(d, "encrypted"); return;
        case BD_EVENT_ERROR:            fail(d, "navigation"); return;
        case BD_EVENT_READ_ERROR:       fail(d, "read"); return;
        case BD_EVENT_STILL_TIME:
            if (!d->state.still) {
                d->still_until = value ? now() + value : 0;
                pthread_mutex_lock(&d->lock);
                d->state.still = 1;
                d->ended = 1;            // the engine drains and holds the last picture
                pthread_cond_broadcast(&d->wake);
                pthread_mutex_unlock(&d->lock);
                changed(d);
            }
            return;
        default: return;
    }
    pthread_mutex_lock(&d->lock);
    *field = value;
    pthread_mutex_unlock(&d->lock);
    changed(d);
}

/// Data has come: turns the events before it into generations and segments.
static void settle(iris_disc *d) {
    int moved = d->playlist_changed || d->seeked;
    int jump = moved && d->jump;
    int restart = jump || d->playlist_changed == 2 || !d->generation || d->ended;
    if (restart) {
        begin_generation(d, jump);
        begin_segment(d, TIMELINE_START);
    } else if (moved || d->item_changed) {
        begin_segment(d, d->next_base);      // the finished clip's length says where
    }
    if (restart || moved || d->item_changed) publish_tracks(d);
    d->playlist_changed = d->item_changed = d->seeked = d->jump = 0;
}

/// Before the events of a read are applied: where the running clip ends.
static int64_t clip_end(iris_disc *d) {
    const BLURAY_CLIP_INFO *c = clip(d);
    return c ? d->base + (int64_t)c->out_time - d->clip_ref : d->base;
}

static void run_command(iris_disc *d, command c) {
    static const uint32_t keys[] = { BD_VK_UP, BD_VK_DOWN, BD_VK_LEFT, BD_VK_RIGHT, BD_VK_ENTER, BD_VK_POPUP };
    switch (c.kind) {
        case CMD_KEY:
            if (c.a == IRIS_KEY_TOP_MENU) bd_menu_call(d->bd, -1);
            else if (c.a >= IRIS_KEY_0 && c.a <= IRIS_KEY_9)
                bd_user_input(d->bd, -1, BD_VK_0 + c.a - IRIS_KEY_0);
            else if (c.a >= IRIS_KEY_RED && c.a <= IRIS_KEY_BLUE)
                bd_user_input(d->bd, -1, BD_VK_RED + c.a - IRIS_KEY_RED);
            else if ((unsigned)c.a < sizeof(keys) / sizeof(keys[0])) bd_user_input(d->bd, -1, keys[c.a]);
            break;
        case CMD_TAP: {
            // BD-J does not report hit testing. Keep transparent space usable for player controls.
            int hit = 1;
            if (d->state.java_title) {
                pthread_mutex_lock(&d->lock);
                hit = d->front_visible && (unsigned)c.a < d->width && (unsigned)c.b < d->height &&
                      (d->front[(size_t)c.b * d->width + c.a] >> 24);
                pthread_mutex_unlock(&d->lock);
            }
            if (hit && bd_mouse_select(d->bd, -1, (uint16_t)c.a, (uint16_t)c.b) >= !d->state.java_title)
                bd_user_input(d->bd, -1, BD_VK_MOUSE_ACTIVATE);
            else {
                pthread_mutex_lock(&d->lock);
                d->state.missed_taps++;
                pthread_mutex_unlock(&d->lock);
                changed(d);
            }
            break;
        }
        case CMD_SEEK:    bd_seek_time(d->bd, (uint64_t)c.value * 90); d->seeked = 1; break;
        case CMD_CHAPTER: bd_seek_chapter(d->bd, (unsigned)c.a); d->seeked = 1; break;
    }
    d->jump = 1;
}

static void *disc_thread(void *argument) {
    iris_disc *d = argument;
    uint8_t unit[UNIT];
    int idle_reads = 0;

    iris_bdj_bind(&d->bdj);
    if (!bd_open_files(d->bd, d, open_dir, open_file)) { fail(d, "open"); return NULL; }
    const BLURAY_DISC_INFO *disc = bd_get_disc_info(d->bd);
    if (!disc || !disc->bluray_detected) { fail(d, "open"); return NULL; }
    bd_register_overlay_proc(d->bd, d, overlay);
    bd_register_argb_overlay_proc(d->bd, d, java_overlay, NULL);
    BD_EVENT ev = {0};
    bd_get_event(d->bd, &ev);            // turns the event queue on
    // Often only the menu needs Java and the disc opens without it, then gets stuck.
    int java = disc->bdj_detected && !disc->bdj_handled && !(disc->first_play_supported && disc->top_menu_supported);
    d->use_vm = !java && !disc->no_menu_support && bd_play(d->bd);
    // Use the disc's own navigation so the following items and menus still work.
    if (d->use_vm && d->resume.title > 0 && (unsigned)d->resume.title <= disc->num_titles &&
        !is_java(d, d->resume.title)) {
        bd_play_title(d->bd, (unsigned)d->resume.title);
    }
    if (!d->use_vm) {
main_title_fallback:
        java = disc->bdj_detected;
        int count = (int)bd_get_titles(d->bd, TITLES_RELEVANT, 0);
        int main_title = count > 0 ? bd_get_main_title(d->bd) : -1;
        if (main_title < 0 || !bd_select_title(d->bd, (uint32_t)main_title)) { fail(d, "open"); return NULL; }
        while (bd_get_event(d->bd, &ev) && ev.event != BD_EVENT_NONE)      // drop the failed menu's errors
            if (ev.event == BD_EVENT_PLAYLIST || ev.event == BD_EVENT_PLAYITEM) handle_event(d, ev);
        d->audio_index = 1;
    }
    pthread_mutex_lock(&d->lock);
    d->state.has_menus = d->use_vm;
    d->state.java_menus = java;
    pthread_mutex_unlock(&d->lock);
    changed(d);

    for (;;) {
        pthread_mutex_lock(&d->lock);
        while (!d->quit && !d->command_count && d->used >= READ_AHEAD && !d->jump && d->cancelled != d->generation) wait_ms(d, 200);
        command batch[COMMANDS];
        int count = d->command_count, quit = d->quit;
        memcpy(batch, d->commands, sizeof(command) * (size_t)count);
        d->command_count = 0;
        pthread_mutex_unlock(&d->lock);
        if (quit) break;
        if (d->use_vm && d->bdj.failed) {
            // Only this thread changes navigation mode. The Java worker has stopped calling the player.
            d->use_vm = 0;
            d->jump = 1;
            overlay(d, NULL);
            pthread_mutex_lock(&d->lock);
            d->state.has_menus = d->state.java_title = d->state.menu_visible = d->state.popup_available = d->state.paused_by_disc = 0;
            pthread_mutex_unlock(&d->lock);
            goto main_title_fallback;
        }
        for (int i = 0; i < count; i++) run_command(d, batch[i]);

        if (!d->playlist_changed && !d->item_changed && !d->seeked) d->next_base = clip_end(d);
        ev.event = BD_EVENT_NONE;
        int length = d->use_vm ? bd_read_ext(d->bd, unit, UNIT, &ev) : bd_read(d->bd, unit, UNIT);
        int idle = length <= 0;
        do {
            if (ev.event == BD_EVENT_NONE) continue;
            if (ev.event != BD_EVENT_IDLE && ev.event != BD_EVENT_STILL_TIME && ev.event != BD_EVENT_END_OF_TITLE) idle = 0;
            handle_event(d, ev);
        } while (bd_get_event(d->bd, &ev) && ev.event != BD_EVENT_NONE);
        idle_reads = idle ? idle_reads + 1 : 0;

        if (length > 0) {
            iris_bookmark m = d->resume;
            if (m.playlist >= 0 && d->state.playlist == m.playlist && d->state.title == m.title) {
                d->resume.playlist = -1;
                if (d->info && (unsigned)m.item < d->info->clip_count && m.elapsed_ms >= 0) {
                    const BLURAY_CLIP_INFO *part = &d->info->clips[m.item];
                    if (atoi(part->clip_id) == m.clip && (uint64_t)m.elapsed_ms < (part->out_time - part->in_time) / 90) {
                        uint64_t target = part->start_time + (uint64_t)m.elapsed_ms * 90;
                        if (bd_seek_time(d->bd, target) >= 0) {
                            d->seeked = d->jump = 1;
                            continue; // never publish pre-seek data
                        }
                    }
                }
            }
            settle(d);
            retime(unit, length, d->delta);
            pthread_mutex_lock(&d->lock);
            d->state.still = 0;
            pthread_mutex_unlock(&d->lock);
            ring_write(d, unit, (size_t)length);
        } else if (idle) {
            pthread_mutex_lock(&d->lock);
            int skip = d->state.still && d->still_until > 0 && now() >= d->still_until;
            // Loops pass through one empty read; a second means nothing follows.
            if (idle_reads == 2) { d->ended = 1; pthread_cond_broadcast(&d->wake); }
            if (!d->quit && !d->command_count && !skip) wait_ms(d, 40);
            pthread_mutex_unlock(&d->lock);
            if (skip) { d->still_until = 0; bd_read_skip_still(d->bd); }
        }
    }
    return NULL;
}

// ---- public ----

iris_disc *iris_disc_open(iris_io io, iris_events events, const char *language, const char *assets, iris_bookmark resume) {
    iris_disc *d = calloc(1, sizeof *d);
    d->resume = resume;
    d->io = io;
    d->bdj.io = io;
    atomic_init(&d->bdj.failed, 0);
    d->bdj.assets = assets ? strdup(assets) : NULL;
    d->events = events;
    d->ring = malloc(RING);
    d->bd = bd_init();
    d->state.title = d->state.playlist = d->state.audio_pid = d->state.subtitle_pid = d->state.chinese_pg_pid = -1;
    d->base = TIMELINE_START;
    pthread_mutex_init(&d->lock, NULL);
    pthread_cond_init(&d->wake, NULL);
    // Subtitles go to the engine, which has the exact video clock.
    bd_set_player_setting(d->bd, BLURAY_PLAYER_SETTING_DECODE_PG, 0);
    if (language && *language) {
        bd_set_player_setting_str(d->bd, BLURAY_PLAYER_SETTING_MENU_LANG, language);
        bd_set_player_setting_str(d->bd, BLURAY_PLAYER_SETTING_PG_LANG, language);
    }
    if (pthread_create(&d->thread, NULL, disc_thread, d)) { d->thread = 0; fail(d, "open"); }
    return d;
}

void iris_disc_stop(iris_disc *d) {
    pthread_mutex_lock(&d->lock);
    d->quit = 1;
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
}

void iris_disc_close(iris_disc *d) {
    if (!d) return;
    iris_disc_stop(d);
    if (d->thread) pthread_join(d->thread, NULL);
    bd_register_overlay_proc(d->bd, NULL, NULL);
    bd_register_argb_overlay_proc(d->bd, NULL, NULL, NULL);
    if (d->info) bd_free_title_info(d->info);
    bd_close(d->bd);
    free(d->bdj.assets);
    pthread_mutex_destroy(&d->lock);
    pthread_cond_destroy(&d->wake);
    free(d->plane); free(d->front); free(d->ring); free(d);
}

static void send(iris_disc *d, command c) {
    pthread_mutex_lock(&d->lock);
    if (d->command_count < COMMANDS) d->commands[d->command_count++] = c;
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
}
void iris_disc_key(iris_disc *d, iris_key key) { send(d, (command){ CMD_KEY, key, 0, 0 }); }
void iris_disc_tap(iris_disc *d, int x, int y) { send(d, (command){ CMD_TAP, x, y, 0 }); }
void iris_disc_seek(iris_disc *d, int64_t ms) { send(d, (command){ CMD_SEEK, 0, 0, ms < 0 ? 0 : ms }); }
void iris_disc_chapter(iris_disc *d, int index) { send(d, (command){ CMD_CHAPTER, index, 0, 0 }); }

int64_t iris_disc_stream_read(iris_disc *d, uint32_t generation, uint8_t *buffer, int64_t length) {
    int64_t result = 0;
    pthread_mutex_lock(&d->lock);
    while (!d->quit && d->generation == generation && d->cancelled != generation) {
        size_t available = d->used - (d->ended ? 0 : d->mix.held);
        if (available) {
            size_t n = (size_t)length < available ? (size_t)length : available;
            if (n > RING - d->head) n = RING - d->head;
            memcpy(buffer, d->ring + d->head, n);
            d->head = (d->head + n) % RING;
            d->used -= n;
            if (d->ended) mix_clear(&d->mix);
            result = (int64_t)n;
            break;
        }
        if (d->ended) { d->reader_done = 1; break; }
        pthread_cond_wait(&d->wake, &d->lock);
    }
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
    return result;
}

void iris_disc_stream_cancel(iris_disc *d, uint32_t generation) {
    pthread_mutex_lock(&d->lock);
    if (generation == d->generation) d->cancelled = generation;
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
}

void iris_disc_get_state(iris_disc *d, iris_state *state) {
    pthread_mutex_lock(&d->lock);
    *state = d->state;
    // libbluray keeps MENU set even after a Java title clears its graphics.
    if (state->java_title) state->menu_visible = d->front_visible;
    pthread_mutex_unlock(&d->lock);
}

int iris_disc_single_clip(iris_disc *d, int playlist) {
    int id = -1;
    pthread_mutex_lock(&d->lock);
    if (d->info && d->state.playlist == playlist && d->info->clip_count == 1)
        id = atoi(d->info->clips[0].clip_id);
    pthread_mutex_unlock(&d->lock);
    return id;
}

int iris_disc_preview_clip(iris_disc *d, int playlist, double seconds, double *pts, double *fraction) {
    int id = -1;
    pthread_mutex_lock(&d->lock);
    if (d->info && d->state.playlist == playlist) {
        for (uint32_t i = 0; i < d->info->clip_count; i++) {
            const BLURAY_CLIP_INFO *part = &d->info->clips[i];
            double elapsed = seconds * 90000 - part->start_time;
            if (part->out_time <= part->in_time || elapsed < 0 || elapsed >= part->out_time - part->in_time) continue;
            id = atoi(part->clip_id);
            *pts = (part->in_time + elapsed) / 90000;
            *fraction = elapsed / (part->out_time - part->in_time);
            break;
        }
    }
    pthread_mutex_unlock(&d->lock);
    return id;
}

int64_t iris_disc_chapter_start(iris_disc *d, int index) {
    pthread_mutex_lock(&d->lock);
    int64_t start = d->info && index >= 0 && (uint32_t)index < d->info->chapter_count ? (int64_t)(d->info->chapters[index].start / 90) : -1;
    pthread_mutex_unlock(&d->lock);
    return start;
}

int64_t iris_disc_title_time(iris_disc *d, uint32_t generation, double seconds, double *offset, iris_bookmark *mark) {
    int64_t t = (int64_t)(seconds * 90000), result = -1;
    pthread_mutex_lock(&d->lock);
    unsigned count = d->segment_count < SEGMENTS ? d->segment_count : SEGMENTS;
    for (unsigned i = 1; i <= count; i++) {
        segment s = d->segments[(d->segment_count - i) % SEGMENTS];
        if (s.generation != generation) continue;
        if (offset) *offset = (s.base - s.title_start) / 90000.0;
        int64_t time = s.title_start + t - s.base;
        if (mark) {
            *mark = s.mark;
            mark->elapsed_ms = (time - s.item_start) / 90;
        }
        result = time > 0 ? time / 90 : 0;
        if (t >= s.base) break;
    }
    pthread_mutex_unlock(&d->lock);
    return result;
}

int iris_disc_copy_overlay(iris_disc *d, uint32_t *pixels, int *width, int *height) {
    pthread_mutex_lock(&d->lock);
    int visible = d->front && d->front_visible;
    if (visible && pixels && *width == d->width && *height == d->height) memcpy(pixels, d->front, (size_t)d->width * d->height * 4);
    *width = d->width;
    *height = d->height;
    pthread_mutex_unlock(&d->lock);
    return visible;
}

void iris_disc_mix(iris_disc *d,int playlist,int lead,int bed,float level) {
    pthread_mutex_lock(&d->lock);
    iris_mix *m = &d->mix;
    if (m->playlist != playlist || m->lead != lead || m->bed != bed) {
        memset(m,0,sizeof(*m));
        m->playlist = playlist;
        m->lead = lead;
        m->bed = bed;
        m->gain = level/2;
    }
    m->level = level;
    pthread_cond_broadcast(&d->wake);
    pthread_mutex_unlock(&d->lock);
}

unsigned iris_disc_pairs(iris_disc *d) {
    pthread_mutex_lock(&d->lock);
    unsigned n = d->mix.mixed;
    pthread_mutex_unlock(&d->lock);
    return n;
}
