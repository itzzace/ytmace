#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>

static NSString *const YTMACERemoteSkipKey = @"YTMACE.Preference.Playback.RemoteSkip";
static NSString *const YTMACENowPlayingScrubKey = @"YTMACE.Preference.Playback.NowPlayingScrubDisabled";
static IMP OriginalRemoteSetEnabled;
static BOOL YTMACERemoteTargetsAdded;

static NSInteger YTMACERemoteSkipInterval(void) {
    if (!YTMACEMasterEnabled()) return 0;
    NSInteger value = [YTMACEPreferenceObject(YTMACERemoteSkipKey) integerValue];
    return value > 0 ? value : 0;
}

static id YTMACERemotePlayer(UIViewController *controller, NSUInteger depth) {
    if (controller == nil || depth > 14) return nil;
    if ([NSStringFromClass(controller.class) isEqualToString:@"YTPlayerViewController"]) {
        SEL current = NSSelectorFromString(@"currentVideoID");
        id value = [controller respondsToSelector:current]
            ? ((id (*)(id, SEL))objc_msgSend)(controller, current) : nil;
        if ([value isKindOfClass:NSString.class] && [value length] != 0) return controller;
    }
    for (UIViewController *child in controller.childViewControllers) {
        id found = YTMACERemotePlayer(child, depth + 1);
        if (found != nil) return found;
    }
    return YTMACERemotePlayer(controller.presentedViewController, depth + 1);
}

static MPRemoteCommandHandlerStatus YTMACERemoteSkip(double direction) {
    NSInteger interval = YTMACERemoteSkipInterval();
    if (interval <= 0) return MPRemoteCommandHandlerStatusCommandFailed;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            id player = YTMACERemotePlayer(window.rootViewController, 0);
            SEL timeSel = NSSelectorFromString(@"currentVideoMediaTime");
            SEL totalSel = NSSelectorFromString(@"currentVideoTotalMediaTime");
            SEL seekSel = NSSelectorFromString(@"seekToTime:");
            if (player == nil || ![player respondsToSelector:timeSel] || ![player respondsToSelector:seekSel]) continue;
            double time = ((double (*)(id, SEL))objc_msgSend)(player, timeSel) + direction * (double)interval;
            double total = [player respondsToSelector:totalSel]
                ? ((double (*)(id, SEL))objc_msgSend)(player, totalSel) : 0.0;
            if (total > 1.0) time = MIN(time, total - 0.5);
            ((void (*)(id, SEL, double))objc_msgSend)(player, seekSel, MAX(0.0, time));
            return MPRemoteCommandHandlerStatusSuccess;
        }
    }
    return MPRemoteCommandHandlerStatusNoActionableNowPlayingItem;
}

static BOOL YTMACEIsTrackCommand(id command) {
    MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
    return command == center.nextTrackCommand || command == center.previousTrackCommand;
}

// Lock screen and Control Center scrubbing, off so it can't be dragged by accident.
static BOOL YTMACENowPlayingScrubOff(void) {
    return YTMACEFeatureEnabled(YTMACENowPlayingScrubKey);
}

// True while the downloads player owns the lock screen controls.
static BOOL YTMACEDownloadRemoteActive;

static void YTMACERemoteSetEnabled(id receiver, SEL selector, BOOL enabled) {
    MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
    BOOL skipCommand = receiver == center.skipForwardCommand || receiver == center.skipBackwardCommand;
    if (YTMACENowPlayingScrubOff() && receiver == center.changePlaybackPositionCommand) {
        enabled = NO;
    }
    if (YTMACERemoteSkipInterval() > 0) {
        if (YTMACEIsTrackCommand(receiver)) enabled = NO;
        else if (skipCommand) enabled = YES;
    } else if (YTMACEDownloadRemoteActive) {
        // Skip buttons replace next and previous, so keep them off unless
        // Lock Screen Skip is on.
        if (YTMACEIsTrackCommand(receiver)) enabled = YES;
        else if (skipCommand) enabled = NO;
    }
    ((void (*)(id, SEL, BOOL))OriginalRemoteSetEnabled)(receiver, selector, enabled);
}

static void YTMACEConfigureRemoteSkip(void) {
    NSInteger interval = YTMACERemoteSkipInterval();
    MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
    if (YTMACENowPlayingScrubOff()) center.changePlaybackPositionCommand.enabled = NO;
    if (interval > 0 && !YTMACERemoteTargetsAdded) {
        YTMACERemoteTargetsAdded = YES;
        [center.skipForwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(__unused MPRemoteCommandEvent *event) {
            return YTMACERemoteSkip(1.0);
        }];
        [center.skipBackwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(__unused MPRemoteCommandEvent *event) {
            return YTMACERemoteSkip(-1.0);
        }];
    }
    if (!YTMACERemoteTargetsAdded) return;
    center.skipForwardCommand.preferredIntervals = @[@(MAX(interval, 1))];
    center.skipBackwardCommand.preferredIntervals = @[@(MAX(interval, 1))];
    center.skipForwardCommand.enabled = interval > 0;
    center.skipBackwardCommand.enabled = interval > 0;
    if (interval > 0) {
        center.nextTrackCommand.enabled = NO;
        center.previousTrackCommand.enabled = NO;
    }
}

static BOOL YTMACERemoteHookInstalled;

static void YTMACEEnsureRemoteHook(void) {
    if (YTMACERemoteHookInstalled) return;
    YTMACERemoteHookInstalled = YES;
    YTMACEInstallInstanceHook(@"MPRemoteCommand", @"setEnabled:",
                              (IMP)YTMACERemoteSetEnabled, &OriginalRemoteSetEnabled);
}

extern "C" void YTMACESetDownloadRemoteActive(BOOL active) {
    YTMACEDownloadRemoteActive = active;
    if (!active) return;
    YTMACEEnsureRemoteHook();
    MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
    NSInteger interval = YTMACERemoteSkipInterval();
    if (interval > 0) {
        center.skipForwardCommand.preferredIntervals = @[@(interval)];
        center.skipBackwardCommand.preferredIntervals = @[@(interval)];
    }
    // The hook picks the right state for each of these.
    center.skipForwardCommand.enabled = YES;
    center.skipBackwardCommand.enabled = YES;
    center.nextTrackCommand.enabled = YES;
    center.previousTrackCommand.enabled = YES;
    center.changePlaybackPositionCommand.enabled = YES;
}

__attribute__((constructor)) static void YTMACEInstallRemoteSkip(void) {
    void (^install)(void) = ^{
        if (!YTMACERemoteHookInstalled &&
            YTMACERemoteSkipInterval() <= 0 && !YTMACENowPlayingScrubOff()) return;
        YTMACEEnsureRemoteHook();
        YTMACEConfigureRemoteSkip();
    };
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), install);
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:YTMACEPreferencesDidChangeNotification object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        install();
    }];
}
