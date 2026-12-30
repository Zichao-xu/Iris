#include <jni.h>
#include <android/bitmap.h>
#include <string.h>
#include "ASSBridge.h"

#define JNI(type, name) JNIEXPORT type JNICALL Java_io_github_zichaoxu_iris_CaptionSurface_##name
#define BRIDGE ((ASSBridge *)(intptr_t)handle)

JNI(jlong, create)(JNIEnv *env, jobject self, jstring directory) {
    const char *path = (*env)->GetStringUTFChars(env,directory,NULL);
    if (!path) return 0;
    ASSBridge *result = assbridge_create(path);
    (*env)->ReleaseStringUTFChars(env,directory,path);
    return (jlong)(intptr_t)result;
}
JNI(void, destroy)(JNIEnv *env, jobject self, jlong handle) { assbridge_destroy(BRIDGE); }
JNI(jboolean, load)(JNIEnv *env, jobject self, jlong handle, jbyteArray bytes) {
    jsize length = (*env)->GetArrayLength(env,bytes);
    jbyte *data = (*env)->GetByteArrayElements(env,bytes,NULL);
    if (!data) return JNI_FALSE;
    int result = assbridge_load(BRIDGE,(char *)data,length);
    (*env)->ReleaseByteArrayElements(env,bytes,data,JNI_ABORT);
    return result == 0;
}
JNI(jlong, render)(JNIEnv *env, jobject self, jlong handle, jint w, jint h, jlong time, jintArray rect) {
    int changed = assbridge_render(BRIDGE,w,h,time);
    jint values[] = {changed,assbridge_x(BRIDGE),assbridge_y(BRIDGE),assbridge_width(BRIDGE),assbridge_height(BRIDGE)};
    (*env)->SetIntArrayRegion(env,rect,0,5,values);
    return assbridge_next_update(BRIDGE,time);
}
JNI(void, copy)(JNIEnv *env, jobject self, jlong handle, jobject bitmap) {
    AndroidBitmapInfo info;
    void *pixels;
    if (AndroidBitmap_getInfo(env,bitmap,&info) || info.format != ANDROID_BITMAP_FORMAT_RGBA_8888 ||
        info.width != assbridge_width(BRIDGE) || info.height != assbridge_height(BRIDGE) ||
        AndroidBitmap_lockPixels(env,bitmap,&pixels)) return;
    const uint8_t *source = assbridge_pixels(BRIDGE);
    for (unsigned y=0; y<info.height; ++y)
        memcpy((uint8_t *)pixels + y*info.stride, source + y*info.width*4, info.width*4);
    AndroidBitmap_unlockPixels(env,bitmap);
}
