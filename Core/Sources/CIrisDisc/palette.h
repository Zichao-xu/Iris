#pragma once
#include <Libbluray/overlay.h>

static uint8_t iris_clamp(double v) { return v < 0 ? 0 : v > 255 ? 255 : (uint8_t)(v + 0.5); }

/// BT.709 limited range to premultiplied BGRA.
static uint32_t iris_colour(BD_PG_PALETTE_ENTRY e) {
    double y = 1.16438 * (e.Y - 16), cr = e.Cr - 128.0, cb = e.Cb - 128.0, a = e.T / 255.0;
    uint32_t r = iris_clamp(iris_clamp(y + 1.79274 * cr) * a);
    uint32_t g = iris_clamp(iris_clamp(y - 0.21325 * cb - 0.53291 * cr) * a);
    uint32_t b = iris_clamp(iris_clamp(y + 2.11240 * cb) * a);
    return (uint32_t)e.T << 24 | r << 16 | g << 8 | b;
}
