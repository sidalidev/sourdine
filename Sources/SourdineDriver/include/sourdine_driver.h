// The Sourdine microphone: a Core Audio server plug-in (no kernel code).
//
// It shows one microphone to every app, "Sourdine", and hides a second device, the feed, where the
// Sourdine app puts the voice. Each app that listens gets its own version of the sound: the voice,
// silence or a murmur. Unknown apps hear silence.
#ifndef SOURDINE_DRIVER_H
#define SOURDINE_DRIVER_H

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>

#define SOURDINE_DRIVER_VERSION 1

#define SOURDINE_MICROPHONE_UID "dev.sidali.sourdine.microphone"
#define SOURDINE_FEED_UID "dev.sidali.sourdine.feed"
#define SOURDINE_FACTORY_UUID "B7C2F0B4-5D0E-4C57-9E21-7D1C6E5A4F10"

// Only an app signed by this team, with this identifier, can say who hears what.
#ifndef SOURDINE_CONTROLLER_TEAM
#define SOURDINE_CONTROLLER_TEAM "AFZ3KWB56Q"
#endif
#ifndef SOURDINE_CONTROLLER_IDENTIFIER
#define SOURDINE_CONTROLLER_IDENTIFIER "dev.sidali.sourdine"
#endif

// The app talks to the driver through one property of the feed (a property list):
//   set: { on: bool, rules: { "<pid>": 0 silence | 1 voice | 2 noise } }, at least every 10 seconds
//   get: { version, on, listeners: [ { pid, mode, running } ], refusals, lastRefused }
enum { kSourdinePropertyControl = 'srct' };

// Without news from the app for this long, the microphone disappears and macOS falls back on the real one.
#define SOURDINE_HEARTBEAT_SECONDS 10

#ifdef __cplusplus
extern "C" {
#endif

// The plug-in's entry point (CFPlugInFactories in Info.plist).
__attribute__((visibility("default"))) void *SourdineDriverCreate(CFAllocatorRef allocator, CFUUIDRef type);

// For the tests: who is allowed to control the driver, and what time it is.
typedef Boolean (*SourdineControllerCheck)(pid_t pid);
void SourdineDriverSetControllerCheckForTests(SourdineControllerCheck check);
void SourdineDriverExpireHeartbeatForTests(void);

#ifdef __cplusplus
}
#endif
#endif
