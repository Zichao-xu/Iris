#include <jni.h>
#include <android/bitmap.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include "iris_disc.h"
#include "iris_bdj.h"
#include "secondary.h"

// The public mobile packages use libbluray's main-title fallback for BD-J.
void iris_bdj_bind(iris_bdj *context) { (void)context; }

typedef struct {
    jobject host;
    jmethodID list, open, size, read, close, stream, change;
    iris_disc *disc;
    secondary_pg pg;
    jmethodID caption;
    unsigned packet_offset;
} session;

static JavaVM *vm;
static pthread_key_t attached;
static void detach(void *unused) { (*vm)->DetachCurrentThread(vm); }

JNIEXPORT jint JNI_OnLoad(JavaVM *java, void *unused) {
    vm = java;
    return pthread_key_create(&attached, detach) ? JNI_ERR : JNI_VERSION_1_6;
}

// Keep the navigation worker attached across reads. Threads owned by ART
// (including the caller of bd_close) must never be detached here.
static JNIEnv *environment(void) {
    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK) return NULL;
        pthread_setspecific(attached, vm);
    }
    return env;
}

static int failed(JNIEnv *env) {
    if (!(*env)->ExceptionCheck(env)) return 0;
    (*env)->ExceptionClear(env);
    return 1;
}

static jobject lookup(JNIEnv *env, session *s, jmethodID method, const char *path) {
    jstring name = (*env)->NewStringUTF(env, path);
    if (!name) { failed(env); return NULL; }
    jobject result = (*env)->CallObjectMethod(env, s->host, method, name);
    (*env)->DeleteLocalRef(env, name);
    return failed(env) ? NULL : result;
}

static char *list(void *ctx, const char *path) {
    session *s = ctx;
    JNIEnv *env = environment();
    if (!env) return NULL;
    jstring names = lookup(env, s, s->list, path);
    if (!names) return NULL;
    const char *bytes = (*env)->GetStringUTFChars(env, names, NULL);
    char *result = bytes ? strdup(bytes) : NULL;
    if (bytes) (*env)->ReleaseStringUTFChars(env, names, bytes);
    (*env)->DeleteLocalRef(env, names);
    failed(env);
    return result;
}

static void *open_file(void *ctx, const char *path, int64_t *size) {
    session *s = ctx;
    JNIEnv *env = environment();
    if (!env) return NULL;
    jobject file = lookup(env, s, s->open, path);
    if (!file) return NULL;
    *size = (*env)->CallLongMethod(env, file, s->size);
    jobject result = failed(env) ? NULL : (*env)->NewGlobalRef(env, file);
    (*env)->DeleteLocalRef(env, file);
    failed(env);
    return result;
}

static int64_t read_file(void *ctx, void *file, int64_t offset, uint8_t *bytes, int64_t length) {
    session *s = ctx;
    JNIEnv *env = environment();
    if (!env) return -1;
    jobject buffer = (*env)->NewDirectByteBuffer(env, bytes, length);
    if (!buffer) { failed(env); return -1; }
    jint n = (*env)->CallIntMethod(env, file, s->read, (jlong)offset, buffer);
    (*env)->DeleteLocalRef(env, buffer);
    return failed(env) ? -1 : n;
}

static void close_file(void *ctx, void *file) {
    JNIEnv *env = environment();
    if (!env) return;
    (*env)->CallVoidMethod(env, file, ((session *)ctx)->close);
    failed(env);
    (*env)->DeleteGlobalRef(env, file);
}

static void stream(void *ctx, uint32_t generation, int replace) {
    session *s = ctx;
    JNIEnv *env = environment();
    if (!env) return;
    (*env)->CallVoidMethod(env, s->host, s->stream, (jint)generation, (jboolean)replace);
    failed(env);
}

static void changed(void *ctx) {
    session *s = ctx;
    JNIEnv *env = environment();
    if (!env) return;
    (*env)->CallVoidMethod(env, s->host, s->change);
    failed(env);
}

#define JNI(type, name) JNIEXPORT type JNICALL Java_io_github_zichaoxu_iris_Disc_##name
#define SESSION ((session *)(intptr_t)handle)
#define DISC (SESSION->disc)

JNI(jlong, create)(JNIEnv *env, jobject self, jlongArray saved) {
    jclass host = (*env)->GetObjectClass(env, self);
    jclass file = (*env)->FindClass(env, "io/github/zichaoxu/iris/SourceFile");
    if (!file) return 0;
    session *s = calloc(1, sizeof *s);
    if (!s) return 0;
    s->list = (*env)->GetMethodID(env, host, "listFiles", "(Ljava/lang/String;)Ljava/lang/String;");
    s->open = (*env)->GetMethodID(env, host, "openFile", "(Ljava/lang/String;)Lio/github/zichaoxu/iris/SourceFile;");
    s->size = (*env)->GetMethodID(env, file, "getSize", "()J");
    s->read = (*env)->GetMethodID(env, file, "read", "(JLjava/nio/ByteBuffer;)I");
    s->close = (*env)->GetMethodID(env, file, "close", "()V");
    s->stream = (*env)->GetMethodID(env, host, "onStream", "(IZ)V");
    s->caption = (*env)->GetMethodID(env, host, "onCaption", "(IIJIIILjava/nio/ByteBuffer;)V");
    s->change = (*env)->GetMethodID(env, host, "onChange", "()V");
    if ((*env)->ExceptionCheck(env)) { free(s); return 0; }
    s->host = (*env)->NewGlobalRef(env, self);
    if (!s->host) { free(s); return 0; }
    iris_io io = {s, list, open_file, read_file, close_file};
    iris_events events = {s, stream, changed};
    iris_bookmark resume = {.title = -1, .playlist = -1};
    if (saved && (*env)->GetArrayLength(env, saved) == 5) {
        jlong m[5];
        (*env)->GetLongArrayRegion(env, saved, 0, 5, m);
        resume = (iris_bookmark){m[0],m[1],m[2],m[3],m[4]};
    }
    s->disc = iris_disc_open(io, events, "zho", NULL, resume);
    return (jlong)(intptr_t)s;
}

JNI(void, stop)(JNIEnv *env, jobject self, jlong handle) { iris_disc_stop(DISC); }
JNI(void, destroy)(JNIEnv *env, jobject self, jlong handle) {
    pg_reset(&SESSION->pg);
    iris_disc_close(DISC);
    (*env)->DeleteGlobalRef(env, SESSION->host);
    free(SESSION);
}
JNI(void, press)(JNIEnv *env, jobject self, jlong handle, jint key) { iris_disc_key(DISC, key); }
JNI(void, tap)(JNIEnv *env, jobject self, jlong handle, jint x, jint y) { iris_disc_tap(DISC, x, y); }
JNI(void, seek)(JNIEnv *env, jobject self, jlong handle, jlong ms) { iris_disc_seek(DISC, ms); }

JNI(jint, pull)(JNIEnv *env, jobject self, jlong handle, jint generation, jobject buffer, jint pid) {
    uint8_t *bytes = (*env)->GetDirectBufferAddress(env, buffer);
    int n = (int)iris_disc_stream_read(DISC, generation, bytes, (*env)->GetDirectBufferCapacity(env, buffer));
    if (n > 0) {
        session *s = SESSION;
        if (generation != s->pg.generation) s->packet_offset = 0;
        // Reads can split a 192-byte source packet when the core ring wraps.
        unsigned skip = pid == s->pg.pid ? 0 : (192 - s->packet_offset) % 192;
        if (skip > (unsigned)n) skip = n;
        s->packet_offset = (s->packet_offset + n) % 192;
        if (skip < (unsigned)n) pg_push(&s->pg,env,s->host,s->caption,generation,pid,bytes+skip,n-skip);
    }
    return n;
}
JNI(jlong, position)(JNIEnv *env, jobject self, jlong handle, jint generation, jlong ms) {
    // LibVLC shows elapsed time from the first packet, the core works in PTS.
    return iris_disc_title_time(DISC, generation, ms / 1000.0 + IRIS_TIMELINE_START / 90000.0, NULL, NULL);
}

JNI(jlongArray, status)(JNIEnv *env, jobject self, jlong handle) {
    iris_state st;
    iris_disc_get_state(DISC, &st);
    int w = 0, h = 0;
    int visible = iris_disc_copy_overlay(DISC, NULL, &w, &h);
    jlong values[] = {st.error[0] != 0, st.has_menus, st.java_menus, st.duration_ms,
                      st.overlay_serial, visible ? w : 0, visible ? h : 0, st.missed_taps,
                      st.audio_pid, st.subtitle_pid, st.paused_by_disc, st.menu_visible, st.playlist,
                      st.chapter_count, st.popup_available, st.chinese_pg_pid, st.title};
    int n = sizeof values / sizeof *values;
    jlongArray result = (*env)->NewLongArray(env, n);
    if (result) (*env)->SetLongArrayRegion(env, result, 0, n, values);
    return result;
}

JNI(jboolean, paint)(JNIEnv *env, jobject self, jlong handle, jobject bitmap) {
    AndroidBitmapInfo info;
    void *bytes;
    if (AndroidBitmap_getInfo(env, bitmap, &info) || info.format != ANDROID_BITMAP_FORMAT_RGBA_8888 ||
        info.stride != info.width * 4 || AndroidBitmap_lockPixels(env, bitmap, &bytes)) return JNI_FALSE;
    int w = info.width, h = info.height;
    int ok = iris_disc_copy_overlay(DISC, bytes, &w, &h) && w == info.width && h == info.height;
    if (ok) {
        uint32_t *p = bytes;
        for (size_t i = 0; i < (size_t)w * h; ++i) {
            uint32_t c = p[i];
            p[i] = (c & 0xff00ff00u) | ((c >> 16) & 255) | ((c & 255) << 16);
        }
    }
    AndroidBitmap_unlockPixels(env, bitmap);
    return ok;
}

JNI(jlong, chapter)(JNIEnv *env, jobject self, jlong handle, jint index, jboolean jump) {
    if (jump) iris_disc_chapter(DISC, index);
    return iris_disc_chapter_start(DISC, index);
}
JNI(void, mix)(JNIEnv *env, jobject self, jlong handle, jint playlist, jint lead, jint bed, jfloat level) {
    iris_disc_mix(DISC, playlist, lead, bed, level);
}
JNI(jint, pairs)(JNIEnv *env, jobject self, jlong handle) { return iris_disc_pairs(DISC); }
JNI(jlongArray, bookmark)(JNIEnv *env, jobject self, jlong handle, jint generation, jlong ms) {
    iris_bookmark m = {.playlist = -1};
    if (iris_disc_title_time(DISC, generation, ms / 1000.0 + IRIS_TIMELINE_START / 90000.0, NULL, &m) < 0 ||
        m.title == 0 || m.title == 0xffff || m.playlist < 0 || m.item < 0 || m.clip < 0 || m.elapsed_ms < 0) return NULL;
    jlong values[] = {m.title, m.playlist, m.item, m.clip, m.elapsed_ms};
    jlongArray out = (*env)->NewLongArray(env, 5);
    if (out) (*env)->SetLongArrayRegion(env, out, 0, 5, values);
    return out;
}
JNI(jint, clip)(JNIEnv *env, jobject self, jlong handle, jint playlist) {
    return iris_disc_single_clip(DISC, playlist);
}
JNI(jdoubleArray, preview)(JNIEnv *env, jobject self, jlong handle, jint playlist, jlong ms) {
    double pts, fraction;
    int clip = iris_disc_preview_clip(DISC, playlist, ms/1000.0, &pts, &fraction);
    if (clip < 0) return NULL;
    jdouble values[] = {clip, pts};
    jdoubleArray result = (*env)->NewDoubleArray(env,2);
    if (result) (*env)->SetDoubleArrayRegion(env,result,0,2,values);
    return result;
}
