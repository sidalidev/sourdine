// The real-time pieces shared by the driver and the app. Plain C, no allocation, no lock.
#ifndef SOURDINE_AUDIO_H
#define SOURDINE_AUDIO_H

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// What one app hears.
enum {
    kSourdineSilence = 0,
    kSourdineVoice = 1,
    kSourdineNoise = 2,
};

// MARK: Timeline: a ring addressed by sample time, written by the feed, read by every listener.

#define SOURDINE_TIMELINE_FRAMES 65536 // power of two, 1.4 s at 48 kHz

typedef struct {
    float samples[SOURDINE_TIMELINE_FRAMES];
    _Atomic int64_t start; // first valid sample time
    _Atomic int64_t end;   // one past the last valid sample time
} SourdineTimeline;

void sourdine_timeline_reset(SourdineTimeline *t);
void sourdine_timeline_write(SourdineTimeline *t, int64_t at, const float *in, uint32_t frames);
// Frames nobody wrote, or wrote too long ago, read as silence: an old sound never comes back.
void sourdine_timeline_read(const SourdineTimeline *t, int64_t at, float *out, uint32_t frames);

// MARK: Noise: a murmur made from nothing. It never looks at the voice, so it can't leak it.

typedef struct {
    uint64_t seed;
    float low, band, high;
    float level, target;
    uint32_t hold;
} SourdineNoise;

void sourdine_noise_init(SourdineNoise *n, uint64_t seed);
float sourdine_noise_next(SourdineNoise *n);

// MARK: Listener: what one app hears, with short fades so a change never clicks.

typedef struct {
    float voice, noise; // current gains
    SourdineNoise murmur;
} SourdineListener;

void sourdine_listener_init(SourdineListener *l, uint64_t seed);
// In: the voice. Out: what this listener hears.
void sourdine_listener_render(SourdineListener *l, int mode, float *samples, uint32_t frames);

// MARK: Pump: carries the voice from the real microphone's clock to the 48 kHz of the feed.

#define SOURDINE_PUMP_FRAMES 32768 // power of two
#define SOURDINE_PUMP_PHASES 256
#define SOURDINE_PUMP_TAPS 32

typedef struct {
    float ring[SOURDINE_PUMP_FRAMES];
    _Atomic uint64_t written;
    _Atomic uint64_t consumed;
    float table[(SOURDINE_PUMP_PHASES + 1) * SOURDINE_PUMP_TAPS];
    double nominal;   // microphone frames per output frame
    double fraction;  // position between two microphone frames
    double target;    // how many frames wait when the sound starts
    double fill;      // smoothed number of frames waiting
    double usual;     // what `fill` was once the sound had settled: the number to keep
    uint32_t settling; // reads left before `usual` is known
    bool primed;
    _Atomic uint32_t dropouts;
} SourdinePump;

// How many microphone frames should wait between the two clocks, given the size of each side's buffers.
uint32_t sourdine_pump_target(double microphoneRate, double outputRate, uint32_t microphoneBuffer, uint32_t outputBuffer);
void sourdine_pump_init(SourdinePump *p, double microphoneRate, double outputRate, uint32_t targetFrames);
void sourdine_pump_write(SourdinePump *p, const float *in, uint32_t frames);
void sourdine_pump_read(SourdinePump *p, float *out, uint32_t frames);

// The app allocates its pump with these (Swift can't size the struct on its own stack).
SourdinePump *sourdine_pump_create(double microphoneRate, double outputRate, uint32_t targetFrames);
void sourdine_pump_free(SourdinePump *p);
uint32_t sourdine_pump_dropouts(const SourdinePump *p);

#ifdef __cplusplus
}
#endif
#endif
