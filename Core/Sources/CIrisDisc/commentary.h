// Mix only complete, simultaneous Blu-ray stereo LPCM frames in the private
// read buffer. No demuxer restart, drive reread or second playback clock.
#include <stdint.h>
#include <string.h>
enum { PCM_SAMPLES = 240 * 2, PCM_BYTES = PCM_SAMPLES * 3 };
typedef struct {
    int count, size, sequence;
    size_t held;
    uint8_t pts[5], data[PCM_BYTES];
    size_t at[PCM_BYTES];
} iris_pcm;
typedef struct {
    int lead, bed, playlist;
    float level, gain;
    unsigned mixed;
    size_t held;
    // Adjacent packets can overlap on the wire: the next PES starts
    // before the other PID has delivered its last fragment.
    iris_pcm a[2], b[2];
    unsigned ai, bi;
} iris_mix;

static int sample24(const uint8_t *p, int bytes) {
    return (int8_t)p[0]*65536 + p[1]*256 + (bytes == 3 ? p[2] : 0);
}

static void mix_pair(iris_mix *m, uint8_t *ring, iris_pcm *a, iris_pcm *b) {
    if (a->count != a->size || b->count != b->size || !a->size || !b->size || memcmp(a->pts,b->pts,5)) return;
    int x = a->size / PCM_SAMPLES, y = b->size / PCM_SAMPLES;
    double energy = 0;
    for (int i=0; i<a->size; i+=x) {
        double v = sample24(a->data+i,x) / 8388608.;
        energy += v*v;
    }
    // 5 ms frames. Quiet passages recover over ~1 s, speech ducks in ~60 ms.
    int voice = energy > PCM_SAMPLES * 0.0004;
    float target = m->level * (voice ? 0.5f : 1.f);
    float step = (target - m->gain) / ((voice ? 12 : 200) * 240);
    for (int i=0; i<PCM_SAMPLES; i++) {
        if (!(i&1)) m->gain += step;
        int v = (int)((sample24(a->data+i*x,x) + m->gain * sample24(b->data+i*y,y)) / (1 + m->gain));
        for (int j=0; j<x; j++) ring[a->at[i*x+j]] = (uint8_t)((uint32_t)v >> (16-8*j));
    }
    m->mixed++;
    a->held = a->size = b->size = 0;
}

// The producer owns the bytes from the lead PES start until the pair is
// complete. Bound that wait even on damaged discs or missing PIDs.
static void collect_packet(iris_mix *m, const uint8_t *p, uint8_t *ring, size_t at, size_t capacity) {
    int pid = ((p[5]&31)<<8) | p[6];
    int lead = pid == m->lead;
    if ((!lead && pid != m->bed) || p[4]!=0x47 || !(p[7]&16)) return;
    unsigned *index = lead ? &m->ai : &m->bi;
    if (p[5]&64) *index ^= 1;
    iris_pcm *f = (lead ? m->a : m->b) + *index;
    int o = 8 + ((p[7]&32) ? 1+p[8] : 0);
    if (p[5]&64) {
        f->held = 0;
        f->size = f->count = 0;
        if (o+14>192 || memcmp(p+o,"\0\0\1\275",4) || !(p[o+7]&128) || p[o+8]<5) return;
        memcpy(f->pts,p+o+9,5);
        f->pts[0] &= 15;
        o += 9+p[o+8];
        if (o+4>192 || p[o+2]!=0x31) return;
        int bytes = p[o+3]>>6;
        if (bytes!=1 && bytes!=3) return;
        int size = p[o]*256+p[o+1];
        if (size != PCM_SAMPLES*(bytes==1 ? 2 : 3)) return;
        f->size = size;
        if (lead) f->held = 192;
        o+=4;
    } else if (((f->sequence+1)&15)!=(p[7]&15)) f->size=0;
    f->sequence = p[7]&15;
    if (!f->size || o>=192 || f->count>=f->size) return;
    for (;o<192 && f->count<f->size;o++) {
        f->at[f->count] = (at+o)%capacity;
        f->data[f->count++] = p[o];
    }
    if (f->count == f->size) for (int i=0; i<2; i++)
        mix_pair(m,ring,lead ? f : &m->a[i],lead ? &m->b[i] : f);
}

static void mix_clear(iris_mix *m) {
    m->held = 0;
    for (int i=0; i<2; i++) m->a[i].held = m->a[i].size = m->b[i].size = 0;
}
static void mix_packet(iris_mix *m, const uint8_t *p, uint8_t *ring, size_t at, size_t capacity, size_t limit) {
    for (int i=0; i<2; i++) {
        iris_pcm *f = &m->a[i];
        if (f->held && (f->held += 192) > limit) f->held = f->size = 0;
    }
    collect_packet(m,p,ring,at,capacity);
    m->held = m->a[0].held > m->a[1].held ? m->a[0].held : m->a[1].held;
}
