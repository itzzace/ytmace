#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const YTMACEOpenPausedKey =
    @"YTMACE.Preference.Playback.OpenPaused";
static NSString *const YTMACEAutoplayOffKey =
    @"YTMACE.Preference.Playback.AutoplayDisabled";

static IMP OriginalPlayAutoplay;
static IMP OriginalTriggerPendingAutoplay;
static IMP OriginalAdvanceToNext;
static IMP OriginalShouldAutonav;
static IMP OriginalSetWatchTransitionStartup;
static IMP OriginalInsertOrUpdateSingle;
static IMP OriginalSetSingleWatchTransition;


static NSString *YTMACELastPausedVideo;

static NSTimeInterval YTMACELastTouchTime;
static NSTimeInterval YTMACEUserNextTime;
static NSString *YTMACEUserNextOrigin;
static IMP OriginalSendEvent;


static int YTMACETransitionInt(id transition, NSString *name);

static void YTMACEPauseNow(id player) {
    if (player == nil) return;
    SEL pause = NSSelectorFromString(@"pause");
    if (![player respondsToSelector:pause]) return;
    ((void (*)(id, SEL))objc_msgSend)(player, pause);
}

void YTMACEOpenPausedVideoActivated(id player) {
    YTMACEApplyPreferredCaptionLanguage(player);
    if (!YTMACEFeatureEnabled(YTMACEOpenPausedKey)) return;
    NSString *videoID = nil;
    SEL getter = NSSelectorFromString(@"currentVideoID");
    if ([player respondsToSelector:getter]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(player, getter);
        if ([value isKindOfClass:NSString.class]) videoID = value;
    }
    if (videoID.length != 0 &&
        [videoID isEqualToString:YTMACELastPausedVideo]) {
        return;
    }
    YTMACELastPausedVideo = [videoID copy];

    __weak id weakPlayer = player;
    YTMACEPauseNow(player);
    const double delays[] = { 0.0, 0.15, 0.4, 0.8, 1.4 };
    for (size_t index = 0; index < sizeof(delays) / sizeof(delays[0]); index++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delays[index] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            YTMACEPauseNow(weakPlayer);
        });
    }
}

static BOOL YTMACEAutoplaySuppressed(void) {
    return YTMACEFeatureEnabled(YTMACEAutoplayOffKey);
}

static void YTMACEPlayAutoplay(id receiver, SEL selector) {
    if (YTMACEAutoplaySuppressed()) return;
    if (OriginalPlayAutoplay != NULL) {
        ((void (*)(id, SEL))OriginalPlayAutoplay)(receiver, selector);
    }
}

static void YTMACETriggerPendingAutoplay(id receiver, SEL selector) {
    if (YTMACEAutoplaySuppressed()) return;
    if (OriginalTriggerPendingAutoplay != NULL) {
        ((void (*)(id, SEL))OriginalTriggerPendingAutoplay)(receiver, selector);
    }
}

static void YTMACEAdvanceToNext(id receiver, SEL selector, BOOL autoplay,
                                BOOL internalTransition, id unplayableVideoID) {
    if (YTMACEAutoplaySuppressed() && autoplay) return;
    if (OriginalAdvanceToNext != NULL) {
        ((void (*)(id, SEL, BOOL, BOOL, id))OriginalAdvanceToNext)(
            receiver, selector, autoplay, internalTransition, unplayableVideoID);
    }
}








static BOOL YTMACEShouldAutonav(id receiver, SEL selector) {
    if (YTMACEAutoplaySuppressed()) return NO;
    return OriginalShouldAutonav != NULL
        ? ((BOOL (*)(id, SEL))OriginalShouldAutonav)(receiver, selector) : NO;
}


static int YTMACETransitionInt(id transition, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![transition respondsToSelector:selector]) return -999;
    return ((int (*)(id, SEL))objc_msgSend)(transition, selector);
}





static void YTMACESendEvent(id receiver, SEL selector, UIEvent *event) {
    if (event.type == UIEventTypeTouches) {
        YTMACELastTouchTime = CACurrentMediaTime();
    }
    if (OriginalSendEvent != NULL) {
        ((void (*)(id, SEL, id))OriginalSendEvent)(receiver, selector, event);
    }
}

static const int YTMACEAutoAdvanceSource = 6;
static const NSTimeInterval YTMACEUserNextWindow = 2.0;
static const NSTimeInterval YTMACETouchGraceWindow = 0.6;

static void YTMACENoteUserNextRequiringTouch(NSString *origin,
                                            BOOL requiresTouch) {
    const NSTimeInterval now = CACurrentMediaTime();
    if (requiresTouch &&
        (YTMACELastTouchTime == 0 || now - YTMACELastTouchTime > 1.5)) {
        return;
    }
    YTMACEUserNextTime = now;
    YTMACEUserNextOrigin = origin;
}

static void YTMACENoteUserNext(NSString *origin) {
    YTMACENoteUserNextRequiringTouch(origin, NO);
}

static BOOL YTMACEShouldDropTransition(id transition) {
    if (transition == nil) return NO;
    const int source = YTMACETransitionInt(transition, @"watchEndpointSource");
    const NSTimeInterval now = CACurrentMediaTime();
    const NSTimeInterval sinceTouch =
        YTMACELastTouchTime != 0 ? now - YTMACELastTouchTime : -1;
    const NSTimeInterval sinceUserNext =
        YTMACEUserNextTime != 0 ? now - YTMACEUserNextTime : -1;

    const BOOL userAsked =
        (sinceUserNext >= 0 && sinceUserNext <= YTMACEUserNextWindow) ||
        (sinceTouch >= 0 && sinceTouch <= YTMACETouchGraceWindow);
    return YTMACEAutoplaySuppressed() &&
        source == YTMACEAutoAdvanceSource && !userAsked;
}

static void YTMACESetWatchTransitionStartup(id receiver, SEL selector,
                                            id transition, BOOL onAppStartup) {
    if (!onAppStartup &&
        YTMACEShouldDropTransition(transition)) {
        return;
    }
    if (OriginalSetWatchTransitionStartup != NULL) {
        ((void (*)(id, SEL, id, BOOL))OriginalSetWatchTransitionStartup)(
            receiver, selector, transition, onAppStartup);
    }
}

static void YTMACEInsertOrUpdateSingle(id receiver, SEL selector,
                                       id transition) {
    if (YTMACEShouldDropTransition(transition)) return;
    if (OriginalInsertOrUpdateSingle != NULL) {
        ((void (*)(id, SEL, id))OriginalInsertOrUpdateSingle)(
            receiver, selector, transition);
    }
}

static void YTMACESetSingleWatchTransition(id receiver, SEL selector,
                                           id transition) {
    if (YTMACEShouldDropTransition(transition)) return;
    if (OriginalSetSingleWatchTransition != NULL) {
        ((void (*)(id, SEL, id))OriginalSetSingleWatchTransition)(
            receiver, selector, transition);
    }
}

static IMP OriginalUserNext[8];

static long long YTMACEUserNextRemote(id receiver, SEL selector, id command) {
    YTMACENoteUserNext(@"remoteNextTrack");
    return OriginalUserNext[7] != NULL
        ? ((long long (*)(id, SEL, id))OriginalUserNext[7])(receiver, selector,
                                                            command)
        : 0;
}

static void YTMACEUserNextSender0(id receiver, SEL selector, id sender) {
    YTMACENoteUserNext(@"overlayNext");
    if (OriginalUserNext[0] != NULL) {
        ((void (*)(id, SEL, id))OriginalUserNext[0])(receiver, selector, sender);
    }
}

static void YTMACEUserNextSender1(id receiver, SEL selector, id sender) {
    YTMACENoteUserNext(@"controlsNext");
    if (OriginalUserNext[1] != NULL) {
        ((void (*)(id, SEL, id))OriginalUserNext[1])(receiver, selector, sender);
    }
}

static void YTMACEUserNextVoid5(id receiver, SEL selector) {
    YTMACENoteUserNext(@"playerBarNext");
    if (OriginalUserNext[5] != NULL) {
        ((void (*)(id, SEL))OriginalUserNext[5])(receiver, selector);
    }
}

static void YTMACEUserNextVoid6(id receiver, SEL selector) {
    YTMACENoteUserNext(@"lockscreenNext");
    if (OriginalUserNext[6] != NULL) {
        ((void (*)(id, SEL))OriginalUserNext[6])(receiver, selector);
    }
}

static void YTMACEUserNextVoid2(id receiver, SEL selector) {
    YTMACENoteUserNext(@"miniplayerNext");
    if (OriginalUserNext[2] != NULL) {
        ((void (*)(id, SEL))OriginalUserNext[2])(receiver, selector);
    }
}

static void YTMACEUserNextPanel(id receiver, SEL selector,
                                unsigned long long index) {
    YTMACENoteUserNextRequiringTouch(@"panelSelect", YES);
    if (OriginalUserNext[3] != NULL) {
        ((void (*)(id, SEL, unsigned long long))OriginalUserNext[3])(
            receiver, selector, index);
    }
}

static void YTMACEUserNextEndpoint(id receiver, SEL selector, id endpoint) {
    YTMACENoteUserNext(@"nextFromEndpoint");
    if (OriginalUserNext[4] != NULL) {
        ((void (*)(id, SEL, id))OriginalUserNext[4])(receiver, selector,
                                                     endpoint);
    }
}

// Videos playing in the feed while scrolling or when a finger rests on a
// thumbnail (YouTube's "Playback in feeds").
static NSString *const YTMACEFeedPreviewsKey = @"YTMACE.Preference.Feed.InlinePlaybackDisabled";
static IMP OriginalInlineMutedEnabled;
static IMP OriginalInlineMutedPlaybackEnabled;

static BOOL YTMACEInlineMutedEnabled(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEFeedPreviewsKey)) return NO;
    return OriginalInlineMutedEnabled != NULL &&
        ((BOOL (*)(id, SEL))OriginalInlineMutedEnabled)(receiver, selector);
}

static BOOL YTMACEInlineMutedPlaybackEnabled(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEFeedPreviewsKey)) return NO;
    return OriginalInlineMutedPlaybackEnabled != NULL &&
        ((BOOL (*)(id, SEL))OriginalInlineMutedPlaybackEnabled)(receiver, selector);
}

void YTMACEInstallAutoplayHooks(void) {
    YTMACEInstallInstanceHook(@"YTHotConfig", @"isInlineMutedEnabled",
                              (IMP)YTMACEInlineMutedEnabled, &OriginalInlineMutedEnabled);
    YTMACEInstallInstanceHook(@"YTInlineMutedPlaybackContainerController", @"isInlineMutedPlayBackEnabled",
                              (IMP)YTMACEInlineMutedPlaybackEnabled, &OriginalInlineMutedPlaybackEnabled);
    YTMACEInstallInstanceHook(@"YTWatchFlowController", @"playAutoplay",
                              (IMP)YTMACEPlayAutoplay, &OriginalPlayAutoplay);
    YTMACEInstallInstanceHook(@"YTQueueController", @"triggerPendingAutoplay",
                              (IMP)YTMACETriggerPendingAutoplay,
                              &OriginalTriggerPendingAutoplay);
    YTMACEInstallInstanceHook(
        @"YTQueueController",
        @"advanceToNextWithAutoplay:isPlaybackControllerInternalTransition:"
         "unplayableVideoID:",
        (IMP)YTMACEAdvanceToNext, &OriginalAdvanceToNext);
    YTMACEInstallInstanceHook(@"YTWatchPlaybackController",
                              @"shouldAutonavToNextVideo",
                              (IMP)YTMACEShouldAutonav, &OriginalShouldAutonav);

    NSString *const layer = @"YTWatchLayerViewController";
    YTMACEInstallInstanceHook(layer, @"setWatchTransition:onAppStartup:",
                              (IMP)YTMACESetWatchTransitionStartup,
                              &OriginalSetWatchTransitionStartup);
    YTMACEInstallInstanceHook(layer, @"insertOrUpdateSingleWatchTransition:",
                              (IMP)YTMACEInsertOrUpdateSingle,
                              &OriginalInsertOrUpdateSingle);
    YTMACEInstallInstanceHook(layer, @"setSingleWatchTransition:",
                              (IMP)YTMACESetSingleWatchTransition,
                              &OriginalSetSingleWatchTransition);
    YTMACEInstallInstanceHook(@"UIApplication", @"sendEvent:",
                              (IMP)YTMACESendEvent, &OriginalSendEvent);

    YTMACEInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"didPressNext:",
        (IMP)YTMACEUserNextSender0, &OriginalUserNext[0]);
    YTMACEInstallInstanceHook(
        @"YTMainAppControlsOverlayView", @"didPressNext:",
        (IMP)YTMACEUserNextSender1, &OriginalUserNext[1]);
    YTMACEInstallInstanceHook(
        @"YTWatchFloatingMiniplayerViewController", @"didTapNext",
        (IMP)YTMACEUserNextVoid2, &OriginalUserNext[2]);
    YTMACEInstallInstanceHook(
        @"YTPlaylistPanelController", @"didSelectEntryAtIndex:",
        (IMP)YTMACEUserNextPanel, &OriginalUserNext[3]);
    YTMACEInstallInstanceHook(
        @"YTWatchPreviousController",
        @"handleNextButtonWithFromNavigationEndpoint:",
        (IMP)YTMACEUserNextEndpoint, &OriginalUserNext[4]);
    YTMACEInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"didPressPlayerBarNext",
        (IMP)YTMACEUserNextVoid5, &OriginalUserNext[5]);
    YTMACEInstallInstanceHook(
        @"YTWatchController", @"didPressNextTrackLockscreenButton",
        (IMP)YTMACEUserNextVoid6, &OriginalUserNext[6]);
    YTMACEInstallInstanceHook(
        @"YTRemoteCommandHandler", @"handleNextTrackCommand:",
        (IMP)YTMACEUserNextRemote, &OriginalUserNext[7]);
}
