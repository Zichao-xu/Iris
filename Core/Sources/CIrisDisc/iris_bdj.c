// Java (BD-J) menus for libbluray without a Java VM.
//
// libbluray reaches Java through five functions of its bdj.c. libbluray.a keeps them in
// their own object file, so defining them here replaces that file at link time and
// libbluray itself stays as it is. They run Seikou's Java machine in a JavaScript engine.
#include "iris_bdj.h"

#include <JavaScriptCore/JavaScriptCore.h>
#include <Libbluray/bluray.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <limits.h>

// libbluray's own interface to its Java layer (bluray_internal.h, bdj/bdj.h of 1.4.0).
typedef struct bdjava_s BDJAVA;
int      bd_play_title_internal(BLURAY *, unsigned title);
int      bd_play_playlist_at(BLURAY *, int playlist, int item, int mark, int64_t time);
int      bd_bdj_seek(BLURAY *, int item, int mark, int64_t time);
uint32_t bd_reg_read(BLURAY *, int psr, int reg);
int      bd_reg_write(BLURAY *, int psr, int reg, uint32_t value, uint32_t psr_mask);
uint64_t bd_get_uo_mask(BLURAY *);
void     bd_set_bdj_uo_mask(BLURAY *, unsigned mask);
void     bd_set_bdj_kit(BLURAY *, int mask);
int      bd_bdj_sound_effect(BLURAY *, int id);
int      bd_set_virtual_package(BLURAY *, const char *path, int backup);
void     bd_select_rate(BLURAY *, float rate, int reason);
void     bd_bdj_osd_cb(BLURAY *, const unsigned *img, int w, int h, int x0, int y0, int x1, int y1);

typedef struct { unsigned ev, param; } event;
struct bdjava_s {
    BLURAY *bd;
    iris_bdj *context;
    char disc_id[64];
    pthread_t thread;
    pthread_mutex_t lock;
    pthread_cond_t wake;
    event *events;
    int count, room, quit;
};

static _Thread_local iris_bdj *current;
void iris_bdj_bind(iris_bdj *context) { current = context; }

// ---- what the script calls ----

#define NATIVE(name) static JSValueRef name(JSContextRef c, JSObjectRef f, JSObjectRef t, size_t n, const JSValueRef a[], JSValueRef *x)
#define J ((BDJAVA *)JSObjectGetPrivate(t))
#define NUM(i) (n > (i) ? JSValueToNumber(c, a[i], NULL) : 0)
#define INT(i) ((int)(int64_t)NUM(i))
#define RETURN(v) return JSValueMakeNumber(c, (double)(v))

static char *copy_string(JSContextRef c, JSValueRef v) {
    if (!v || JSValueIsNull(c, v)) return NULL;
    JSStringRef s = JSValueToStringCopy(c, v, NULL);
    if (!s) return NULL;
    size_t size = JSStringGetMaximumUTF8CStringSize(s);
    char *text = malloc(size);
    if (!text) { JSStringRelease(s); return NULL; }
    JSStringGetUTF8CString(s, text, size);
    JSStringRelease(s);
    return text;
}
static JSValueRef make_string(JSContextRef c, const char *text) {
    JSStringRef s = JSStringCreateWithUTF8CString(text);
    JSValueRef v = JSValueMakeString(c, s);
    JSStringRelease(s);
    return v;
}
static void release_bytes(void *p, void *ctx) { free(p); }
static JSValueRef make_bytes(JSContextRef c, void *p, size_t size) {
    return JSObjectMakeArrayBufferWithBytesNoCopy(c, p, size, release_bytes, NULL, NULL);
}
static double monotonic(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }

NATIVE(n_now) { RETURN(monotonic()); }
NATIVE(n_wall) { struct timeval v; gettimeofday(&v, NULL); RETURN(v.tv_sec * 1000.0 + v.tv_usec / 1000); }
NATIVE(n_log) {
    char *s = copy_string(c, a[0]);
    if (s && getenv("IRIS_LOG")) fprintf(stderr, "[BD-J] %s\n", s);
    free(s);
    return JSValueMakeUndefined(c);
}
static void *load(BDJAVA *j, const char *name, size_t *size) {
    char path[PATH_MAX];
    if (!name || strchr(name, '/') || snprintf(path, sizeof path, "%s/%s", j->context->assets, name) >= sizeof path) return NULL;
    FILE *file = fopen(path, "rb");
    if (!file) return NULL;
    char *data = NULL;
    if (!fseek(file, 0, SEEK_END)) {
        long length = ftell(file);
        rewind(file);
        if (length > 0 && (data = malloc(length + 1))) {
            if (fread(data, 1, length, file) != (size_t)length) { free(data); data = NULL; }
            else { data[length] = 0; *size = length; }
        }
    }
    fclose(file);
    return data;
}
NATIVE(n_asset) {
    char *name = copy_string(c, a[0]);
    size_t size = 0;
    void *data = load(J, name, &size);
    free(name);
    return data ? make_bytes(c, data, size) : JSValueMakeNull(c);
}

typedef struct { char *data; size_t used, room; } text;
static void add(text *t, const char *format, ...) {
    va_list v;
    for (;;) {
        va_start(v, format);
        int n = vsnprintf(t->data ? t->data + t->used : NULL, t->room - t->used, format, v);
        va_end(v);
        if (t->data && t->used + (size_t)n < t->room) { t->used += (size_t)n; return; }
        t->room = t->room * 2 + (size_t)n + 256;
        t->data = realloc(t->data, t->room);
    }
}
static void walk(iris_io source, text *out, const char *dir) {
    char *names = source.list(source.ctx, dir), *rest = names, *name;
    if (!names) return;
    while ((name = strsep(&rest, "\n"))) {
        if (!*name || strchr(name, '/') || !strcmp(name, ".") || !strcmp(name, "..") || !strcmp(name, "BACKUP")) continue;
        char path[1024];
        if (snprintf(path, sizeof path, "%s/%s", dir, name) >= sizeof path) continue;
        if (strchr(name, '.')) add(out, "%s\n", path); else walk(source, out, path);
    }
    free(names);
}
NATIVE(n_paths) {
    text out = {0};
    add(&out, "%s", "");
    walk(J->context->io, &out, "BDMV");
    walk(J->context->io, &out, "CERTIFICATE");
    JSValueRef v = make_string(c, out.data);
    free(out.data);
    return v;
}
static int disc_path(const char *p) {
    return p && (!strncmp(p,"BDMV/",5) || !strncmp(p,"CERTIFICATE/",12)) && !strstr(p,"/../") && !strchr(p, '\\');
}
NATIVE(n_size) {
    iris_io source = J->context->io;
    char *path = copy_string(c, a[0]);
    int64_t size = 0;
    void *file = disc_path(path) ? source.open(source.ctx, path, &size) : NULL;
    if (file) source.close(source.ctx, file);
    free(path);
    RETURN(size);
}
NATIVE(n_read) {
    iris_io source = J->context->io;
    char *path = copy_string(c, a[0]);
    int64_t size = 0, offset = (int64_t)NUM(1), length = (int64_t)NUM(2), done = 0;
    void *file = disc_path(path) ? source.open(source.ctx, path, &size) : NULL;
    free(path);
    if (!file || offset < 0 || offset >= size || length < 0) length = 0;
    else if (length > size - offset) length = size - offset;
    uint8_t *data = malloc((size_t)length + 1);
    if (!data) { if (file) source.close(source.ctx, file); return JSValueMakeNull(c); }
    while (file && done < length) {
        int64_t got = source.read(source.ctx, file, offset + done, data + done, length - done);
        if (got <= 0) break;
        done += got;
    }
    if (file) source.close(source.ctx, file);
    return make_bytes(c, data, (size_t)done);
}

static void add_title(text *o, const BLURAY_TITLE *t, unsigned number) {
    if (!t) { add(o, "null"); return; }
    add(o, "{\"number\":%u,\"objectType\":\"%s\",\"playbackType\":%d,", number, t->bdj ? "bdj" : "hdmv", t->interactive + 2 * t->bdj);
    if (t->bdj) add(o, "\"bdjoName\":\"%05u\",\"hdmvObjectId\":null}", t->id_ref);
    else add(o, "\"bdjoName\":null,\"hdmvObjectId\":%u}", t->id_ref);
}
NATIVE(n_titles) {
    const BLURAY_DISC_INFO *d = bd_get_disc_info(J->bd);
    text o = {0};
    add(&o, "[");
    for (unsigned i = 0; i <= d->num_titles; i++) { add_title(&o, d->titles[i], i); add(&o, ","); }
    add_title(&o, d->first_play, 0xffff);
    add(&o, "]");
    JSValueRef v = make_string(c, o.data);
    free(o.data);
    return v;
}
static void add_streams(text *o, const char *name, const BLURAY_STREAM_INFO *s, int count, int last) {
    add(o, "\"%s\":[", name);
    for (int i = 0; i < count; i++)
        add(o, "%s{\"codingType\":%u,\"format\":%u,\"rate\":%u,\"charCode\":%u,\"lang\":\"%.3s\",\"pid\":%u,\"aspect\":%u,\"subpathId\":%d}",
            i ? "," : "", s[i].coding_type, s[i].format, s[i].rate, s[i].char_code, (const char *)s[i].lang, s[i].pid, s[i].aspect, (int8_t)s[i].subpath_id);
    add(o, last ? "]" : "],");
}
NATIVE(n_playlist) {
    BLURAY_TITLE_INFO *p = bd_get_playlist_info(J->bd, (uint32_t)INT(0), 0);
    if (!p) return JSValueMakeNull(c);
    text o = {0};
    add(&o, "{\"playlist\":%u,\"durationTicks\":%llu,\"angleCount\":%u,\"marks\":[", p->playlist, p->duration, p->angle_count);
    for (unsigned i = 0; i < p->mark_count; i++)
        add(&o, "%s{\"type\":%d,\"playItem\":%u,\"startTicks\":%llu}", i ? "," : "", p->marks[i].type, p->marks[i].clip_ref, p->marks[i].start);
    add(&o, "],\"clips\":[");
    for (unsigned i = 0; i < p->clip_count; i++) {
        const BLURAY_CLIP_INFO *k = &p->clips[i];
        add(&o, "%s{\"clipId\":\"%.5s\",\"inTicks\":%llu,\"outTicks\":%llu,", i ? "," : "", k->clip_id, k->in_time, k->out_time);
        add_streams(&o, "videoStreams", k->video_streams, k->video_stream_count, 0);
        add_streams(&o, "audioStreams", k->audio_streams, k->audio_stream_count, 0);
        add_streams(&o, "pgStreams", k->pg_streams, k->pg_stream_count, 0);
        add_streams(&o, "igStreams", k->ig_streams, k->ig_stream_count, 0);
        add_streams(&o, "secondaryAudioStreams", k->sec_audio_streams, k->sec_audio_stream_count, 0);
        add_streams(&o, "secondaryVideoStreams", k->sec_video_streams, k->sec_video_stream_count, 1);
        add(&o, "}");
    }
    add(&o, "]}");
    bd_free_title_info(p);
    JSValueRef v = make_string(c, o.data);
    free(o.data);
    return v;
}

static void trace(const char *what, int a, int b) { if (getenv("IRIS_LOG")) fprintf(stderr, "[java->player] %s %d (%d)\n", what, a, b); }
NATIVE(n_selectTitle) { trace("selectTitle", INT(0), 0); RETURN(bd_play_title_internal(J->bd, (unsigned)INT(0))); }
NATIVE(n_selectPlaylist) { int r = bd_play_playlist_at(J->bd, INT(0), INT(1), INT(2), (int64_t)NUM(3)); trace("selectPlaylist", INT(0), r); RETURN(r); }
NATIVE(n_seek) { RETURN(bd_bdj_seek(J->bd, INT(0), INT(1), (int64_t)NUM(2))); }
NATIVE(n_selectAngle) { RETURN(bd_select_angle(J->bd, (unsigned)INT(0) - 1)); }
NATIVE(n_selectRate) { bd_select_rate(J->bd, (float)NUM(0), INT(1)); RETURN(1); }
NATIVE(n_tellTime) { RETURN(bd_tell_time(J->bd)); }
NATIVE(n_readReg) { RETURN(bd_reg_read(J->bd, INT(0), INT(1))); }
NATIVE(n_writeReg) { RETURN(bd_reg_write(J->bd, INT(0), INT(1), (uint32_t)INT(2), (uint32_t)INT(3))); }
NATIVE(n_uoMask) { char s[24]; snprintf(s, sizeof s, "%llu", bd_get_uo_mask(J->bd)); return make_string(c, s); }
NATIVE(n_setUoMask) { bd_set_bdj_uo_mask(J->bd, (unsigned)INT(0)); RETURN(0); }
NATIVE(n_setKeyInterest) { bd_set_bdj_kit(J->bd, INT(0)); RETURN(0); }
NATIVE(n_soundEffect) { RETURN(bd_bdj_sound_effect(J->bd, INT(0))); }
// Disc code cannot mount virtual packages from the host filesystem.
NATIVE(n_virtualPackage) { RETURN(-1); }
NATIVE(n_graphic) {
    int w = INT(0), h = INT(1), x0 = INT(3), y0 = INT(4), x1 = INT(5), y1 = INT(6);
    if (JSValueIsNull(c, a[2])) {
        bd_bdj_osd_cb(J->bd, NULL, w, h, 0, 0, 0, 0);
        RETURN(0);
    }
    if (w <= 0 || h <= 0 || x0 < 0 || y0 < 0 || x1 < x0 || y1 < y0 || x1 >= w || y1 >= h) RETURN(0);
    JSObjectRef array = JSValueToObject(c, a[2], NULL);
    if (!array || JSObjectGetTypedArrayByteLength(c, array, NULL) < (size_t)w * h * 4) RETURN(0);
    size_t offset = JSObjectGetTypedArrayByteOffset(c, array, NULL);
    const uint8_t *pixels = JSObjectGetTypedArrayBytesPtr(c, array, NULL);
    if (!pixels) RETURN(0);
    pixels += offset;
    bd_bdj_osd_cb(J->bd, (const unsigned *)pixels, w, h, x0, y0, x1, y1);
    RETURN(0);
}

static const JSStaticFunction functions[] = {
    { "now", n_now, 0 }, { "wallClock", n_wall, 0 }, { "log", n_log, 0 }, { "asset", n_asset, 0 }, { "paths", n_paths, 0 },
    { "size", n_size, 0 }, { "read", n_read, 0 }, { "titles", n_titles, 0 }, { "playlist", n_playlist, 0 },
    { "selectTitle", n_selectTitle, 0 }, { "selectPlaylist", n_selectPlaylist, 0 }, { "seek", n_seek, 0 },
    { "selectAngle", n_selectAngle, 0 }, { "selectRate", n_selectRate, 0 }, { "tellTime", n_tellTime, 0 },
    { "readReg", n_readReg, 0 }, { "writeReg", n_writeReg, 0 }, { "uoMask", n_uoMask, 0 }, { "setUoMask", n_setUoMask, 0 },
    { "setKeyInterest", n_setKeyInterest, 0 }, { "soundEffect", n_soundEffect, 0 }, { "virtualPackage", n_virtualPackage, 0 },
    { "graphic", n_graphic, 0 }, { 0 },
};

// ---- the engine's thread ----

static double call(JSContextRef c, JSObjectRef bdj, const char *name, int count, const JSValueRef *args) {
    JSValueRef error = NULL;
    JSStringRef key = JSStringCreateWithUTF8CString(name);
    JSObjectRef f = JSValueToObject(c, JSObjectGetProperty(c, bdj, key, NULL), NULL);
    JSStringRelease(key);
    if (!f || !JSObjectIsFunction(c, f)) return -1;
    JSValueRef v = JSObjectCallAsFunction(c, f, bdj, (size_t)count, args, &error);
    if (error) { char *s = copy_string(c, error); fprintf(stderr, "[script] %s: %s\n", name, s); free(s); return -1; }
    return JSValueToNumber(c, v, NULL);
}

static void *engine(void *argument) {
    BDJAVA *j = argument;
    iris_bdj_bind(j->context);
    JSGlobalContextRef c = JSGlobalContextCreate(NULL);
    JSClassDefinition definition = kJSClassDefinitionEmpty;
    definition.staticFunctions = functions;
    JSClassRef class = JSClassCreate(&definition);
    JSObjectRef native = JSObjectMake(c, class, j), global = JSContextGetGlobalObject(c);
    JSStringRef key = JSStringCreateWithUTF8CString("syncWasm");
    JSObjectSetProperty(c, native, key, JSValueMakeBoolean(c, true), 0, NULL);
    JSStringRelease(key);
    key = JSStringCreateWithUTF8CString("native");
    JSObjectSetProperty(c, global, key, native, 0, NULL);
    JSStringRelease(key);

    size_t size = 0;
    char *code = load(j, "bdj.js", &size);
    JSStringRef script = JSStringCreateWithUTF8CString(code ? code : "");
    free(code);
    JSValueRef error = NULL;
    JSEvaluateScript(c, script, NULL, NULL, 1, &error);
    JSStringRelease(script);
    if (error) { char *s = copy_string(c, error); fprintf(stderr, "[script] %s\n", s); free(s); }
    key = JSStringCreateWithUTF8CString("bdj");
    JSObjectRef bdj = JSValueToObject(c, JSObjectGetProperty(c, global, key, NULL), NULL);
    JSStringRelease(key);
    if (bdj) {
        JSValueRef id = make_string(c, j->disc_id);
        if (call(c, bdj, "open", 1, &id) < 0) goto failed;
        int closing = 0;
        double give_up = 0;
        for (;;) {
            if (call(c, bdj, "pump", 0, NULL) < 0 || (!closing && call(c, bdj, "closed", 0, NULL))) goto failed;
            double wait = call(c, bdj, "next", 0, NULL);
            pthread_mutex_lock(&j->lock);
            if (!j->count && wait != 0 && (!j->quit || closing)) {
                double ms = wait < 0 || wait > 1000 ? 1000 : wait;
                if (closing && ms > 20) ms = 20;
                struct timespec relative = { (time_t)(ms / 1000), (long)((ms - (long)(ms / 1000) * 1000) * 1e6) };
                pthread_cond_timedwait_relative_np(&j->wake, &j->lock, &relative);
            }
            event *batch = j->events;
            int count = j->count, quit = j->quit;
            j->events = NULL;
            j->count = j->room = 0;
            pthread_mutex_unlock(&j->lock);
            for (int i = 0; i < count; i++) {
                JSValueRef args[] = { JSValueMakeNumber(c, batch[i].ev), JSValueMakeNumber(c, batch[i].param) };
                call(c, bdj, "event", 2, args);
            }
            free(batch);
            if (quit && !closing) { closing = 1; give_up = monotonic() + 2500; call(c, bdj, "close", 0, NULL); }
            if (closing && (call(c, bdj, "closed", 0, NULL) || monotonic() > give_up)) break;
        }
        goto done;
    }
failed:
    atomic_store(&j->context->failed, 1);
done:
    JSGlobalContextRelease(c);
    JSClassRelease(class);
    return NULL;
}

// ---- what libbluray calls ----

int bdj_jvm_available(void *config) { return current && current->assets && !current->failed ? 0 : -1; }           // 0: a VM and its class library are there
void bdj_config_cleanup(void *config) {
    char **p = config;                                      // frees what bd_set_player_setting_str stored
    for (int i = 0; i < 5; i++) { free(p[i]); p[i] = NULL; }
}
BDJAVA *bdj_open(const char *path, BLURAY *bd, const char *disc_id, void *config) {
    if (bdj_jvm_available(config)) return NULL;
    BDJAVA *j = calloc(1, sizeof *j);
    if (!j) return NULL;
    j->context = current;
    j->bd = bd;
    snprintf(j->disc_id, sizeof j->disc_id, "%s", disc_id ? disc_id : "");
    pthread_mutex_init(&j->lock, NULL);
    pthread_cond_init(&j->wake, NULL);
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, 8 << 20);
    int err = pthread_create(&j->thread, &attributes, engine, j);
    pthread_attr_destroy(&attributes);
    if (err) {
        pthread_cond_destroy(&j->wake);
        pthread_mutex_destroy(&j->lock);
        free(j);
        return NULL;
    }
    return j;
}
int bdj_process_event(BDJAVA *j, unsigned ev, unsigned param) {
    if (!j) return -1;
    pthread_mutex_lock(&j->lock);
    if (j->count == j->room) j->events = realloc(j->events, sizeof(event) * (size_t)(j->room = j->room * 2 + 16));
    j->events[j->count++] = (event){ ev, param };
    pthread_cond_signal(&j->wake);
    pthread_mutex_unlock(&j->lock);
    return 0;
}
void bdj_close(BDJAVA *j) {
    if (!j) return;
    pthread_mutex_lock(&j->lock);
    j->quit = 1;
    pthread_cond_signal(&j->wake);
    pthread_mutex_unlock(&j->lock);
    pthread_join(j->thread, NULL);
    pthread_cond_destroy(&j->wake);
    pthread_mutex_destroy(&j->lock);
    free(j->events);
    free(j);
}
