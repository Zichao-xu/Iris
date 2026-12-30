#ifndef IRIS_DISC_H
#define IRIS_DISC_H

#include <stddef.h>
#include <stdint.h>

#define IRIS_TIMELINE_START 900000    // 90 kHz PTS, leaves room for frames before the clip in-point

#ifdef __cplusplus
extern "C" {
#endif

/// Where the disc's files come from. Calls may block on navigation and Java threads.
typedef struct iris_io {
    void *ctx;
    /// Newline separated names, malloc'd; NULL when there is no such directory.
    char *(*list)(void *ctx, const char *path);
    /// NULL when there is no such file.
    void *(*open)(void *ctx, const char *path, int64_t *size);
    /// Bytes read, 0 at the end, negative on failure.
    int64_t (*read)(void *ctx, void *file, int64_t offset, uint8_t *buffer, int64_t length);
    void (*close)(void *ctx, void *file);
} iris_io;

/// Calls arrive on worker threads and must return quickly.
typedef struct iris_events {
    void *ctx;
    /// Stream `generation` is ready for iris_disc_stream_read. `replace` means the
    /// viewer jumped: drop what is playing. Otherwise let the current one finish.
    void (*stream)(void *ctx, uint32_t generation, int replace);
    /// State or menu graphics changed; read them with the calls below.
    void (*changed)(void *ctx);
} iris_events;

typedef enum iris_key {
    IRIS_KEY_UP, IRIS_KEY_DOWN, IRIS_KEY_LEFT, IRIS_KEY_RIGHT, IRIS_KEY_ENTER,
    IRIS_KEY_POPUP, IRIS_KEY_TOP_MENU,
    IRIS_KEY_0, IRIS_KEY_1, IRIS_KEY_2, IRIS_KEY_3, IRIS_KEY_4,
    IRIS_KEY_5, IRIS_KEY_6, IRIS_KEY_7, IRIS_KEY_8, IRIS_KEY_9,
    IRIS_KEY_RED, IRIS_KEY_GREEN, IRIS_KEY_YELLOW, IRIS_KEY_BLUE
} iris_key;

typedef struct iris_state {
    int title;             ///< 0 is the top menu, -1 unknown
    int playlist;          ///< -1 when none
    int menu_visible;
    int popup_available;
    int has_menus;         ///< 0 when only the main title can play
    int java_title;        ///< currently running a BD-J title
    int java_menus;        ///< Java unavailable, playing the main title instead
    int still;
    int paused_by_disc;
    int chapter_count;
    int64_t duration_ms;
    int audio_pid;         ///< the track the disc selected, -1 for none
    int subtitle_pid;      ///< -1 for none or hidden
    int chinese_pg_pid;    ///< first Chinese picture subtitle, independent of the disc's toggle
    uint32_t overlay_serial;
    uint32_t missed_taps;  ///< taps that hit no menu button
    char error[256];
} iris_state;

typedef struct iris_disc iris_disc;

/// The clip on screen, identified by its occurrence in the current playlist.
typedef struct iris_bookmark {
    int title, playlist, item, clip;
    int64_t elapsed_ms; // relative to this occurrence's in-point
} iris_bookmark;

iris_disc *iris_disc_open(iris_io io, iris_events events, const char *language, const char *assets, iris_bookmark resume);
/// Ends every stream read, now and later. Call before waiting for the readers.
void iris_disc_stop(iris_disc *disc);
/// Frees the disc once nobody reads. No callback runs after this returns.
void iris_disc_close(iris_disc *disc);

void iris_disc_key(iris_disc *disc, iris_key key);
/// Activates the menu button under a point of the 1920x1080 (or smaller) plane.
void iris_disc_tap(iris_disc *disc, int x, int y);
void iris_disc_mix(iris_disc *,int playlist,int lead,int bed,float level);
unsigned iris_disc_pairs(iris_disc *);
void iris_disc_seek(iris_disc *disc, int64_t milliseconds);
void iris_disc_chapter(iris_disc *disc, int index);

/// Blocks for data. 0 means this generation has ended.
int64_t iris_disc_stream_read(iris_disc *disc, uint32_t generation, uint8_t *buffer, int64_t length);
void iris_disc_stream_cancel(iris_disc *disc, uint32_t generation);

void iris_disc_get_state(iris_disc *disc, iris_state *state);
/// Resolve a title position without issuing a navigation command.
int iris_disc_single_clip(iris_disc *disc, int playlist);
int iris_disc_preview_clip(iris_disc *disc, int playlist, double seconds, double *pts, double *fraction);
/// Decode a transport-stream sample into an aspect-fitted, opaque RGBA image.
int iris_preview_frame(const uint8_t *bytes, size_t size, double target, int relative,
                       uint8_t *rgba, int width, int height, double *actual);
/// Start of a chapter, -1 when there is none.
int64_t iris_disc_chapter_start(iris_disc *disc, int index);
/// Map engine time to title time (-1 if unknown). Optional outputs give the
/// exact seconds to add to title-relative subtitles, and the displayed playlist.
int64_t iris_disc_title_time(iris_disc *disc, uint32_t generation, double stream_seconds, double *offset, iris_bookmark *mark);
/// Copies the menu plane as premultiplied BGRA. Returns 0 when nothing shows.
/// Call with NULL pixels for the size.
int iris_disc_copy_overlay(iris_disc *disc, uint32_t *pixels, int *width, int *height);

#ifdef __cplusplus
}
#endif
#endif
