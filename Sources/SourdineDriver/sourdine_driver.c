#include "sourdine_driver.h"

#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <string.h>
#include <sys/types.h>

#include "sourdine_audio.h"

int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);

// MARK: - State

enum {
    kPlugIn = kAudioObjectPlugInObject,
    kMicrophone = 2,
    kMicrophoneStream = 3,
    kFeed = 4,
    kFeedStream = 5,
};

#define SAMPLE_RATE 48000.0
#define TIMESTAMP_PERIOD 16384
#define MAX_CLIENTS 256
#define MAX_RULES 512

typedef struct {
    _Atomic uint32_t id; // 0: free slot (Core Audio's client ids start at 1)
    pid_t pid;
    AudioObjectID device;
    _Atomic int mode;
    bool running;
    SourdineListener listener;
} Client;

static AudioServerPlugInHostRef gHost;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER; // never taken on an audio thread
static Client gClients[MAX_CLIENTS];
static struct { pid_t pid; int mode; } gRules[MAX_RULES];
static int gRuleCount;
static bool gOn;
static uint64_t gLastNews; // mach time of the app's last message
static pid_t gController;
static int gRefusals; // messages from anyone else
static pid_t gLastRefused;
static int gRunning[2]; // microphone, feed
static uint64_t gAnchor;
static double gTicksPerFrame;
static SourdineTimeline gTimeline;
static dispatch_source_t gWatchdog;

static AudioServerPlugInDriverInterface gInterface;
static AudioServerPlugInDriverInterface *gInterfacePointer = &gInterface;
static _Atomic uint32_t gReferences = 1;

static Boolean signed_by_sourdine(pid_t pid);
static SourdineControllerCheck gControllerCheck = signed_by_sourdine;

static double seconds(uint64_t ticks) {
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    return (double)ticks * base.numer / base.denom / 1e9;
}

// The kernel's own record of the caller's signature: valid, our team, our identifier.
static Boolean signed_by_sourdine(pid_t pid) {
    enum { STATUS = 0, IDENTITY = 11, TEAM = 14, VALID = 0x1 };
    uint32_t flags = 0;
    char identity[256] = {0}, team[64] = {0};
    if (csops(pid, STATUS, &flags, sizeof flags) != 0 || !(flags & VALID)) return false;
    if (csops(pid, IDENTITY, identity, sizeof identity - 1) != 0) return false;
    if (csops(pid, TEAM, team, sizeof team - 1) != 0) return false;
    // Both come with an 8-byte header.
    return strcmp(identity + 8, SOURDINE_CONTROLLER_IDENTIFIER) == 0 && strcmp(team + 8, SOURDINE_CONTROLLER_TEAM) == 0;
}

static void send_device_list(void *unused) {
    AudioObjectPropertyAddress addresses[2] = {
        {kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain},
        {kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain},
    };
    gHost->PropertiesChanged(gHost, kPlugIn, 2, addresses);
}

// From another thread: the host may be waiting on the very call that led here.
static void announce_devices(void) {
    if (gHost) dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), NULL, send_device_list);
}

// Called with the lock held.
static int rule_for(pid_t pid) {
    for (int i = 0; i < gRuleCount; i++) {
        if (gRules[i].pid == pid) return gRules[i].mode;
    }
    return kSourdineSilence;
}

static void apply_rules(void) {
    for (int i = 0; i < MAX_CLIENTS; i++) {
        if (atomic_load(&gClients[i].id) != 0) atomic_store(&gClients[i].mode, rule_for(gClients[i].pid));
    }
}

static Client *find_client(UInt32 id) {
    for (int i = 0; i < MAX_CLIENTS; i++) {
        if (atomic_load_explicit(&gClients[i].id, memory_order_acquire) == id) return &gClients[i];
    }
    return NULL;
}

// No news from the app: everything falls silent and the microphone goes away.
static void check_heartbeat(void) {
    pthread_mutex_lock(&gLock);
    bool expired = gOn && seconds(mach_absolute_time() - gLastNews) > SOURDINE_HEARTBEAT_SECONDS;
    if (expired) {
        gOn = false;
        gController = 0;
        gRuleCount = 0;
        apply_rules();
    }
    pthread_mutex_unlock(&gLock);
    if (expired) announce_devices();
}

void SourdineDriverSetControllerCheckForTests(SourdineControllerCheck check) {
    gControllerCheck = check ? check : signed_by_sourdine;
}

void SourdineDriverExpireHeartbeatForTests(void) {
    pthread_mutex_lock(&gLock);
    gLastNews = 0;
    pthread_mutex_unlock(&gLock);
    check_heartbeat();
}

// MARK: - The app's messages

static OSStatus receive_control(pid_t pid, CFPropertyListRef message) {
    if (pid <= 0 || !gControllerCheck(pid)) {
        pthread_mutex_lock(&gLock);
        gRefusals++;
        gLastRefused = pid;
        pthread_mutex_unlock(&gLock);
        return kAudioHardwareIllegalOperationError;
    }
    if (!message || CFGetTypeID(message) != CFDictionaryGetTypeID()) return kAudioHardwareIllegalOperationError;

    CFTypeRef on = CFDictionaryGetValue(message, CFSTR("on"));
    CFTypeRef rules = CFDictionaryGetValue(message, CFSTR("rules"));
    bool turnedOn = on && CFGetTypeID(on) == CFBooleanGetTypeID() && CFBooleanGetValue(on);

    pthread_mutex_lock(&gLock);
    bool changed = gOn != turnedOn;
    gOn = turnedOn;
    gLastNews = mach_absolute_time();
    gController = pid;
    gRuleCount = 0;
    if (rules && CFGetTypeID(rules) == CFDictionaryGetTypeID()) {
        CFIndex count = CFDictionaryGetCount(rules);
        if (count > MAX_RULES) count = 0; // absurd: trust nobody
        if (count > 0) {
            const void *keys[MAX_RULES], *values[MAX_RULES];
            CFDictionaryGetKeysAndValues(rules, keys, values);
            for (CFIndex i = 0; i < count; i++) {
                char text[16] = {0};
                int mode = kSourdineSilence;
                if (CFGetTypeID(keys[i]) != CFStringGetTypeID() || CFGetTypeID(values[i]) != CFNumberGetTypeID()) continue;
                if (!CFStringGetCString(keys[i], text, sizeof text, kCFStringEncodingASCII)) continue;
                if (!CFNumberGetValue(values[i], kCFNumberIntType, &mode)) continue;
                pid_t who = (pid_t)strtol(text, NULL, 10);
                if (who <= 0 || mode < kSourdineSilence || mode > kSourdineNoise) continue;
                gRules[gRuleCount].pid = who;
                gRules[gRuleCount].mode = mode;
                gRuleCount++;
            }
        }
    }
    apply_rules();
    pthread_mutex_unlock(&gLock);
    if (changed) announce_devices();
    return noErr;
}

static CFNumberRef number(int value) { return CFNumberCreate(NULL, kCFNumberIntType, &value); }

static CFPropertyListRef copy_state(void) {
    CFMutableDictionaryRef state = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFMutableArrayRef listeners = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    pthread_mutex_lock(&gLock);
    for (int i = 0; i < MAX_CLIENTS; i++) {
        Client *c = &gClients[i];
        if (atomic_load(&c->id) == 0 || c->device != kMicrophone) continue;
        CFMutableDictionaryRef entry = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFNumberRef pid = number(c->pid), mode = number(atomic_load(&c->mode));
        CFDictionarySetValue(entry, CFSTR("pid"), pid);
        CFDictionarySetValue(entry, CFSTR("mode"), mode);
        CFDictionarySetValue(entry, CFSTR("running"), c->running ? kCFBooleanTrue : kCFBooleanFalse);
        CFRelease(pid);
        CFRelease(mode);
        CFArrayAppendValue(listeners, entry);
        CFRelease(entry);
    }
    CFDictionarySetValue(state, CFSTR("on"), gOn ? kCFBooleanTrue : kCFBooleanFalse);
    CFNumberRef refusals = number(gRefusals), refused = number(gLastRefused);
    pthread_mutex_unlock(&gLock);
    CFDictionarySetValue(state, CFSTR("refusals"), refusals);
    CFDictionarySetValue(state, CFSTR("lastRefused"), refused);
    CFRelease(refusals);
    CFRelease(refused);
    CFNumberRef version = number(SOURDINE_DRIVER_VERSION);
    CFDictionarySetValue(state, CFSTR("version"), version);
    CFRelease(version);
    CFDictionarySetValue(state, CFSTR("listeners"), listeners);
    CFRelease(listeners);
    return state;
}

// MARK: - Object, clients, lifetime

static HRESULT QueryInterface(void *driver, REFIID uuid, LPVOID *out) {
    if (!out) return kAudioHardwareIllegalOperationError;
    *out = NULL;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, uuid);
    bool known = CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);
    if (!known) return E_NOINTERFACE;
    atomic_fetch_add(&gReferences, 1);
    *out = &gInterfacePointer;
    return 0;
}

static ULONG AddRef(void *driver) { return atomic_fetch_add(&gReferences, 1) + 1; }

static ULONG Release(void *driver) {
    uint32_t before = atomic_load(&gReferences);
    if (before > 0) atomic_fetch_sub(&gReferences, 1);
    return before > 0 ? before - 1 : 0;
}

static OSStatus Initialize(AudioServerPlugInDriverRef driver, AudioServerPlugInHostRef host) {
    if (driver != &gInterfacePointer) return kAudioHardwareBadObjectError;
    gHost = host;
    gAnchor = mach_absolute_time();
    gTicksPerFrame = 1 / seconds(1) / SAMPLE_RATE;
    sourdine_timeline_reset(&gTimeline);
    if (!gWatchdog) {
        gWatchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(gWatchdog, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), 2 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler_f(gWatchdog, (dispatch_function_t)(void *)check_heartbeat);
        dispatch_resume(gWatchdog);
    }
    return noErr;
}

static OSStatus CreateDevice(AudioServerPlugInDriverRef driver, CFDictionaryRef description,
                             const AudioServerPlugInClientInfo *client, AudioObjectID *out) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus DestroyDevice(AudioServerPlugInDriverRef driver, AudioObjectID device) {
    return kAudioHardwareUnsupportedOperationError;
}

static bool is_device(AudioObjectID object) { return object == kMicrophone || object == kFeed; }
static bool is_stream(AudioObjectID object) { return object == kMicrophoneStream || object == kFeedStream; }

static OSStatus AddDeviceClient(AudioServerPlugInDriverRef driver, AudioObjectID device, const AudioServerPlugInClientInfo *info) {
    if (driver != &gInterfacePointer || !is_device(device)) return kAudioHardwareBadObjectError;
    if (!info || info->mClientID == 0) return noErr;
    pthread_mutex_lock(&gLock);
    Client *slot = find_client(info->mClientID);
    if (!slot) slot = find_client(0);
    if (slot) {
        slot->pid = info->mProcessID;
        slot->device = device;
        slot->running = false;
        sourdine_listener_init(&slot->listener, mach_absolute_time() ^ ((uint64_t)info->mClientID << 32));
        atomic_store(&slot->mode, rule_for(info->mProcessID));
        atomic_store_explicit(&slot->id, info->mClientID, memory_order_release);
    }
    pthread_mutex_unlock(&gLock);
    return noErr; // without a slot, the client simply hears silence
}

static OSStatus RemoveDeviceClient(AudioServerPlugInDriverRef driver, AudioObjectID device, const AudioServerPlugInClientInfo *info) {
    if (driver != &gInterfacePointer || !is_device(device)) return kAudioHardwareBadObjectError;
    if (!info || info->mClientID == 0) return noErr;
    pthread_mutex_lock(&gLock);
    Client *slot = find_client(info->mClientID);
    if (slot) {
        atomic_store(&slot->mode, kSourdineSilence);
        atomic_store(&slot->id, 0);
    }
    pthread_mutex_unlock(&gLock);
    return noErr;
}

static OSStatus PerformDeviceConfigurationChange(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt64 action, void *info) {
    return noErr; // nothing here ever changes shape
}

static OSStatus AbortDeviceConfigurationChange(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt64 action, void *info) {
    return noErr;
}

// MARK: - Properties

static AudioStreamBasicDescription stream_format(void) {
    AudioStreamBasicDescription f = {
        .mSampleRate = SAMPLE_RATE,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 4,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = 4,
        .mChannelsPerFrame = 1,
        .mBitsPerChannel = 32,
    };
    return f;
}

static bool scope_has_stream(AudioObjectID device, AudioObjectPropertyScope scope) {
    if (scope == kAudioObjectPropertyScopeGlobal) return true;
    return scope == (device == kMicrophone ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput);
}

// Every property in one place: writes the value when `out` is given, always says how big it is.
#define GIVE(type, value)                                                       \
    do {                                                                        \
        *size = sizeof(type);                                                   \
        if (out) {                                                              \
            if (room < sizeof(type)) return kAudioHardwareBadPropertySizeError; \
            *(type *)out = (value);                                             \
        }                                                                       \
        return noErr;                                                           \
    } while (0)

static OSStatus give_objects(const AudioObjectID *list, UInt32 count, UInt32 room, UInt32 *size, void *out) {
    if (!out) {
        *size = count * sizeof(AudioObjectID);
        return noErr;
    }
    UInt32 fits = room / sizeof(AudioObjectID);
    if (fits > count) fits = count;
    memcpy(out, list, fits * sizeof(AudioObjectID));
    *size = fits * sizeof(AudioObjectID);
    return noErr;
}

static CFStringRef copy(CFStringRef text) { return CFStringCreateCopy(NULL, text); }

static OSStatus plugin_property(const AudioObjectPropertyAddress *a, UInt32 qualifierSize, const void *qualifier,
                                UInt32 room, UInt32 *size, void *out) {
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass: GIVE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass: GIVE(AudioClassID, kAudioPlugInClassID);
    case kAudioObjectPropertyOwner: GIVE(AudioObjectID, kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer: GIVE(CFStringRef, copy(CFSTR("sidali.dev")));
    case kAudioPlugInPropertyResourceBundle: GIVE(CFStringRef, copy(CFSTR("")));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList: {
        pthread_mutex_lock(&gLock);
        bool on = gOn;
        pthread_mutex_unlock(&gLock);
        const AudioObjectID devices[2] = {kFeed, kMicrophone};
        return give_objects(devices, on ? 2 : 1, room, size, out);
    }
    case kAudioPlugInPropertyBoxList: return give_objects(NULL, 0, room, size, out);
    case kAudioPlugInPropertyTranslateUIDToBox: GIVE(AudioObjectID, kAudioObjectUnknown);
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        AudioObjectID found = kAudioObjectUnknown;
        if (qualifier && qualifierSize == sizeof(CFStringRef)) {
            CFStringRef uid = *(const CFStringRef *)qualifier;
            if (uid && CFEqual(uid, CFSTR(SOURDINE_MICROPHONE_UID))) found = kMicrophone;
            if (uid && CFEqual(uid, CFSTR(SOURDINE_FEED_UID))) found = kFeed;
        }
        GIVE(AudioObjectID, found);
    }
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus device_property(AudioObjectID device, const AudioObjectPropertyAddress *a, UInt32 room, UInt32 *size, void *out) {
    const bool microphone = device == kMicrophone;
    const AudioObjectID stream = microphone ? kMicrophoneStream : kFeedStream;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass: GIVE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass: GIVE(AudioClassID, kAudioDeviceClassID);
    case kAudioObjectPropertyOwner: GIVE(AudioObjectID, kPlugIn);
    case kAudioObjectPropertyName: GIVE(CFStringRef, copy(microphone ? CFSTR("Sourdine") : CFSTR("Sourdine Feed")));
    case kAudioObjectPropertyManufacturer: GIVE(CFStringRef, copy(CFSTR("sidali.dev")));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioDevicePropertyStreams: return give_objects(&stream, scope_has_stream(device, a->mScope) ? 1 : 0, room, size, out);
    case kAudioObjectPropertyControlList: return give_objects(NULL, 0, room, size, out);
    case kAudioDevicePropertyDeviceUID:
        GIVE(CFStringRef, copy(microphone ? CFSTR(SOURDINE_MICROPHONE_UID) : CFSTR(SOURDINE_FEED_UID)));
    case kAudioDevicePropertyModelUID: GIVE(CFStringRef, copy(CFSTR("dev.sidali.sourdine")));
    case kAudioDevicePropertyTransportType: GIVE(UInt32, kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyRelatedDevices: return give_objects(&device, 1, room, size, out);
    case kAudioDevicePropertyClockDomain: GIVE(UInt32, 0);
    case kAudioDevicePropertyDeviceIsAlive: GIVE(UInt32, 1);
    case kAudioDevicePropertyDeviceIsRunning: {
        pthread_mutex_lock(&gLock);
        UInt32 running = gRunning[microphone ? 0 : 1] > 0;
        pthread_mutex_unlock(&gLock);
        GIVE(UInt32, running);
    }
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        GIVE(UInt32, microphone && a->mScope != kAudioObjectPropertyScopeOutput ? 1 : 0);
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: GIVE(UInt32, 0);
    case kAudioDevicePropertyLatency: GIVE(UInt32, 0);
    case kAudioDevicePropertySafetyOffset: GIVE(UInt32, 64);
    case kAudioDevicePropertyNominalSampleRate: GIVE(Float64, SAMPLE_RATE);
    case kAudioDevicePropertyAvailableNominalSampleRates:
        GIVE(AudioValueRange, ((AudioValueRange){SAMPLE_RATE, SAMPLE_RATE}));
    case kAudioDevicePropertyIsHidden: GIVE(UInt32, microphone ? 0 : 1);
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        *size = 2 * sizeof(UInt32);
        if (out) {
            if (room < *size) return kAudioHardwareBadPropertySizeError;
            ((UInt32 *)out)[0] = 1;
            ((UInt32 *)out)[1] = 1;
        }
        return noErr;
    }
    case kAudioDevicePropertyPreferredChannelLayout: {
        AudioChannelLayout layout;
        memset(&layout, 0, sizeof layout);
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono;
        GIVE(AudioChannelLayout, layout);
    }
    case kAudioDevicePropertyZeroTimeStampPeriod: GIVE(UInt32, TIMESTAMP_PERIOD);
    case kAudioObjectPropertyCustomPropertyInfoList:
        if (microphone) return kAudioHardwareUnknownPropertyError;
        GIVE(AudioServerPlugInCustomPropertyInfo,
             ((AudioServerPlugInCustomPropertyInfo){kSourdinePropertyControl, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList,
                                                    kAudioServerPlugInCustomPropertyDataTypeNone}));
    case kSourdinePropertyControl:
        if (microphone) return kAudioHardwareUnknownPropertyError;
        GIVE(CFPropertyListRef, copy_state());
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus stream_property(AudioObjectID stream, const AudioObjectPropertyAddress *a, UInt32 room, UInt32 *size, void *out) {
    const bool microphone = stream == kMicrophoneStream;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass: GIVE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass: GIVE(AudioClassID, kAudioStreamClassID);
    case kAudioObjectPropertyOwner: GIVE(AudioObjectID, microphone ? kMicrophone : kFeed);
    case kAudioObjectPropertyOwnedObjects: return give_objects(NULL, 0, room, size, out);
    case kAudioStreamPropertyIsActive: GIVE(UInt32, 1);
    case kAudioStreamPropertyDirection: GIVE(UInt32, microphone ? 1 : 0);
    case kAudioStreamPropertyTerminalType: GIVE(UInt32, microphone ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
    case kAudioStreamPropertyStartingChannel: GIVE(UInt32, 1);
    case kAudioStreamPropertyLatency: GIVE(UInt32, 0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: GIVE(AudioStreamBasicDescription, stream_format());
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats:
        GIVE(AudioStreamRangedDescription, ((AudioStreamRangedDescription){stream_format(), {SAMPLE_RATE, SAMPLE_RATE}}));
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus property(AudioObjectID object, const AudioObjectPropertyAddress *a, UInt32 qualifierSize, const void *qualifier,
                         UInt32 room, UInt32 *size, void *out) {
    if (object == kPlugIn) return plugin_property(a, qualifierSize, qualifier, room, size, out);
    if (is_device(object)) return device_property(object, a, room, size, out);
    if (is_stream(object)) return stream_property(object, a, room, size, out);
    return kAudioHardwareBadObjectError;
}

static Boolean HasProperty(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *a) {
    UInt32 size = 0;
    return driver == &gInterfacePointer && a && property(object, a, 0, NULL, 0, &size, NULL) == noErr;
}

static OSStatus IsPropertySettable(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid,
                                   const AudioObjectPropertyAddress *a, Boolean *out) {
    if (driver != &gInterfacePointer) return kAudioHardwareBadObjectError;
    if (!a || !out) return kAudioHardwareIllegalOperationError;
    UInt32 size = 0;
    OSStatus known = property(object, a, 0, NULL, 0, &size, NULL);
    if (known != noErr) return known;
    *out = a->mSelector == kSourdinePropertyControl || a->mSelector == kAudioDevicePropertyNominalSampleRate ||
           a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat;
    return noErr;
}

static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *a,
                                    UInt32 qualifierSize, const void *qualifier, UInt32 *out) {
    if (driver != &gInterfacePointer) return kAudioHardwareBadObjectError;
    if (!a || !out) return kAudioHardwareIllegalOperationError;
    return property(object, a, qualifierSize, qualifier, 0, out, NULL);
}

static OSStatus GetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *a,
                                UInt32 qualifierSize, const void *qualifier, UInt32 room, UInt32 *size, void *out) {
    if (driver != &gInterfacePointer) return kAudioHardwareBadObjectError;
    if (!a || !size || !out) return kAudioHardwareIllegalOperationError;
    return property(object, a, qualifierSize, qualifier, room, size, out);
}

static OSStatus SetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress *a,
                                UInt32 qualifierSize, const void *qualifier, UInt32 size, const void *in) {
    if (driver != &gInterfacePointer) return kAudioHardwareBadObjectError;
    if (!a || !in) return kAudioHardwareIllegalOperationError;
    if (object == kFeed && a->mSelector == kSourdinePropertyControl) {
        if (size != sizeof(CFPropertyListRef)) return kAudioHardwareBadPropertySizeError;
        return receive_control(pid, *(const CFPropertyListRef *)in);
    }
    if (is_device(object) && a->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (size != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        return *(const Float64 *)in == SAMPLE_RATE ? noErr : kAudioDeviceUnsupportedFormatError;
    }
    if (is_stream(object) && (a->mSelector == kAudioStreamPropertyVirtualFormat || a->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (size != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription *f = in, ours = stream_format();
        bool same = f->mSampleRate == ours.mSampleRate && f->mFormatID == ours.mFormatID && f->mFormatFlags == ours.mFormatFlags &&
                    f->mChannelsPerFrame == ours.mChannelsPerFrame && f->mBitsPerChannel == ours.mBitsPerChannel;
        return same ? noErr : kAudioDeviceUnsupportedFormatError;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - Sound

static OSStatus StartIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 clientID) {
    if (driver != &gInterfacePointer || !is_device(device)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    Client *client = find_client(clientID);
    // Only the Sourdine app may speak into the feed.
    bool refused = device == kFeed && (!client || gController == 0 || client->pid != gController);
    if (!refused) {
        gRunning[device == kMicrophone ? 0 : 1]++;
        if (client) client->running = true;
    }
    pthread_mutex_unlock(&gLock);
    return refused ? kAudioHardwareIllegalOperationError : noErr;
}

static OSStatus StopIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 clientID) {
    if (driver != &gInterfacePointer || !is_device(device)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    int *running = &gRunning[device == kMicrophone ? 0 : 1];
    if (*running > 0) (*running)--;
    Client *client = find_client(clientID);
    if (client) client->running = false;
    pthread_mutex_unlock(&gLock);
    return noErr;
}

// Both devices share one clock, the Mac's own: a sample time means the same moment on each.
static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 clientID,
                                 Float64 *sampleTime, UInt64 *hostTime, UInt64 *seed) {
    if (driver != &gInterfacePointer || !is_device(device)) return kAudioHardwareBadObjectError;
    const double ticksPerPeriod = gTicksPerFrame * TIMESTAMP_PERIOD;
    const uint64_t periods = (uint64_t)((double)(mach_absolute_time() - gAnchor) / ticksPerPeriod);
    *sampleTime = (Float64)(periods * TIMESTAMP_PERIOD);
    *hostTime = gAnchor + (uint64_t)((double)periods * ticksPerPeriod);
    *seed = 1;
    return noErr;
}

static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 clientID, UInt32 operation,
                                  Boolean *willDo, Boolean *inPlace) {
    if (driver != &gInterfacePointer || !is_device(device)) return kAudioHardwareBadObjectError;
    if (willDo) {
        *willDo = (device == kMicrophone && operation == kAudioServerPlugInIOOperationReadInput) ||
                  (device == kFeed && operation == kAudioServerPlugInIOOperationWriteMix);
    }
    if (inPlace) *inPlace = true;
    return noErr;
}

static OSStatus BeginIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 clientID, UInt32 operation,
                                 UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) {
    return noErr;
}

static OSStatus DoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, AudioObjectID stream, UInt32 clientID,
                              UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle, void *buffer, void *second) {
    if (driver != &gInterfacePointer || !buffer) return kAudioHardwareBadObjectError;
    if (device == kMicrophone && operation == kAudioServerPlugInIOOperationReadInput) {
        float *samples = buffer;
        Client *client = clientID ? find_client(clientID) : NULL;
        if (!client) {
            memset(samples, 0, frames * sizeof(float));
            return noErr;
        }
        sourdine_timeline_read(&gTimeline, (int64_t)cycle->mInputTime.mSampleTime, samples, frames);
        sourdine_listener_render(&client->listener, atomic_load_explicit(&client->mode, memory_order_relaxed), samples, frames);
    } else if (device == kFeed && operation == kAudioServerPlugInIOOperationWriteMix) {
        sourdine_timeline_write(&gTimeline, (int64_t)cycle->mOutputTime.mSampleTime, buffer, frames);
    }
    return noErr;
}

static OSStatus EndIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 clientID, UInt32 operation,
                               UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) {
    return noErr;
}

// MARK: - Entry point

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    QueryInterface,
    AddRef,
    Release,
    Initialize,
    CreateDevice,
    DestroyDevice,
    AddDeviceClient,
    RemoveDeviceClient,
    PerformDeviceConfigurationChange,
    AbortDeviceConfigurationChange,
    HasProperty,
    IsPropertySettable,
    GetPropertyDataSize,
    GetPropertyData,
    SetPropertyData,
    StartIO,
    StopIO,
    GetZeroTimeStamp,
    WillDoIOOperation,
    BeginIOOperation,
    DoIOOperation,
    EndIOOperation,
};

void *SourdineDriverCreate(CFAllocatorRef allocator, CFUUIDRef type) {
    return CFEqual(type, kAudioServerPlugInTypeUUID) ? &gInterfacePointer : NULL;
}
