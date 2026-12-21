// The two Core Audio callbacks that carry the voice: real microphone in, feed out.
#ifndef SOURDINE_IO_H
#define SOURDINE_IO_H

#include <CoreAudio/CoreAudio.h>

CF_ASSUME_NONNULL_BEGIN

// Both take a SourdinePump* as their client data.
OSStatus sourdine_microphone_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                  const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *__nullable pump);
OSStatus sourdine_feed_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                            const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *__nullable pump);

// MARK: The check made before trusting the driver: a tone goes in, and what comes out is kept to be measured.
// The real microphone stays closed: only the tone is ever in there.

#define SOURDINE_CHECK_FRAMES 144000 // 3 s at 48 kHz
#define SOURDINE_CHECK_TONE 1000.0
#define SOURDINE_CHECK_LEVEL 0.1

typedef struct SourdineCheck SourdineCheck;
SourdineCheck *__nullable sourdine_check_create(void);
void sourdine_check_free(SourdineCheck *check);
uint32_t sourdine_check_count(const SourdineCheck *check);
const float *sourdine_check_samples(const SourdineCheck *check);

// Both take a SourdineCheck* as their client data.
OSStatus sourdine_check_feed_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                  const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *__nullable check);
OSStatus sourdine_check_microphone_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                        const AudioTimeStamp *inputTime, AudioBufferList *output, const AudioTimeStamp *outputTime, void *__nullable check);

CF_ASSUME_NONNULL_END

#endif
