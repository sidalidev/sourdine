#include "sourdine_io.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "sourdine_audio.h"

OSStatus sourdine_microphone_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                  const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *pump) {
    if (!input || input->mNumberBuffers == 0 || !input->mBuffers[0].mData) return noErr;
    const AudioBuffer *buffer = &input->mBuffers[0];
    const uint32_t channels = buffer->mNumberChannels ? buffer->mNumberChannels : 1;
    const float *samples = buffer->mData;
    uint32_t left = buffer->mDataByteSize / (uint32_t)(sizeof(float) * channels);
    float mono[512];
    while (left > 0) {
        const uint32_t n = left < 512 ? left : 512;
        for (uint32_t i = 0; i < n; i++) {
            // A stereo microphone is averaged; an interface with many inputs gives its first one.
            mono[i] = channels == 2 ? (samples[i * 2] + samples[i * 2 + 1]) * 0.5f : samples[i * channels];
        }
        sourdine_pump_write(pump, mono, n);
        samples += n * channels;
        left -= n;
    }
    return noErr;
}

OSStatus sourdine_feed_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                            const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *pump) {
    if (!output) return noErr;
    for (uint32_t b = 0; b < output->mNumberBuffers; b++) {
        AudioBuffer *buffer = &output->mBuffers[b];
        if (!buffer->mData) continue;
        if (b == 0 && buffer->mNumberChannels == 1) {
            sourdine_pump_read(pump, buffer->mData, buffer->mDataByteSize / sizeof(float));
        } else {
            memset(buffer->mData, 0, buffer->mDataByteSize);
        }
    }
    return noErr;
}

struct SourdineCheck {
    float heard[SOURDINE_CHECK_FRAMES];
    _Atomic uint32_t count;
    double phase;
};

SourdineCheck *sourdine_check_create(void) { return calloc(1, sizeof(SourdineCheck)); }
void sourdine_check_free(SourdineCheck *check) { free(check); }
uint32_t sourdine_check_count(const SourdineCheck *check) { return atomic_load(&((SourdineCheck *)check)->count); }
const float *sourdine_check_samples(const SourdineCheck *check) { return check->heard; }

OSStatus sourdine_check_feed_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                  const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *data) {
    SourdineCheck *check = data;
    if (!check || !output || output->mNumberBuffers == 0 || !output->mBuffers[0].mData) return noErr;
    float *samples = output->mBuffers[0].mData;
    const uint32_t frames = output->mBuffers[0].mDataByteSize / sizeof(float);
    for (uint32_t i = 0; i < frames; i++) {
        samples[i] = (float)(SOURDINE_CHECK_LEVEL * sin(check->phase));
        check->phase += 2 * M_PI * SOURDINE_CHECK_TONE / 48000;
        if (check->phase > 2 * M_PI) check->phase -= 2 * M_PI;
    }
    return noErr;
}

OSStatus sourdine_check_microphone_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                        const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *data) {
    SourdineCheck *check = data;
    if (!check || !input || input->mNumberBuffers == 0 || !input->mBuffers[0].mData) return noErr;
    const float *samples = input->mBuffers[0].mData;
    uint32_t frames = input->mBuffers[0].mDataByteSize / sizeof(float);
    uint32_t count = atomic_load_explicit(&check->count, memory_order_relaxed);
    if (count + frames > SOURDINE_CHECK_FRAMES) frames = SOURDINE_CHECK_FRAMES - count;
    memcpy(check->heard + count, samples, frames * sizeof(float));
    atomic_store_explicit(&check->count, count + frames, memory_order_release);
    return noErr;
}
