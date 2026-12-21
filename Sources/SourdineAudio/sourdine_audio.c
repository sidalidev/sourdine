#include "sourdine_audio.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

// MARK: Timeline

#define TIMELINE_MASK (SOURDINE_TIMELINE_FRAMES - 1)

void sourdine_timeline_reset(SourdineTimeline *t) {
    memset(t->samples, 0, sizeof t->samples);
    atomic_store(&t->start, 0);
    atomic_store(&t->end, 0);
}

void sourdine_timeline_write(SourdineTimeline *t, int64_t at, const float *in, uint32_t frames) {
    int64_t end = atomic_load_explicit(&t->end, memory_order_relaxed);
    if (at < end || at - end >= SOURDINE_TIMELINE_FRAMES / 2) {
        // The clock jumped, or the feed was stopped: what came before is no longer valid.
        atomic_store_explicit(&t->start, at, memory_order_release);
    } else {
        for (int64_t s = end; s < at; s++) t->samples[s & TIMELINE_MASK] = 0;
    }
    for (uint32_t i = 0; i < frames; i++) t->samples[(at + i) & TIMELINE_MASK] = in[i];
    atomic_store_explicit(&t->end, at + frames, memory_order_release);
}

void sourdine_timeline_read(const SourdineTimeline *t, int64_t at, float *out, uint32_t frames) {
    int64_t end = atomic_load_explicit(&t->end, memory_order_acquire);
    int64_t start = atomic_load_explicit(&t->start, memory_order_acquire);
    if (end - start > SOURDINE_TIMELINE_FRAMES) start = end - SOURDINE_TIMELINE_FRAMES;
    for (uint32_t i = 0; i < frames; i++) {
        int64_t s = at + i;
        out[i] = (s >= start && s < end) ? t->samples[s & TIMELINE_MASK] : 0;
    }
}

// MARK: Noise

static uint64_t next_random(uint64_t *seed) {
    // xorshift64*: fast, good enough for a murmur.
    uint64_t x = *seed;
    x ^= x >> 12;
    x ^= x << 25;
    x ^= x >> 27;
    *seed = x;
    return x * 2685821657736338717ULL;
}

static float next_unit(uint64_t *seed) { return (float)(next_random(seed) >> 40) / (float)(1 << 24); }

void sourdine_noise_init(SourdineNoise *n, uint64_t seed) {
    memset(n, 0, sizeof *n);
    n->seed = seed ? seed : 0x9E3779B97F4A7C15ULL;
    n->level = 0.5f;
    n->target = 0.5f;
}

float sourdine_noise_next(SourdineNoise *n) {
    // The loudness wanders like syllables do, about four times a second.
    if (n->hold == 0) {
        n->target = 0.15f + 0.85f * next_unit(&n->seed);
        n->hold = 4800 + (uint32_t)(next_unit(&n->seed) * 9600);
    }
    n->hold--;
    n->level += (n->target - n->level) * 0.0008f;

    // White noise shaped like a voice heard through a wall: most of it between 150 Hz and 1.5 kHz.
    float white = next_unit(&n->seed) * 2 - 1;
    n->low += (white - n->low) * 0.18f;
    n->band += (n->low - n->band) * 0.18f;
    n->high += (n->band - n->high) * 0.02f;
    return (n->band - n->high) * n->level * 0.55f;
}

// MARK: Listener

void sourdine_listener_init(SourdineListener *l, uint64_t seed) {
    l->voice = 0;
    l->noise = 0;
    sourdine_noise_init(&l->murmur, seed);
}

static inline float slide(float now, float target) {
    const float step = 1.0f / 480; // 10 ms at 48 kHz
    if (now < target) return now + step < target ? now + step : target;
    return now - step > target ? now - step : target;
}

void sourdine_listener_render(SourdineListener *l, int mode, float *samples, uint32_t frames) {
    const float voice = mode == kSourdineVoice ? 1 : 0;
    const float noise = mode == kSourdineNoise ? 1 : 0;
    if (l->voice == 0 && voice == 0 && l->noise == 0 && noise == 0) {
        memset(samples, 0, frames * sizeof(float));
        return;
    }
    for (uint32_t i = 0; i < frames; i++) {
        l->voice = slide(l->voice, voice);
        l->noise = slide(l->noise, noise);
        float out = l->voice > 0 ? samples[i] * l->voice : 0;
        if (l->noise > 0) out += sourdine_noise_next(&l->murmur) * l->noise;
        samples[i] = out;
    }
}

// MARK: Pump

#define PUMP_MASK (SOURDINE_PUMP_FRAMES - 1)
#define PUMP_SETTLING 256 // reads: about 1.4 s

uint32_t sourdine_pump_target(double microphoneRate, double outputRate, uint32_t microphoneBuffer, uint32_t outputBuffer) {
    // Enough for one full buffer on each side to be late, plus a millisecond.
    return microphoneBuffer + (uint32_t)ceil(outputBuffer * microphoneRate / outputRate) + (uint32_t)(microphoneRate / 1000);
}

void sourdine_pump_init(SourdinePump *p, double microphoneRate, double outputRate, uint32_t targetFrames) {
    memset(p->ring, 0, sizeof p->ring);
    atomic_store(&p->written, 0);
    atomic_store(&p->consumed, 0);
    atomic_store(&p->dropouts, 0);
    p->nominal = microphoneRate / outputRate;
    p->fraction = 0;
    p->target = targetFrames + SOURDINE_PUMP_TAPS;
    p->fill = p->target;
    p->usual = 0;
    p->settling = PUMP_SETTLING;
    p->primed = false;

    // Windowed sinc, one row per phase. A microphone faster than the output is filtered first.
    const int half = SOURDINE_PUMP_TAPS / 2;
    const double cutoff = p->nominal > 1 ? 0.95 / p->nominal : 1.0;
    for (int phase = 0; phase <= SOURDINE_PUMP_PHASES; phase++) {
        float *row = p->table + phase * SOURDINE_PUMP_TAPS;
        double sum = 0;
        for (int tap = 0; tap < SOURDINE_PUMP_TAPS; tap++) {
            double x = tap - (half - 1) - (double)phase / SOURDINE_PUMP_PHASES;
            double sinc = x == 0 ? 1 : sin(M_PI * x * cutoff) / (M_PI * x * cutoff);
            double w = (x + half) / SOURDINE_PUMP_TAPS; // 0...1 across the window
            double window = w <= 0 || w >= 1 ? 0 : 0.42 - 0.5 * cos(2 * M_PI * w) + 0.08 * cos(4 * M_PI * w);
            row[tap] = (float)(sinc * window);
            sum += row[tap];
        }
        for (int tap = 0; tap < SOURDINE_PUMP_TAPS; tap++) row[tap] = (float)(row[tap] / sum);
    }
}

void sourdine_pump_write(SourdinePump *p, const float *in, uint32_t frames) {
    uint64_t written = atomic_load_explicit(&p->written, memory_order_relaxed);
    uint64_t consumed = atomic_load_explicit(&p->consumed, memory_order_acquire);
    if (written - consumed + frames > SOURDINE_PUMP_FRAMES) return; // the reader is stalled: drop
    for (uint32_t i = 0; i < frames; i++) p->ring[(written + i) & PUMP_MASK] = in[i];
    atomic_store_explicit(&p->written, written + frames, memory_order_release);
}

void sourdine_pump_read(SourdinePump *p, float *out, uint32_t frames) {
    uint64_t written = atomic_load_explicit(&p->written, memory_order_acquire);
    uint64_t at = atomic_load_explicit(&p->consumed, memory_order_relaxed);
    double waiting = (double)(written - at);

    if (!p->primed) {
        if (waiting < p->target) {
            memset(out, 0, frames * sizeof(float));
            return;
        }
        // Start with exactly the wanted delay.
        at = written - (uint64_t)p->target;
        waiting = p->target;
        p->fraction = 0;
        p->usual = 0;
        p->settling = PUMP_SETTLING;
        p->primed = true;
    }

    // The two clocks never run at exactly the same speed. First learn how many frames usually wait,
    // then lean on the reading speed, very slowly and by at most 0.2 %, to keep it that way.
    double lean = 0;
    if (p->settling > 0) {
        p->usual += waiting / PUMP_SETTLING;
        p->settling--;
        p->fill = p->usual;
    } else {
        p->fill += (waiting - p->fill) * 0.005;
        lean = (p->fill - p->usual) / p->usual * 0.004;
        if (lean > 0.002) lean = 0.002;
        if (lean < -0.002) lean = -0.002;
    }
    const double step = p->nominal * (1 + lean);

    double needed = p->fraction + step * frames + SOURDINE_PUMP_TAPS;
    if (waiting < needed) {
        memset(out, 0, frames * sizeof(float));
        p->primed = false;
        atomic_fetch_add_explicit(&p->dropouts, 1, memory_order_relaxed);
        atomic_store_explicit(&p->consumed, at, memory_order_release);
        return;
    }
    for (uint32_t i = 0; i < frames; i++) {
        double position = p->fraction * SOURDINE_PUMP_PHASES;
        int phase = (int)position;
        float blend = (float)(position - phase);
        const float *a = p->table + phase * SOURDINE_PUMP_TAPS, *b = a + SOURDINE_PUMP_TAPS;
        float sum = 0;
        for (int tap = 0; tap < SOURDINE_PUMP_TAPS; tap++) {
            sum += p->ring[(at + tap) & PUMP_MASK] * (a[tap] + (b[tap] - a[tap]) * blend);
        }
        out[i] = sum;
        p->fraction += step;
        uint64_t whole = (uint64_t)p->fraction;
        at += whole;
        p->fraction -= whole;
    }
    atomic_store_explicit(&p->consumed, at, memory_order_release);
}

SourdinePump *sourdine_pump_create(double microphoneRate, double outputRate, uint32_t targetFrames) {
    SourdinePump *p = calloc(1, sizeof *p);
    if (p) sourdine_pump_init(p, microphoneRate, outputRate, targetFrames);
    return p;
}

void sourdine_pump_free(SourdinePump *p) { free(p); }

uint32_t sourdine_pump_dropouts(const SourdinePump *p) { return atomic_load(&((SourdinePump *)p)->dropouts); }
