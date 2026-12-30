// The main subtitle remains with VLC. Feed only the selected secondary HDMV
// track to libbluray on the existing stream reader, using the retimed PTS.
#pragma once
#include <libbluray/register.h>
#include <libbluray/decoders/graphics_controller.h>
#include <libbluray/decoders/hdmv_pids.h>
#include "palette.h"

typedef struct {
    GRAPHICS_CONTROLLER *gc;
    BD_REGISTERS *registers;
    unsigned width, height, left, top, right, bottom;
    uint32_t *plane;
    uint8_t unit[32 * 192]; // one Blu-ray aligned unit
    size_t used;
    int generation, pid;
    jobject host;
    jmethodID callback;
    JNIEnv *env; // used synchronously by gc_run
} secondary_pg;

static void pg_clear(secondary_pg *pg) {
    pg->left = pg->width;
    pg->top = pg->height;
    pg->bottom = pg->right = 0;
}

static void pg_overlay(void *context, const BD_OVERLAY *ov) {
    secondary_pg *pg = context;
    if (!pg->env || !ov || ov->plane != BD_OVERLAY_PG) return;
    if (ov->cmd == BD_OVERLAY_INIT) {
        free(pg->plane);
        pg->plane = NULL;
        // HDMV PG composition planes are at most 1920 by 1080.
        if (!ov->w || !ov->h || ov->w > 1920 || ov->h > 1080) return;
        pg->width = ov->w;
        pg->height = ov->h;
        pg->plane = calloc((size_t)ov->w*ov->h, sizeof(uint32_t));
        pg_clear(pg);
        return;
    }
    if (!pg->plane) return;
    if (ov->cmd == BD_OVERLAY_DRAW && ov->img && ov->palette && ov->w && ov->h &&
        ov->x+ov->w <= pg->width && ov->y+ov->h <= pg->height) {
        if (pg->left > ov->x) pg->left = ov->x;
        if (pg->top > ov->y) pg->top = ov->y;
        if (pg->right < ov->x+ov->w) pg->right = ov->x+ov->w;
        if (pg->bottom < ov->y+ov->h) pg->bottom = ov->y+ov->h;
        uint32_t table[256];
        for (int i = 0; i < 256; ++i) {
            uint32_t c = iris_colour(ov->palette[i]);
            table[i] = (c & 0xff00ff00u) | ((c >> 16) & 255) | ((c & 255) << 16);
        }
        const BD_PG_RLE_ELEM *r = ov->img;
        size_t at = 0, n = (size_t)ov->w*ov->h;
        // libbluray can include a zero-length end-of-row marker.
        for (size_t run = 0; at < n && run < n + ov->h; ++run, ++r) {
            for (unsigned k = 0; k < r->len && at < n; ++k, ++at)
                pg->plane[(ov->y + at/ov->w)*pg->width + ov->x + at%ov->w] = table[r->color & 255];
        }
    }
    if (ov->cmd != BD_OVERLAY_FLUSH) return;
    JNIEnv *e = pg->env;
    jobject buffer = NULL;
    int w = 0, h = 0;
    if (pg->right > pg->left && pg->bottom > pg->top) {
        w = pg->right-pg->left;
        h = pg->bottom-pg->top;
        for (int y = 0; y < h; ++y)
            memmove(pg->plane+y*w, pg->plane+(pg->top+y)*pg->width+pg->left, w*4);
        buffer = (*e)->NewDirectByteBuffer(e,pg->plane,(jlong)w*h*4);
    }
    if (!(*e)->ExceptionCheck(e)) {
        (*e)->CallVoidMethod(e,pg->host,pg->callback,pg->generation,pg->pid,
            (jlong)((ov->pts-IRIS_TIMELINE_START)/90),w,h,(jint)pg->width,buffer);
    }
    if (buffer) (*e)->DeleteLocalRef(e,buffer);
    if ((*e)->ExceptionCheck(e)) (*e)->ExceptionClear(e);
    if (w) memset(pg->plane,0,(size_t)pg->width*pg->height*4);
    pg_clear(pg);
}

static void pg_reset(secondary_pg *pg) {
    if (pg->gc) gc_free(&pg->gc);
    if (pg->registers) bd_registers_free(pg->registers);
    free(pg->plane);
    *pg = (secondary_pg){0};
}

static void pg_push(secondary_pg *pg, JNIEnv *env, jobject host, jmethodID callback,
                    int generation, int pid, const uint8_t *bytes, size_t n) {
    if (pid != pg->pid || generation != pg->generation) {
        pg_reset(pg);
        pg->pid = pid;
        pg->generation = generation;
        if (!IS_HDMV_PID_PG(pid)) return;
        pg->registers = bd_registers_init();
        if (!pg->registers) return;
        bd_psr_write(pg->registers,PSR_PG_STREAM,0x80000001u);
        pg->gc = gc_init(pg->registers,pg,pg_overlay);
        pg->host = host;
        pg->callback = callback;
    }
    if (!pg->gc) return;
    pg->env = env;
    while (n > 0) {
        size_t take = sizeof(pg->unit)-pg->used;
        if (take > n) take = n;
        memcpy(pg->unit + pg->used,bytes,take);
        pg->used += take; bytes += take; n -= take;
        if (pg->used == sizeof(pg->unit)) {
            if (gc_decode_ts(pg->gc,pid,pg->unit,1,-1)>0) gc_run(pg->gc,GC_CTRL_PG_UPDATE,0,NULL);
            pg->used = 0;
        }
    }
    pg->env = NULL;
}
