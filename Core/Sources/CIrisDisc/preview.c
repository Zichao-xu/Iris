#include "iris_disc.h"
#include <Libavformat/avformat.h>
#include <Libavcodec/avcodec.h>
#include <Libswscale/swscale.h>
#include <math.h>
#include <string.h>

typedef struct { const uint8_t *bytes; size_t left; } preview_input;

static int read_sample(void *opaque, uint8_t *out, int wanted) {
    preview_input *input = opaque;
    if (!input->left) return AVERROR_EOF;
    if (input->left < (size_t)wanted) wanted = (int)input->left;
    memcpy(out, input->bytes, wanted);
    input->bytes += wanted;
    input->left -= wanted;
    return wanted;
}

// This decoder has no network, output device or access to the playback clock.
int iris_preview_frame(const uint8_t *bytes, size_t size, double target, int relative,
                       uint8_t *rgba, int width, int height, double *actual) {
    if (!bytes || !size || !rgba || !actual || width < 2 || height < 2 || !isfinite(target)) return 0;
    int ok = 0;
    preview_input input = { bytes, size };
    uint8_t *buffer = av_malloc(32768);
    if (!buffer) return 0;
    AVIOContext *io = avio_alloc_context(buffer, 32768, 0, &input, read_sample, NULL, NULL);
    if (!io) { av_free(buffer); return 0; }
    AVFormatContext *format = avformat_alloc_context();
    AVCodecContext *codec = NULL;
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    struct SwsContext *scale = NULL;
    const AVInputFormat *ts = av_find_input_format("mpegts");
    if (!format || !packet || !frame || !ts) goto done;
    format->pb = io;
    format->flags |= AVFMT_FLAG_CUSTOM_IO;
    format->max_streams = 256;
    if (avformat_open_input(&format, NULL, ts, NULL) < 0) goto done;
    int video = -1;
    double first = NAN;
    while (av_read_frame(format, packet) >= 0) {
        AVStream *stream = format->streams[packet->stream_index];
        if (video == -1 && stream->codecpar->codec_type == AVMEDIA_TYPE_VIDEO) {
            const AVCodec *decoder = avcodec_find_decoder(stream->codecpar->codec_id);
            if (!decoder || !(codec = avcodec_alloc_context3(decoder))) goto done;
            if (avcodec_parameters_to_context(codec, stream->codecpar) < 0) goto done;
            codec->thread_count = 1;
            codec->max_pixels = 4096 * 2304;
            if (avcodec_open2(codec, decoder, NULL) < 0) goto done;
            video = packet->stream_index;
        }
        if (video == packet->stream_index && packet->pts != AV_NOPTS_VALUE) {
            double pts = packet->pts * av_q2d(stream->time_base);
            if (isnan(first)) first = relative ? pts : 0;
            double distance = pts - first - target;
            if (distance > 2) break;
            if ((distance >= -2 || (packet->flags & AV_PKT_FLAG_KEY)) && avcodec_send_packet(codec, packet) >= 0) {
                while (avcodec_receive_frame(codec, frame) >= 0) {
                    if (frame->best_effort_timestamp == AV_NOPTS_VALUE || frame->width <= 0 || frame->height <= 0 ||
                        frame->decode_error_flags || (frame->flags & AV_FRAME_FLAG_CORRUPT)) continue;
                    double t = frame->best_effort_timestamp * av_q2d(stream->time_base) - first;
                    if (t < target - 0.15) continue;
                    if (t > target + 0.25) goto done;
                    double ratio = fmin((double)width / frame->width, (double)height / frame->height);
                    int w = (int)(ratio * frame->width), h = (int)(ratio * frame->height);
                    if (!w || !h) goto done;
                    scale = sws_getContext(frame->width, frame->height, frame->format, w, h, AV_PIX_FMT_RGBA,
                                           SWS_FAST_BILINEAR, NULL, NULL, NULL);
                    if (!scale) goto done;
                    int strides[4] = { width * 4 };
                    uint8_t *planes[4] = { rgba + ((height - h) / 2 * width + (width - w) / 2) * 4 };
                    ok = sws_scale(scale, (const uint8_t *const *)frame->data, frame->linesize,
                                   0, frame->height, planes, strides) == h;
                    *actual = t;
                    goto done;
                }
            }
        }
        av_packet_unref(packet);
    }
done:
    sws_freeContext(scale);
    av_packet_free(&packet);
    av_frame_free(&frame);
    avcodec_free_context(&codec);
    avformat_close_input(&format);
    av_freep(&io->buffer);
    avio_context_free(&io);
    return ok;
}
