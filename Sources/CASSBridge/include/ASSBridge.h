#ifndef ASSBRIDGE_H
#define ASSBRIDGE_H
#include <stdint.h>
#include <stddef.h>
typedef struct ASSBridge ASSBridge;
ASSBridge *assbridge_create(const char *fonts_path);
void assbridge_destroy(ASSBridge *bridge);
int assbridge_load(ASSBridge *bridge, const char *data, size_t length);
// Produces one cropped premultiplied RGBA bitmap; never copies a video frame.
void assbridge_set_frame_interval(ASSBridge *bridge, int milliseconds);
int assbridge_render(ASSBridge *bridge, int width, int height, int64_t time_ms);
int assbridge_x(const ASSBridge *bridge);
int assbridge_y(const ASSBridge *bridge);
int assbridge_width(const ASSBridge *bridge);
int assbridge_height(const ASSBridge *bridge);
const uint8_t *assbridge_pixels(const ASSBridge *bridge);
// Next event boundary, or a 24fps tick while an animated event is active.
int64_t assbridge_next_update(const ASSBridge *bridge, int64_t time_ms);
int assbridge_event_count(const ASSBridge *bridge);
#endif
