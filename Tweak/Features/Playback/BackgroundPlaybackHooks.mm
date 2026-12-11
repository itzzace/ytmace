#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>

static IMP OriginalPlayableInBackground;
static IMP OriginalMLPlayableInBackground;
static IMP OriginalBackgroundEnabled;
static IMP OriginalPlayableInPiP;

static BOOL YTMACEBackgroundBoolean(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEBackgroundPlaybackKey)) {
        return YES;
    }

    IMP original = NULL;
    if ([NSStringFromSelector(selector) isEqualToString:@"isPlayableInBackground"]) {
        original = OriginalPlayableInBackground;
    } else if ([NSStringFromSelector(selector) isEqualToString:@"playableInBackground"]) {
        original = OriginalMLPlayableInBackground;
    } else {
        original = OriginalBackgroundEnabled;
    }
    return original == NULL
        ? NO
        : ((BOOL (*)(id, SEL))original)(receiver, selector);
}

static BOOL YTMACEPlayableInPiP(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEBackgroundPlaybackKey) || YTMACEFeatureEnabled(YTMACEPiPKey)) return YES;
    return OriginalPlayableInPiP != NULL &&
        ((BOOL (*)(id, SEL))OriginalPlayableInPiP)(receiver, selector);
}

// With background play on, iOS puts YouTube's Now Playing in the Dynamic
// Island even while the app is open. Hold the info back while the app is
// active and hand it over as soon as the app resigns active.
static IMP OriginalSetNowPlayingInfo;
static NSDictionary *YTMACEHeldNowPlaying;
static BOOL YTMACEAppActive;

static void YTMACESetNowPlaying(id center, SEL selector, NSDictionary *info) {
    if (YTMACEAppActive && YTMACEFeatureEnabled(YTMACEBackgroundPlaybackKey)) {
        @synchronized ([MPNowPlayingInfoCenter class]) {
            YTMACEHeldNowPlaying = [info copy];
        }
        ((void (*)(id, SEL, NSDictionary *))OriginalSetNowPlayingInfo)(center, selector, nil);
        return;
    }
    ((void (*)(id, SEL, NSDictionary *))OriginalSetNowPlayingInfo)(center, selector, info);
}

static void YTMACEReleaseNowPlaying(void) {
    NSDictionary *info;
    @synchronized ([MPNowPlayingInfoCenter class]) {
        info = YTMACEHeldNowPlaying;
        YTMACEHeldNowPlaying = nil;
    }
    if (info == nil || OriginalSetNowPlayingInfo == NULL) return;
    ((void (*)(id, SEL, NSDictionary *))OriginalSetNowPlayingInfo)(
        [MPNowPlayingInfoCenter defaultCenter], @selector(setNowPlayingInfo:), info);
}

static void YTMACEInstallNowPlayingHold(void) {
    if (!YTMACEInstallInstanceHook(@"MPNowPlayingInfoCenter",
                                   @"setNowPlayingInfo:",
                                   (IMP)YTMACESetNowPlaying,
                                   &OriginalSetNowPlayingInfo)) return;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                     queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *note) {
        YTMACEAppActive = YES;
        if (!YTMACEFeatureEnabled(YTMACEBackgroundPlaybackKey)) return;
        MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
        NSDictionary *current = center.nowPlayingInfo;
        if (current != nil) center.nowPlayingInfo = current;
    }];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil
                     queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *note) {
        YTMACEAppActive = NO;
        YTMACEReleaseNowPlaying();
    }];
}

void YTMACEInstallBackgroundPlaybackHooks(void) {
    YTMACEInstallNowPlayingHold();
    YTMACEInstallInstanceHook(@"YTIPlayabilityStatus",
                              @"isPlayableInPictureInPicture",
                              (IMP)YTMACEPlayableInPiP,
                              &OriginalPlayableInPiP);
    YTMACEInstallInstanceHook(@"YTIPlayabilityStatus",
                              @"isPlayableInBackground",
                              (IMP)YTMACEBackgroundBoolean,
                              &OriginalPlayableInBackground);
    YTMACEInstallInstanceHook(@"MLVideo",
                              @"playableInBackground",
                              (IMP)YTMACEBackgroundBoolean,
                              &OriginalMLPlayableInBackground);
    if (!YTMACEInstallInstanceHook(
            @"YTIBackgroundOfflineSettingCategoryEntryRenderer",
            @"isBackgroundEnabled",
            (IMP)YTMACEBackgroundBoolean,
            &OriginalBackgroundEnabled)) {
        YTMACEAddInstanceMethod(
            @"YTIBackgroundOfflineSettingCategoryEntryRenderer",
            @"isBackgroundEnabled",
            (IMP)YTMACEBackgroundBoolean,
            "B@:"
        );
    }
}
