#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Assets.h"
#import "../../UI/OverlayButtonHost.h"
#import "../../Runtime/Localization.h"
#import "../Downloads/DownloadLog.h"

#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>

static IMP OriginalSetLoopMode;
static IMP OriginalAutonavInit;

static BOOL YTMACELoopActive(void) {
    return YTMACEFeatureEnabled(YTMACELoopKey) &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"defaultLoop_enabled"];
}

@interface YTMACELoopCoordinator : NSObject
+ (instancetype)sharedCoordinator;
@property(nonatomic, weak) UIView *overlay;
@property(nonatomic, weak) UIButton *button;
@property(nonatomic, weak) AVPlayer *player;
@property(nonatomic, copy) NSString *loopedVideo;
- (void)toggleLoop;
- (void)updateButton;
@end

@implementation YTMACELoopCoordinator

+ (instancetype)sharedCoordinator {
    static YTMACELoopCoordinator *coordinator;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        coordinator = [YTMACELoopCoordinator new];
        [NSNotificationCenter.defaultCenter
            addObserver:coordinator
               selector:@selector(playerFinished:)
                   name:AVPlayerItemDidPlayToEndTimeNotification
                 object:nil];
        // YouTube's player isn't an AVPlayer, so the end notification above never comes for it:
        // watch its playback time and replay just before the end instead.
        [NSNotificationCenter.defaultCenter
            addObserver:coordinator
               selector:@selector(playbackTimeChanged:)
                   name:@"YTMACEPlaybackTimeDidChange"
                 object:nil];
    });
    return coordinator;
}

- (void)updateButton {
    self.button.tintColor = YTMACELoopActive()
        ? UIColor.systemRedColor
        : UIColor.whiteColor;
    // The ⋯ menu row reads this to show whether loop is on.
    self.button.accessibilityValue = YTMACELoopActive() ? YTMACELocalized(@"On") : nil;
}

static double YTMACELoopDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return 0.0;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

- (void)playbackTimeChanged:(NSNotification *)notification {
    if (!YTMACELoopActive()) return;
    id player = notification.object;
    const double time = [notification.userInfo[@"time"] doubleValue];
    const double total = YTMACELoopDouble(player, @"currentVideoTotalMediaTime");
    if (total <= 1.0) return;  // live streams have no end
    SEL videoIDSelector = NSSelectorFromString(@"currentVideoID");
    NSString *videoID = [player respondsToSelector:videoIDSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(player, videoIDSelector) : nil;
    // Once per pass: re-arm when playback is back away from the end.
    if (time < total - 2.0) {
        if ([self.loopedVideo isEqualToString:videoID]) self.loopedVideo = nil;
        return;
    }
    if (time < total - 0.5 || (videoID != nil && [self.loopedVideo isEqualToString:videoID])) return;
    self.loopedVideo = videoID ?: @"";
    YTMACEDebugLog(@"loop", @"replay %@ at %.2f of %.2f", videoID, time, total);
    @try {
        if ([player respondsToSelector:NSSelectorFromString(@"replayWithSeekSource:")]) {
            ((void (*)(id, SEL, int))objc_msgSend)(player, NSSelectorFromString(@"replayWithSeekSource:"), 0);
        } else if ([player respondsToSelector:@selector(seekToTime:)]) {
            ((void (*)(id, SEL, double))objc_msgSend)(player, @selector(seekToTime:), 0.0);
            if ([player respondsToSelector:@selector(play)]) ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
        }
    } @catch (__unused NSException *exception) {
    }
}

- (AVPlayer *)playerInLayer:(CALayer *)layer {
    if ([layer isKindOfClass:AVPlayerLayer.class]) {
        AVPlayer *player = ((AVPlayerLayer *)layer).player;
        if (player != nil) {
            return player;
        }
    }
    for (CALayer *child in layer.sublayers) {
        AVPlayer *player = [self playerInLayer:child];
        if (player != nil) {
            return player;
        }
    }
    return nil;
}

- (AVPlayer *)activePlayer {
    UIView *root = self.overlay;
    while (root.superview != nil) {
        root = root.superview;
    }
    return [self playerInLayer:root.layer];
}

- (id)autonavController {
    SEL eventsSelector = NSSelectorFromString(@"eventsDelegate");
    id delegate = [self.overlay respondsToSelector:eventsSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(self.overlay, eventsSelector)
        : nil;
    SEL parentSelector = NSSelectorFromString(@"parentViewController");
    id parent = [delegate respondsToSelector:parentSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(delegate, parentSelector)
        : nil;
    SEL overlaySelector = NSSelectorFromString(@"activeVideoPlayerOverlay");
    id playerOverlay = [parent respondsToSelector:overlaySelector]
        ? ((id (*)(id, SEL))objc_msgSend)(parent, overlaySelector)
        : nil;
    @try {
        return [playerOverlay valueForKey:@"_autonavController"];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

- (void)playerFinished:(NSNotification *)notification {
    if (!YTMACELoopActive() || notification.object != self.player.currentItem) {
        return;
    }
    [self.player seekToTime:kCMTimeZero
            toleranceBefore:kCMTimeZero
             toleranceAfter:kCMTimeZero
          completionHandler:^(__unused BOOL finished) {
              [self.player play];
          }];
}

- (void)toggleLoop {
    BOOL enabled = ![NSUserDefaults.standardUserDefaults
        boolForKey:@"defaultLoop_enabled"];
    [NSUserDefaults.standardUserDefaults setBool:enabled
                                          forKey:@"defaultLoop_enabled"];
    id controller = [self autonavController];
    SEL loopSelector = NSSelectorFromString(@"setLoopMode:");
    if ([controller respondsToSelector:loopSelector]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(
            controller, loopSelector, enabled ? 2 : 0
        );
    }
    self.player = [self activePlayer];
    self.player.actionAtItemEnd = enabled
        ? AVPlayerActionAtItemEndNone
        : AVPlayerActionAtItemEndPause;
    [self updateButton];
}

@end

static void YTMACESetLoopMode(id receiver, SEL selector, NSInteger mode) {
    NSInteger effective = YTMACELoopActive() ? 2 : mode;
    if (OriginalSetLoopMode != NULL) {
        ((void (*)(id, SEL, NSInteger))OriginalSetLoopMode)(
            receiver, selector, effective
        );
    }
}

static id YTMACEAutonavInit(id receiver, SEL selector, id parentResponder) {
    id result = OriginalAutonavInit == NULL
        ? receiver
        : ((id (*)(id, SEL, id))OriginalAutonavInit)(
            receiver, selector, parentResponder
        );
    if (YTMACELoopActive()) {
        SEL loopSelector = NSSelectorFromString(@"setLoopMode:");
        if ([result respondsToSelector:loopSelector]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(
                result, loopSelector, 2
            );
        }
    }
    return result;
}

void YTMACEInstallLoopHooks(void) {
    YTMACEInstallInstanceHook(@"YTAutoplayAutonavController",
                              @"setLoopMode:",
                              (IMP)YTMACESetLoopMode,
                              &OriginalSetLoopMode);
    YTMACEInstallInstanceHook(@"YTAutoplayAutonavController",
                              @"initWithParentResponder:",
                              (IMP)YTMACEAutonavInit,
                              &OriginalAutonavInit);

    YTMACERegisterOverlayConfigurator(@"loop", ^(UIView *overlay, UIStackView *stack) {
        YTMACELoopCoordinator *coordinator = YTMACELoopCoordinator.sharedCoordinator;
        coordinator.overlay = overlay;
        UIButton *button = YTMACEOverlayButton(
            stack,
            @"YTMACE Loop",
            @"repeat",
            coordinator,
            @selector(toggleLoop)
        );
        UIImageSymbolConfiguration *configuration =
            [UIImageSymbolConfiguration configurationWithPointSize:21.0
                                                            weight:UIImageSymbolWeightMedium];
        [button setImage:[[YTMACEAssetImage(@"repeat_24pt_3x_Normal", @"repeat")
            imageByApplyingSymbolConfiguration:configuration]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
                  forState:UIControlStateNormal];
        coordinator.button = button;
        button.hidden = !YTMACEFeatureEnabled(YTMACELoopKey);
        [coordinator updateButton];
    });
}
