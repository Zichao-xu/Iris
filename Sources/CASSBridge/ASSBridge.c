#include "ASSBridge.h"
#include <ass/ass.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#include <stdarg.h>

struct Interval { int64_t start, end; };
struct ASSBridge {
    ASS_Library *library;
    ASS_Renderer *renderer;
    ASS_Track *track;
    uint8_t *pixels;
    size_t capacity;
    int x, y, width, height;
    int frame_width, frame_height, frame_interval;
    int64_t *boundaries;
    int boundary_count;
    struct Interval *animated;
    int animated_count;
};
static void quiet_log(int level, const char *fmt, va_list args, void *data) {
    (void)level; (void)fmt; (void)args; (void)data;
}
ASSBridge *assbridge_create(const char *fonts_path) {
    ASSBridge *b = calloc(1, sizeof(*b));
    if (!b) return NULL;
    b->library = ass_library_init();
    if (!b->library) { free(b); return NULL; }
    ass_set_message_cb(b->library, quiet_log, NULL);
    ass_set_extract_fonts(b->library, 1);
    if (fonts_path && *fonts_path) ass_set_fonts_dir(b->library, fonts_path);
    b->frame_interval = 41;
    b->renderer = ass_renderer_init(b->library);
    if (!b->renderer) { ass_library_done(b->library); free(b); return NULL; }
#ifdef __ANDROID__
    ass_set_fonts(b->renderer, NULL, "Noto Sans SC", ASS_FONTPROVIDER_AUTODETECT, NULL, 0);
#else
    ass_set_fonts(b->renderer, NULL, "PingFang SC", ASS_FONTPROVIDER_CORETEXT, NULL, 0);
#endif
    ass_set_cache_limits(b->renderer, 10000, 32);
    ass_set_use_margins(b->renderer, 0);
    return b;
}
void assbridge_destroy(ASSBridge *b) {
    if (!b) return;
    if (b->track) ass_free_track(b->track);
    ass_renderer_done(b->renderer);
    ass_library_done(b->library);
    free(b->pixels); free(b->boundaries); free(b->animated); free(b);
}
static int compare_time(const void *a, const void *b) {
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return (x > y) - (x < y);
}
static int compare_interval(const void *a, const void *b) {
    const struct Interval *x = a, *y = b;
    return (x->start > y->start) - (x->start < y->start);
}
int assbridge_load(ASSBridge *b, const char *data, size_t length) {
    if (!b || !data || length > INT_MAX) return -1;
    ASS_Track *track = ass_read_memory(b->library, (char *)data, length, "UTF-8");
    if (!track || track->n_events <= 0) { if (track) ass_free_track(track); return -1; }
    int64_t *bounds = calloc((size_t)track->n_events * 2, sizeof(*bounds));
    struct Interval *animated = calloc((size_t)track->n_events, sizeof(*animated));
    if (!bounds || !animated) { free(bounds); free(animated); ass_free_track(track); return -1; }
    int count = 0;
    for (int i = 0; i < track->n_events; i++) {
        ASS_Event *e = &track->events[i];
        bounds[i*2] = e->Start; bounds[i*2+1] = e->Start + e->Duration;
        const char *text = e->Text ? e->Text : "";
        // All time-dependent ASS constructs. Static drawings still render at
        // event boundaries, while karaoke, fades/transforms and scrolling tick.
        if (strstr(text,"\\t(") || strstr(text,"\\move(") || strstr(text,"\\fad(") ||
            strstr(text,"\\fade(") || strstr(text,"\\k") || strstr(text,"\\K") ||
            (e->Effect && *e->Effect)) animated[count++] = (struct Interval){e->Start,e->Start+e->Duration};
    }
    qsort(bounds, track->n_events*2, sizeof(*bounds), compare_time);
    qsort(animated, count, sizeof(*animated), compare_interval);
    int merged = 0;
    for (int i=0;i<count;i++) {
        if (merged && animated[i].start <= animated[merged-1].end) {
            if (animated[i].end > animated[merged-1].end) animated[merged-1].end = animated[i].end;
        } else animated[merged++] = animated[i];
    }
    if (b->track) ass_free_track(b->track);
    free(b->boundaries); free(b->animated);
    b->track = track; b->boundaries = bounds; b->boundary_count = track->n_events*2;
    b->animated = animated; b->animated_count = merged;
    b->frame_width = 0;
    return 0;
}
int64_t assbridge_next_update(const ASSBridge *b, int64_t now) {
    if (!b || !b->track) return INT64_MAX;
    int lo=0, hi=b->boundary_count;
    while (lo<hi) { int mid=(lo+hi)/2; if (b->boundaries[mid]<=now) lo=mid+1; else hi=mid; }
    int64_t next = lo<b->boundary_count ? b->boundaries[lo] : INT64_MAX;
    lo=0; hi=b->animated_count;
    while (lo<hi) { int mid=(lo+hi)/2; if (b->animated[mid].start<=now) lo=mid+1; else hi=mid; }
    if (lo>0 && now<b->animated[lo-1].end && now+b->frame_interval<next) next=now+b->frame_interval;
    return next;
}
void assbridge_set_frame_interval(ASSBridge *b, int milliseconds) {
    if (b) b->frame_interval = milliseconds < 16 ? 16 : milliseconds > 100 ? 100 : milliseconds;
}
int assbridge_render(ASSBridge *b, int width, int height, int64_t time_ms) {
    if (!b || !b->track || width<=0 || height<=0 || width>8192 || height>8192) return -1;
    int resized = width!=b->frame_width || height!=b->frame_height;
    if (resized) {
        ass_set_frame_size(b->renderer,width,height);
        ass_set_storage_size(b->renderer,width,height);
        b->frame_width=width; b->frame_height=height;
    }
    int changed=0;
    ASS_Image *images = ass_render_frame(b->renderer,b->track,time_ms,&changed);
    if (!changed && !resized) return 0;
    int x=width,y=height,right=0,bottom=0;
    for (ASS_Image *i=images;i;i=i->next) {
        if (!i->w || !i->h) continue;
        if (i->dst_x<x) x=i->dst_x;
        if (i->dst_y<y) y=i->dst_y;
        if (i->dst_x+i->w>right) right=i->dst_x+i->w;
        if (i->dst_y+i->h>bottom) bottom=i->dst_y+i->h;
    }
    if (x<0)x=0; if(y<0)y=0; if(right>width)right=width; if(bottom>height)bottom=height;
    b->x=x; b->y=y; b->width=right>x?right-x:0; b->height=bottom>y?bottom-y:0;
    size_t size=(size_t)b->width*b->height*4;
    if (!size) return 1;
    if (size>b->capacity) {
        void *allocation=realloc(b->pixels,size);
        if (!allocation) {b->width=0;b->height=0;return -1;}
        b->pixels=allocation;b->capacity=size;
    }
    memset(b->pixels,0,size);
    for (ASS_Image *i=images;i;i=i->next) {
        unsigned r=i->color>>24,g=(i->color>>16)&255,blue=(i->color>>8)&255,opacity=255-(i->color&255);
        int left=i->dst_x>x?i->dst_x:x,top=i->dst_y>y?i->dst_y:y;
        int endX=i->dst_x+i->w<right?i->dst_x+i->w:right;
        int endY=i->dst_y+i->h<bottom?i->dst_y+i->h:bottom;
        for(int yy=top;yy<endY;yy++) {
            uint8_t *dst=b->pixels+((size_t)(yy-y)*b->width+left-x)*4;
            const uint8_t *mask=i->bitmap+(yy-i->dst_y)*i->stride+left-i->dst_x;
            for(int xx=left;xx<endX;xx++,dst+=4,mask++) {
                unsigned alpha=(*mask*opacity+127)/255, inv=255-alpha;
                dst[0]=(uint8_t)((r*alpha+dst[0]*inv+127)/255);
                dst[1]=(uint8_t)((g*alpha+dst[1]*inv+127)/255);
                dst[2]=(uint8_t)((blue*alpha+dst[2]*inv+127)/255);
                dst[3]=(uint8_t)(alpha+(dst[3]*inv+127)/255);
            }
        }
    }
    return 1;
}
int assbridge_x(const ASSBridge*b){return b?b->x:0;}
int assbridge_y(const ASSBridge*b){return b?b->y:0;}
int assbridge_width(const ASSBridge*b){return b?b->width:0;}
int assbridge_height(const ASSBridge*b){return b?b->height:0;}
const uint8_t *assbridge_pixels(const ASSBridge*b){return b?b->pixels:NULL;}
int assbridge_event_count(const ASSBridge*b){return b&&b->track?b->track->n_events:0;}
