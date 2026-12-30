#import <time.h>
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <signal.h>
#import <unistd.h>

// All state and Core Audio changes are serialized on the main queue.
static const AudioObjectID systemID = kAudioObjectSystemObject;
static AudioObjectPropertyAddress address(UInt32 selector) {
    return (AudioObjectPropertyAddress){selector, kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain};
}
static OSStatus readProperty(AudioObjectID obj, UInt32 selector, void *value, UInt32 size) {
    AudioObjectPropertyAddress a = address(selector);
    return AudioObjectGetPropertyData(obj, &a, 0, NULL, &size, value);
}
static BOOL running(AudioObjectID obj, UInt32 selector) {
    UInt32 bit = 0;
    return readProperty(obj, selector, &bit, sizeof(bit)) == noErr && bit != 0;
}
static NSString *bundleID(AudioObjectID obj) {
    CFStringRef ref = NULL;
    if (readProperty(obj, kAudioProcessPropertyBundleID, &ref, sizeof(ref)) != noErr)
        return nil;
    return CFBridgingRelease(ref);
}
#include "policy.h"
static pid_t pidFor(AudioObjectID oid) {
    pid_t p = -1;
    return readProperty(oid, kAudioProcessPropertyPID, &p, sizeof(p)) ? -1 : p;
}
static NSArray<NSNumber *> *objects(void) {
    AudioObjectPropertyAddress a = address(kAudioHardwarePropertyProcessObjectList);
    UInt32 bytes = 0;
    if (AudioObjectGetPropertyDataSize(systemID, &a, 0, NULL, &bytes) || bytes > 1024 * 1024)
        return nil;
    if (!bytes)
        return @[];
    NSMutableData *data = [NSMutableData dataWithLength:bytes];
    if (AudioObjectGetPropertyData(systemID, &a, 0, NULL, &bytes, data.mutableBytes))
        return nil;
    AudioObjectID *ids = data.mutableBytes;
    NSMutableArray *all = [NSMutableArray array];
    for (UInt32 i = 0; i < bytes / sizeof(AudioObjectID); i++)
        [all addObject:@(ids[i])];
    return all;
}
#include <stdatomic.h>
#include "curve.h"
// One private duplex device. The only input is the selected players’ process tap.
// The samples are multiplied in the IO callback, never retained or sent elsewhere.
static Envelope envelope;
static _Atomic(bool) silence, invalidBuffers;
static _Atomic(unsigned) callbacks;
static _Atomic(int) gainPercent;
static unsigned lastCount;
static AudioObjectID tap, device, output;
static AudioDeviceIOProcID io;
static NSArray *players, *sources, *attached, *excluded;
static NSMutableSet *subIn, *subOut;
static AudioObjectPropertyListenerBlock change;
static dispatch_source_t timer, quitSignal, stopSignal;
static NSString *statusPath, *previous;
static BOOL pendingScan, voice, testing, ready, direct, playing, hasSelf;
static unsigned starts, ends, passes;
static OSStatus failure;
static double started, lastIO, retryAt, scanAt, idleAt, checkOutputAt;
static double now(void) {
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
}
static void reconcile(void);
static void scan(void);

static void status(void) {
    NSString *s = [NSString stringWithFormat:@"voice=%d inputs=%lu playing=%d mode=%@ io=%d "
                                             @"gain=%d starts=%u ends=%u checks=%u error=%d\n",
                                             voice, (unsigned long)sources.count, playing,
                                             direct ? @"mute"
                                             : io   ? @"fade"
                                                    : @"idle",
                                             ready,
                                             direct ? 0
                                             : io   ? atomic_load(&gainPercent)
                                                    : 100,
                                             starts, ends, passes, (int)failure];
    if (![previous isEqualToString:s]) {
        previous = s;
        [s writeToFile:statusPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
}
static bool stereo(const AudioBufferList *b, Float32 **left, Float32 **right, UInt32 *stride,
                   UInt32 *frames) {
    if (!b || !b->mNumberBuffers || !b->mBuffers[0].mData)
        return false;
    const AudioBuffer *a = b->mBuffers;
    if (b->mNumberBuffers == 1 && a[0].mNumberChannels == 2) {
        *stride = 2;
        *left = a[0].mData;
        *right = *left + 1;
    } else if (b->mNumberBuffers == 2 && a[0].mNumberChannels == 1 && a[1].mNumberChannels == 1 &&
               a[1].mData && a[0].mDataByteSize == a[1].mDataByteSize) {
        *stride = 1;
        *left = a[0].mData;
        *right = a[1].mData;
    } else
        return false;
    *frames = a[0].mDataByteSize / (*stride * sizeof(Float32));
    return *frames > 0;
}
static OSStatus render(AudioObjectID dev, const AudioTimeStamp *timestamp,
                       const AudioBufferList *in, const AudioTimeStamp *inputTime,
                       AudioBufferList *out, const AudioTimeStamp *outputTime, void *context) {
    (void)dev;
    (void)timestamp;
    (void)inputTime;
    (void)outputTime;
    (void)context;
    Float32 *il, *ir, *ol, *orr;
    UInt32 si, so, ni, no;
    if (!stereo(in, &il, &ir, &si, &ni) || !stereo(out, &ol, &orr, &so, &no) || ni != no) {
        atomic_store(&invalidBuffers, true);
        return noErr;
    }
    bool mute = atomic_load(&silence);
    float gain = 0;
    for (UInt32 i = 0; i < ni; i++) {
        gain = advance(&envelope, mute);
        ol[i * so] = mute && gain == 0 ? 0 : il[i * si] * gain;
        orr[i * so] = mute && gain == 0 ? 0 : ir[i * si] * gain;
    }
    atomic_store(&gainPercent, (int)(gain * 100 + 0.5f));
    atomic_fetch_add(&callbacks, 1);
    return noErr;
}
static AudioObjectID currentOutput(void) {
    AudioObjectID d = 0;
    readProperty(systemID, kAudioHardwarePropertyDefaultOutputDevice, &d, sizeof(d));
    return d;
}
static BOOL hasNoInputs(AudioObjectID d) {
    AudioObjectPropertyAddress a = {kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput, 0};
    UInt32 sz = 0;
    return !AudioObjectGetPropertyDataSize(d, &a, 0, NULL, &sz) && sz == 0;
}
static BOOL streamOK(AudioObjectID dev, UInt32 scope, double *sr) {
    AudioStreamBasicDescription fmt = {0};
    UInt32 n = sizeof(fmt);
    AudioObjectPropertyAddress a = {kAudioDevicePropertyStreamFormat, scope, 0};
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &n, &fmt))
        return NO;
    if (fmt.mFormatID != kAudioFormatLinearPCM || !(fmt.mFormatFlags & kAudioFormatFlagIsFloat) ||
        fmt.mBitsPerChannel != 32 || fmt.mChannelsPerFrame != 2 || fmt.mSampleRate < 8000)
        return NO;
    *sr = fmt.mSampleRate;
    return YES;
}
static void teardown(void) {
    if (device && io) {
        AudioDeviceStop(device, io);
        AudioDeviceDestroyIOProcID(device, io);
    }
    io = NULL;
    if (device)
        AudioHardwareDestroyAggregateDevice(device);
    device = 0;
    if (tap) {
        OSStatus e = AudioHardwareDestroyProcessTap(tap);
        if (e && e != kAudioHardwareBadObjectError)
            exit(2);
    }
    tap = 0;
    output = 0;
    attached = nil;
    direct = NO;
    ready = NO;
    lastCount = 0;
    idleAt = 0;
}
static OSStatus createTap(BOOL simple, NSString *uid) {
    // Always exclude every audio process belonging to this executable.
    // An exclusion tap includes newly started sources without rebuilding the audio graph.
    if (!hasSelf || !excluded.count)
        return -11;
    BOOL selfFound = NO;
    for (NSNumber *v in excluded)
        if (pidFor(v.unsignedIntValue) == getpid())
            selfFound = YES;
    if (!selfFound)
        return -12;
    CATapDescription *d =
        simple ? [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:excluded]
               : [[CATapDescription alloc] initExcludingProcesses:excluded
                                                     andDeviceUID:uid
                                                       withStream:0];
    d.privateTap = YES;
    d.name = @"语音静音 · 媒体播放";
    d.exclusive = YES;
    d.processRestoreEnabled = NO;
    d.muteBehavior = simple ? CATapMuted : CATapMutedWhenTapped;
    OSStatus err = AudioHardwareCreateProcessTap(d, &tap);
    if (err || !tap)
        return err ?: -13;
    attached = excluded;
    direct = simple;
    return 0;
}
static NSString *readUID(AudioObjectID obj, UInt32 key) {
    CFStringRef s = NULL;
    if (readProperty(obj, key, &s, sizeof(s)))
        return nil;
    return CFBridgingRelease(s);
}
static OSStatus startFade(void) {
    double sampleRate = 0, inputRate = 0, outputRate = 0;
    output = currentOutput();
    if (!output || !hasNoInputs(output) ||
        !streamOK(output, kAudioDevicePropertyScopeOutput, &sampleRate))
        return -14;
    NSString *uid = readUID(output, kAudioDevicePropertyDeviceUID);
    if (!uid)
        return -15;
    OSStatus e = createTap(NO, uid);
    if (e)
        return e;
    NSString *tid = readUID(tap, kAudioTapPropertyUID);
    if (!tid)
        return -16;
    NSDictionary *desc = @{
        @kAudioAggregateDeviceNameKey : @"语音静音 · 本机播放",
        @kAudioAggregateDeviceUIDKey : NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey : @YES,
        @kAudioAggregateDeviceIsStackedKey : @NO,
        @kAudioAggregateDeviceMainSubDeviceKey : uid,
        @kAudioAggregateDeviceSubDeviceListKey : @[
            @{@kAudioSubDeviceUIDKey : uid}
        ],
        @kAudioAggregateDeviceTapAutoStartKey : @YES,
        @kAudioAggregateDeviceTapListKey : @[
            @{@kAudioSubTapUIDKey : tid,
              @kAudioSubTapDriftCompensationKey : @YES}
        ]
    };
    e = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)desc, &device);
    if (e || !device)
        return e ?: -17;
    if (!streamOK(device, kAudioDevicePropertyScopeInput, &inputRate) ||
        !streamOK(device, kAudioDevicePropertyScopeOutput, &outputRate) ||
        inputRate != outputRate || outputRate != sampleRate || !hasNoInputs(output))
        return -18;
    envelope = makeCurve(sampleRate, voice);
    atomic_store(&silence, voice);
    atomic_store(&gainPercent, voice ? 0 : 100);
    atomic_store(&invalidBuffers, false);
    atomic_store(&callbacks, 0);
    e = AudioDeviceCreateIOProcID(device, render, NULL, &io);
    if (e)
        return e;
    e = AudioDeviceStart(device, io);
    started = lastIO = now();
    lastCount = 0;
    return e;
}
static BOOL active(NSArray *ids, UInt32 key) {
    for (NSNumber *n in ids)
        if (running(n.unsignedIntValue, key))
            return YES;
    return NO;
}
static void fallback(OSStatus e) {
    teardown();
    failure = e;
    retryAt = now() + 30;
    testing = NO;
}
// A stopped player may immediately stop callbacks. Only a live source or
// an explicit audio check can time out. Ordinary pauses need no retry delay.
static BOOL streamStalled(BOOL live, BOOL checking, BOOL received, double elapsed) {
    return (live || checking) && elapsed > (received ? 0.65 : 1.2);
}
static void reconcile(void) {
    BOOL mic = active(sources, kAudioProcessPropertyIsRunningInput);
    if (mic != voice) {
        voice = mic;
        atomic_store(&silence, mic);
        if (mic)
            starts++;
        else
            ends++;
    }
    double t = now();
    if (t >= checkOutputAt) {
        playing = active(players, kAudioProcessPropertyIsRunningOutput);
        checkOutputAt = t + (io ? 0.25 : 0.09);
    }
    if (tap &&
        (![excluded isEqualToArray:attached] || (direct && (!voice || (playing && t >= retryAt)))))
        teardown();
    if (io) {
        unsigned n = atomic_load(&callbacks);
        if (n != lastCount) {
            lastCount = n;
            lastIO = t;
            ready = YES;
        }
        if (atomic_load(&invalidBuffers))
            fallback(-19);
        else if (streamStalled(playing, testing, ready, t - lastIO))
            fallback(-20);
        else if (testing && ready && t - started > 0.38) {
            passes++;
            testing = NO;
            if (!playing)
                teardown();
        } else if (playing || testing)
            idleAt = 0;
        else if (!idleAt)
            idleAt = t;
        else if (t - idleAt > 1.2)
            teardown();
    }
    if (!tap && hasSelf && (playing || testing) && t >= retryAt) {
        OSStatus e = startFade();
        if (e)
            fallback(e);
        else
            failure = 0;
    }
    if (!tap && voice && hasSelf && (!playing || t < retryAt)) {
        OSStatus e = createTap(YES, nil);
        if (e) {
            failure = e;
            teardown();
        }
    }
    status();
}
static void watch(NSArray *ids, NSMutableSet *old, UInt32 selector) {
    AudioObjectPropertyAddress a = address(selector);
    for (NSNumber *n in old.allObjects)
        if (![ids containsObject:n]) {
            AudioObjectRemovePropertyListenerBlock(n.unsignedIntValue, &a,
                                                   dispatch_get_main_queue(), change);
            [old removeObject:n];
        }
    for (NSNumber *n in ids)
        if (![old containsObject:n]) {
            if (!AudioObjectAddPropertyListenerBlock(n.unsignedIntValue, &a,
                                                     dispatch_get_main_queue(), change))
                [old addObject:n];
        }
}
static void scan(void) {
    scanAt = now() + 3;
    NSMutableArray *s = [NSMutableArray array], *p = [NSMutableArray array],
                   *x = [NSMutableArray array];
    NSArray *all = objects();
    if (!all) {
        hasSelf = NO;
        teardown();
        failure = -1;
        scanAt = now() + 0.25;
        status();
        return;
    }
    hasSelf = NO;
    checkOutputAt = 0;
    for (NSNumber *n in all) {
        NSString *bid = bundleID(n.unsignedIntValue);
        if (isInput(bid))
            [s addObject:n];
        pid_t pid = pidFor(n.unsignedIntValue);
        if (pid == getpid())
            hasSelf = YES;
        if (protectedOutput(bid, pid))
            [x addObject:n];
        else if (pid > 0)
            [p addObject:n];
    }
    excluded = [x sortedArrayUsingSelector:@selector(compare:)];
    sources = [s copy];
    players = [p sortedArrayUsingSelector:@selector(compare:)];
    watch(sources, subIn, kAudioProcessPropertyIsRunningInput);
    watch(players, subOut, kAudioProcessPropertyIsRunningOutput);
    if (io && currentOutput() != output) {
        teardown();
        retryAt = 0;
    }
    reconcile();
}
static void scheduleScan(void) {
    if (pendingScan)
        return;
    pendingScan = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                   ^{
                       pendingScan = NO;
                       scan();
                   });
}
static dispatch_source_t signalWatcher(int sig) {
    signal(sig, SIG_IGN);
    dispatch_source_t source =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, sig, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(source, ^{
        teardown();
        [[NSFileManager defaultManager] removeItemAtPath:statusPath error:NULL];
        exit(0);
    });
    dispatch_resume(source);
    return source;
}
int main(void) {
    @autoreleasepool {
        statusPath = [NSTemporaryDirectory()
            stringByAppendingPathComponent:@"local.wetype.douyinmute.status"];
        NSString *flag = [statusPath stringByAppendingString:@".check"];
        testing = [[NSFileManager defaultManager] fileExistsAtPath:flag];
        if (testing)
            [[NSFileManager defaultManager] removeItemAtPath:flag error:NULL];
        subIn = [NSMutableSet set];
        subOut = [NSMutableSet set];
        change = ^(UInt32 count, const AudioObjectPropertyAddress *props) {
            @autoreleasepool {
                for (UInt32 i = 0; i < count; i++) {
                    switch (props[i].mSelector) {
                    case kAudioProcessPropertyIsRunningInput:
                        reconcile();
                        break;
                    case kAudioProcessPropertyIsRunningOutput:
                        checkOutputAt = 0;
                        reconcile();
                        break;
                    case kAudioHardwarePropertyServiceRestarted:
                        exit(2);
                    case kAudioHardwarePropertyDefaultOutputDevice:
                        retryAt = 0;
                        scheduleScan();
                        break;
                    default:
                        scheduleScan();
                        break;
                    }
                }
            }
        };
        quitSignal = signalWatcher(SIGTERM);
        stopSignal = signalWatcher(SIGINT);
        UInt32 keys[] = {kAudioHardwarePropertyProcessObjectList,
                         kAudioHardwarePropertyServiceRestarted,
                         kAudioHardwarePropertyDefaultOutputDevice};
        for (int i = 0; i < 3; i++) {
            AudioObjectPropertyAddress a = address(keys[i]);
            AudioObjectAddPropertyListenerBlock(systemID, &a, dispatch_get_main_queue(), change);
        }
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(timer, ^{
            @autoreleasepool {
                if (now() >= scanAt)
                    scan();
                else if (players.count || voice || tap)
                    reconcile();
                static int old = 0;
                int ms = io || voice ? 20 : players.count ? 90 : 950;
                if (ms != old) {
                    old = ms;
                    uint64_t ns = (uint64_t)ms * NSEC_PER_MSEC;
                    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, ns), ns,
                                              ns / 10);
                }
            }
        });
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC),
                                  NSEC_PER_SEC, 2 * NSEC_PER_MSEC);
        dispatch_resume(timer);
        scan();
    }
    [[NSRunLoop mainRunLoop] run];
    return 0;
}
