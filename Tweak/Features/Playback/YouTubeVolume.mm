// YouTube's own volume, separate from the phone's. The player's audio objects
// get their volume multiplied by this level, so it can go quieter than the
// phone or louder than 100%. The level is saved, and only applies while a
// gesture side is set to YouTube Volume Boost.
#import "YouTubeVolume.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const YTMACEYouTubeVolumeLevelKey = @"YTMACE.Preference.Gestures.YouTubeVolumeLevel";
static const NSInteger YTMACEYouTubeVolumeAction = 5;

static double YTMACEYouTubeVolumeLevel = 1.0;
static BOOL YTMACEYouTubeVolumeOn;
static NSHashTable *YTMACEYouTubeVolumeTargets;
static const void *YTMACEYouTubeVolumeBaseKey = &YTMACEYouTubeVolumeBaseKey;

static IMP OriginalRendererSetVolume;
static IMP OriginalPlayerSetVolume;
static IMP OriginalRendererInit;
static IMP OriginalPlayerInit;
static IMP OriginalPlayerInitWithItem;
static IMP OriginalSynchronizerAddRenderer;

double YTMACEYouTubeVolumeMax(void) {
    double max = [YTMACEPreferenceObject(@"YTMACE.Preference.Gestures.YouTubeVolumeMax") doubleValue];
    return max >= 1.0 ? MIN(8.0, max) : 4.0;
}

double YTMACEYouTubeVolume(void) {
    return YTMACEYouTubeVolumeLevel;
}

static BOOL YTMACEYouTubeVolumeGestureOn(void) {
    return [YTMACEPreferenceObject(@"YTMACE.Preference.Gestures.LeftAction") integerValue] == YTMACEYouTubeVolumeAction ||
        [YTMACEPreferenceObject(@"YTMACE.Preference.Gestures.RightAction") integerValue] == YTMACEYouTubeVolumeAction;
}

// The multiplier actually used on the player: 100% while the gesture is off.
static double YTMACEYouTubeVolumeEffective(void) {
    return YTMACEYouTubeVolumeOn ? YTMACEYouTubeVolumeLevel : 1.0;
}

static IMP YTMACEYouTubeVolumeOriginal(id target) {
    return [target isKindOfClass:AVPlayer.class] ? OriginalPlayerSetVolume : OriginalRendererSetVolume;
}

static float YTMACEYouTubeVolumeBase(id target) {
    NSNumber *base = objc_getAssociatedObject(target, YTMACEYouTubeVolumeBaseKey);
    return base != nil ? base.floatValue : 1.0f;
}

static void YTMACEYouTubeVolumeApply(id target) {
    IMP original = YTMACEYouTubeVolumeOriginal(target);
    if (original == NULL) return;
    float volume = (float)(YTMACEYouTubeVolumeBase(target) * YTMACEYouTubeVolumeEffective());
    ((void (*)(id, SEL, float))original)(target, @selector(setVolume:), volume);
}

static void YTMACEYouTubeVolumeTrack(id target) {
    if (target == nil) return;
    @synchronized (YTMACEYouTubeVolumeTargets) {
        if ([YTMACEYouTubeVolumeTargets containsObject:target]) return;
        [YTMACEYouTubeVolumeTargets addObject:target];
    }
    // A player made after the level changed starts at the level too.
    if (YTMACEYouTubeVolumeEffective() != 1.0) {
        dispatch_async(dispatch_get_main_queue(), ^{ YTMACEYouTubeVolumeApply(target); });
    }
}

static void YTMACEYouTubeVolumeApplyAll(void) {
    NSArray *targets;
    @synchronized (YTMACEYouTubeVolumeTargets) {
        targets = YTMACEYouTubeVolumeTargets.allObjects;
    }
    for (id target in targets) YTMACEYouTubeVolumeApply(target);
    YTMACEDebugLog(@"ytvolume", @"level %.0f%% on=%d on %lu players",
                   YTMACEYouTubeVolumeLevel * 100.0, YTMACEYouTubeVolumeOn, (unsigned long)targets.count);
}

void YTMACESetYouTubeVolume(double level) {
    level = MIN(YTMACEYouTubeVolumeMax(), MAX(0.0, level));
    if (fabs(level - YTMACEYouTubeVolumeLevel) < 0.001) return;
    YTMACEYouTubeVolumeLevel = level;
    // Saved straight to defaults so a swipe doesn't post a change per step.
    [NSUserDefaults.standardUserDefaults setDouble:level forKey:YTMACEYouTubeVolumeLevelKey];
    YTMACEYouTubeVolumeApplyAll();
}

static void YTMACEYouTubeVolumeRefresh(BOOL apply) {
    BOOL on = YTMACEYouTubeVolumeGestureOn();
    double level = MIN(YTMACEYouTubeVolumeMax(), YTMACEYouTubeVolumeLevel);
    if (on == YTMACEYouTubeVolumeOn && fabs(level - YTMACEYouTubeVolumeLevel) < 0.001) return;
    YTMACEYouTubeVolumeOn = on;
    YTMACEYouTubeVolumeLevel = level;
    if (apply) YTMACEYouTubeVolumeApplyAll();
}

static void YTMACERendererSetVolume(id self, SEL _cmd, float volume) {
    objc_setAssociatedObject(self, YTMACEYouTubeVolumeBaseKey, @(volume), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEYouTubeVolumeTrack(self);
    ((void (*)(id, SEL, float))OriginalRendererSetVolume)(self, _cmd, (float)(volume * YTMACEYouTubeVolumeEffective()));
}

static void YTMACEPlayerSetVolume(id self, SEL _cmd, float volume) {
    objc_setAssociatedObject(self, YTMACEYouTubeVolumeBaseKey, @(volume), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEYouTubeVolumeTrack(self);
    ((void (*)(id, SEL, float))OriginalPlayerSetVolume)(self, _cmd, (float)(volume * YTMACEYouTubeVolumeEffective()));
}

static id YTMACERendererInit(id self, SEL _cmd) {
    id result = ((id (*)(id, SEL))OriginalRendererInit)(self, _cmd);
    YTMACEYouTubeVolumeTrack(result);
    return result;
}

static id YTMACEPlayerInit(id self, SEL _cmd) {
    id result = ((id (*)(id, SEL))OriginalPlayerInit)(self, _cmd);
    YTMACEYouTubeVolumeTrack(result);
    return result;
}

static id YTMACEPlayerInitWithItem(id self, SEL _cmd, id item) {
    id result = ((id (*)(id, SEL, id))OriginalPlayerInitWithItem)(self, _cmd, item);
    YTMACEYouTubeVolumeTrack(result);
    return result;
}

static void YTMACESynchronizerAddRenderer(id self, SEL _cmd, id renderer) {
    ((void (*)(id, SEL, id))OriginalSynchronizerAddRenderer)(self, _cmd, renderer);
    if ([renderer isKindOfClass:AVSampleBufferAudioRenderer.class]) YTMACEYouTubeVolumeTrack(renderer);
}

void YTMACEInstallYouTubeVolumeHooks(void) {
    YTMACEYouTubeVolumeTargets = [NSHashTable weakObjectsHashTable];
    id saved = [NSUserDefaults.standardUserDefaults objectForKey:YTMACEYouTubeVolumeLevelKey];
    if ([saved isKindOfClass:NSNumber.class]) YTMACEYouTubeVolumeLevel = MAX(0.0, [saved doubleValue]);
    YTMACEYouTubeVolumeRefresh(NO);
    [NSNotificationCenter.defaultCenter addObserverForName:YTMACEPreferencesDidChangeNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        YTMACEYouTubeVolumeRefresh(YES);
    }];
    YTMACEInstallInstanceHook(@"AVSampleBufferAudioRenderer", @"setVolume:",
                              (IMP)YTMACERendererSetVolume, &OriginalRendererSetVolume);
    YTMACEInstallInstanceHook(@"AVSampleBufferAudioRenderer", @"init",
                              (IMP)YTMACERendererInit, &OriginalRendererInit);
    YTMACEInstallInstanceHook(@"AVSampleBufferRenderSynchronizer", @"addRenderer:",
                              (IMP)YTMACESynchronizerAddRenderer, &OriginalSynchronizerAddRenderer);
    YTMACEInstallInstanceHook(@"AVPlayer", @"setVolume:",
                              (IMP)YTMACEPlayerSetVolume, &OriginalPlayerSetVolume);
    YTMACEInstallInstanceHook(@"AVPlayer", @"init",
                              (IMP)YTMACEPlayerInit, &OriginalPlayerInit);
    YTMACEInstallInstanceHook(@"AVPlayer", @"initWithPlayerItem:",
                              (IMP)YTMACEPlayerInitWithItem, &OriginalPlayerInitWithItem);
}
