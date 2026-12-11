#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import "DuoKit.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>

static NSString *const YTMACEAutoFullscreenKey = @"YTMACE.Preference.Player.AutoFullscreen";
static NSString *const YTMACEExitFullscreenKey = @"YTMACE.Preference.Player.ExitFullscreenAtEnd";

// Time to let the watch page finish opening or resizing before toggling fullscreen.
static const NSTimeInterval YTMACEFullscreenSettleDelay = 0.6;
// The Duo's outer screen is 466x678pt, the inner one 951x669pt.
static const CGFloat YTMACEDuoClosedMaxSide = 800.0;

static NSString *YTMACEFullscreenEnteredVideo;
static NSString *YTMACEFullscreenExitedVideo;

static IMP OriginalAllowedFullscreenOrientations;
static IMP OriginalWatchSupportedOrientations;
static IMP OriginalLegacyUpdateOrientations;
static IMP OriginalRequestFullscreenGeometry;
static IMP OriginalCompleteFullscreenPresentation;
static IMP OriginalWatchTransitionToSize;

static UIInterfaceOrientation YTMACEPreferredFullscreenOrientation(void) {
    if (!YTMACEMasterEnabled()) return UIInterfaceOrientationUnknown;

    id value = YTMACEPreferenceObject(YTMACEFullscreenOrientationKey);
    if ([value isEqual:@(YTMACEFullscreenOrientationLeft)]) return UIInterfaceOrientationLandscapeLeft;
    if ([value isEqual:@(YTMACEFullscreenOrientationRight)]) return UIInterfaceOrientationLandscapeRight;
    return UIInterfaceOrientationUnknown;
}

static UIInterfaceOrientationMask YTMACEFullscreenMask(UIInterfaceOrientation orientation) {
    return (UIInterfaceOrientationMask)(1UL << orientation);
}

static UIInterfaceOrientationMask YTMACEConstrainFullscreenLandscape(UIInterfaceOrientationMask mask) {
    if (!(mask & UIInterfaceOrientationMaskLandscape)) return mask;

    UIInterfaceOrientation preferred = YTMACEPreferredFullscreenOrientation();
    if (preferred == UIInterfaceOrientationUnknown) return mask;
    return (mask & ~UIInterfaceOrientationMaskLandscape) | YTMACEFullscreenMask(preferred);
}

// Keep YouTube's choice (vertical videos stay portrait) and only pick the
// landscape side.
static UIInterfaceOrientationMask YTMACEAllowedFullscreenOrientations(id receiver, SEL selector) {
    UIInterfaceOrientationMask mask =
        ((UIInterfaceOrientationMask (*)(id, SEL))OriginalAllowedFullscreenOrientations)(receiver, selector);
    return YTMACEConstrainFullscreenLandscape(mask);
}

static BOOL YTMACEWatchIsFullscreen(id receiver) {
    SEL selector = NSSelectorFromString(@"isWatchFullScreen");
    return [receiver respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static BOOL YTMACEWatchHasLensOverlay(id receiver) {
    Ivar lens = class_getInstanceVariable(object_getClass(receiver), "_lensPostCaptureViewController");
    return lens != NULL && ivar_getTypeEncoding(lens)[0] == '@' && object_getIvar(receiver, lens) != nil;
}

static UIInterfaceOrientationMask YTMACEWatchSupportedOrientations(id receiver, SEL selector) {
    UIInterfaceOrientationMask mask =
        ((UIInterfaceOrientationMask (*)(id, SEL))OriginalWatchSupportedOrientations)(receiver, selector);
    // The watch layer also handles fullscreen without presenting a separate controller.
    if ((mask == UIInterfaceOrientationMaskLandscape || YTMACEWatchIsFullscreen(receiver)) &&
        !YTMACEWatchHasLensOverlay(receiver)) {
        return YTMACEConstrainFullscreenLandscape(mask);
    }
    return mask;
}

static void YTMACELegacyUpdateOrientations(id receiver, SEL selector, UIInterfaceOrientation orientation) {
    if (UIInterfaceOrientationIsLandscape(orientation)) {
        UIInterfaceOrientation preferred = YTMACEPreferredFullscreenOrientation();
        if (preferred != UIInterfaceOrientationUnknown) orientation = preferred;
    }
    ((void (*)(id, SEL, UIInterfaceOrientation))OriginalLegacyUpdateOrientations)(receiver, selector, orientation);
}

static void YTMACERequestFullscreenGeometry(id receiver, SEL selector, UIInterfaceOrientationMask mask,
                                           void (^errorHandler)(NSError *)) {
    ((void (*)(id, SEL, UIInterfaceOrientationMask, void (^)(NSError *)))OriginalRequestFullscreenGeometry)(
        receiver, selector, YTMACEConstrainFullscreenLandscape(mask), errorHandler);
}

static void YTMACECompleteFullscreenPresentation(UIViewController *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalCompleteFullscreenPresentation)(receiver, selector);
    UIInterfaceOrientation preferred = YTMACEPreferredFullscreenOrientation();
    if (preferred == UIInterfaceOrientationUnknown || !YTMACEWatchIsFullscreen(receiver) ||
        YTMACEWatchHasLensOverlay(receiver)) return;

    if (@available(iOS 16.0, *)) {
        // YouTube can skip its geometry request when the scene is already in landscape.
        // Only the side: a vertical video in portrait fullscreen stays portrait.
        UIWindowScene *scene = receiver.viewIfLoaded.window.windowScene;
        if (scene == nil || scene.interfaceOrientation == preferred ||
            !UIInterfaceOrientationIsLandscape(scene.interfaceOrientation)) return;
        YTMACEDebugLog(@"fullscreen", @"turning to side %ld from %ld", (long)preferred,
                       (long)scene.interfaceOrientation);

        [receiver setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowSceneGeometryPreferencesIOS *geometry = [[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:YTMACEFullscreenMask(preferred)];
        [scene requestGeometryUpdateWithPreferences:geometry errorHandler:^(NSError *error) {
            YTMACEDebugLog(@"fullscreen", @"preferred landscape request failed: %@", error.localizedDescription);
        }];
    }
}

static id YTMACEFullscreenGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static double YTMACEFullscreenDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return 0.0;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSString *YTMACEFullscreenVideoID(id player) {
    id value = YTMACEFullscreenGet(player, @"currentVideoID");
    return [value isKindOfClass:NSString.class] ? value : nil;
}

// Only the watch page player, not feed previews or Shorts.
static id YTMACEMainOverlay(id player) {
    id overlay = YTMACEFullscreenGet(player, @"activeVideoPlayerOverlay");
    Class main = NSClassFromString(@"YTMainAppVideoPlayerOverlayViewController");
    return main != Nil && [overlay isKindOfClass:main] ? overlay : nil;
}

static BOOL YTMACEPlayerIsFullscreen(id overlay) {
    SEL selector = NSSelectorFromString(@"isFullscreen");
    return [overlay respondsToSelector:selector] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(overlay, selector);
}

// The miniplayer and a backgrounded app shouldn't jump into fullscreen.
static BOOL YTMACEPlayerOnScreen(id player) {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    UIView *view = [player isKindOfClass:UIViewController.class] ? ((UIViewController *)player).view : nil;
    UIWindow *window = view.window;
    if (window == nil || view.hidden || CGRectIsEmpty(window.bounds)) return NO;
    CGRect frame = [view convertRect:view.bounds toView:window];
    return CGRectGetWidth(frame) >= CGRectGetWidth(window.bounds) * 0.5;
}

// The overlay has the toggle on new versions, the player on older ones.
static void YTMACEToggleFullscreen(id player, NSString *stage) {
    SEL toggle = NSSelectorFromString(@"didPressToggleFullscreen");
    id overlay = YTMACEMainOverlay(player);
    id target = [overlay respondsToSelector:toggle] ? overlay
        : [player respondsToSelector:toggle] ? player : nil;
    if (target == nil) {
        YTMACEDebugLog(@"fullscreen", @"%@ toggle unavailable", stage);
        return;
    }
    ((void (*)(id, SEL))objc_msgSend)(target, toggle);
    YTMACEDebugLog(@"fullscreen", @"%@ toggled on %@", stage, NSStringFromClass([target class]));
}

static BOOL YTMACEDuoWindowIsClosed(CGSize size) {
    return MAX(size.width, size.height) < YTMACEDuoClosedMaxSide;
}

// iPhone Duo closed: the app runs on the small outer screen. The option keeps
// videos upright on it.
static BOOL YTMACEDuoClosed(id player) {
    if (!DUOIsDuo() || !YTMACEFeatureEnabled(@"YTMACE.Preference.Player.AutoFullscreenDuoOpenOnly")) return NO;
    UIWindow *window = [player isKindOfClass:UIView.class] ? ((UIView *)player).window : nil;
    if (window == nil && [player respondsToSelector:@selector(view)]) window = ((UIViewController *)player).view.window;
    if (window == nil) return NO;
    const CGSize size = window.bounds.size;
    return YTMACEDuoWindowIsClosed(size);
}

void YTMACEFullscreenVideoActivated(id player) {
    if (!YTMACEFeatureEnabled(YTMACEAutoFullscreenKey) || YTMACEMainOverlay(player) == nil) return;
    NSString *videoID = YTMACEFullscreenVideoID(player);
    if (videoID.length == 0 || [videoID isEqualToString:YTMACEFullscreenEnteredVideo]) return;
    YTMACEFullscreenEnteredVideo = [videoID copy];
    __weak id weakPlayer = player;
    // wait for the watch page to finish opening
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(YTMACEFullscreenSettleDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id strong = weakPlayer;
        id overlay = YTMACEMainOverlay(strong);
        if (overlay == nil || ![YTMACEFullscreenVideoID(strong) isEqualToString:videoID]) return;
        if (YTMACEPlayerIsFullscreen(overlay)) return;
        if (!YTMACEPlayerOnScreen(strong)) {
            YTMACEDebugLog(@"fullscreen", @"auto skipped video=%@ not on screen", videoID);
            return;
        }
        if (YTMACEDuoClosed(strong)) {
            YTMACEDebugLog(@"fullscreen", @"auto skipped video=%@ Duo closed", videoID);
            return;
        }
        YTMACEToggleFullscreen(strong, @"auto");
    });
}

// Unfolding the Duo resizes the window from the outer screen to the inner one without
// starting a video, so the check at activation never runs again. The player either
// drops out of fullscreen or is left minimized; put it back into fullscreen.
static void YTMACEWatchTransitionToSize(UIViewController *receiver, SEL selector, CGSize size,
                                        id<UIViewControllerTransitionCoordinator> coordinator) {
    UIWindow *window = receiver.viewIfLoaded.window;
    const BOOL unfolding = DUOIsDuo() && YTMACEFeatureEnabled(@"YTMACE.Preference.Player.FullscreenOnUnfold") &&
        window != nil && YTMACEDuoWindowIsClosed(window.bounds.size) && !YTMACEDuoWindowIsClosed(size);
    id player = unfolding ? YTMACESponsorActiveController() : nil;
    id overlay = YTMACEMainOverlay(player);
    // Only a video the viewer was watching: fullscreen, or open on the watch page (not the miniplayer).
    const BOOL wasFullscreen = overlay != nil && YTMACEPlayerIsFullscreen(overlay);
    const BOOL wasWatching = overlay != nil && (wasFullscreen || YTMACEPlayerOnScreen(player));

    ((void (*)(id, SEL, CGSize, id))OriginalWatchTransitionToSize)(receiver, selector, size, coordinator);
    if (!wasWatching) return;

    NSString *videoID = YTMACEFullscreenVideoID(player);
    __weak id weakPlayer = player;
    // wait for the resize to settle, since YouTube rebuilds the player for the new size
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(YTMACEFullscreenSettleDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id strong = weakPlayer;
        id current = YTMACEMainOverlay(strong);
        if (current == nil || ![YTMACEFullscreenVideoID(strong) isEqualToString:videoID]) return;
        if (YTMACEPlayerIsFullscreen(current)) return;
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
        YTMACEToggleFullscreen(strong, @"unfold");
    });
}

static BOOL YTMACELoopOn(void) {
    return YTMACEFeatureEnabled(YTMACELoopKey) &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"defaultLoop_enabled"];
}

@interface YTMACEFullscreenObserver : NSObject
@end

@implementation YTMACEFullscreenObserver

- (void)timeChanged:(NSNotification *)notification {
    if (!YTMACEFeatureEnabled(YTMACEExitFullscreenKey)) return;
    id player = notification.object;
    id overlay = YTMACEMainOverlay(player);
    if (overlay == nil) return;
    const double time = [notification.userInfo[@"time"] doubleValue];
    const double total = YTMACEFullscreenDouble(player, @"currentVideoTotalMediaTime");
    if (total <= 1.0 || time < total - 0.35) return;
    NSString *videoID = YTMACEFullscreenVideoID(player);
    if (videoID.length == 0 || [videoID isEqualToString:YTMACEFullscreenExitedVideo]) return;
    YTMACEFullscreenExitedVideo = [videoID copy];
    if (!YTMACEPlayerIsFullscreen(overlay) || YTMACELoopOn() || YTMACEQueueVideoIsLive(videoID, player)) return;
    YTMACEToggleFullscreen(player, @"end");
}

@end

void YTMACEInstallFullscreenHooks(void) {
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
        NSString *watchLayer = @"YTWatchLayerViewController";
        YTMACEInstallInstanceHook(@"YTWatchViewController", @"allowedFullScreenOrientations",
                                  (IMP)YTMACEAllowedFullscreenOrientations, &OriginalAllowedFullscreenOrientations);
        YTMACEInstallInstanceHook(watchLayer, @"supportedInterfaceOrientations",
                                  (IMP)YTMACEWatchSupportedOrientations, &OriginalWatchSupportedOrientations);
        YTMACEInstallInstanceHook(watchLayer, @"updateSupportedInterfaceOrientations:",
                                  (IMP)YTMACELegacyUpdateOrientations, &OriginalLegacyUpdateOrientations);
        YTMACEInstallInstanceHook(watchLayer, @"requestGeometryUpdateWithInterfaceOrientationMask:errorHandler:",
                                  (IMP)YTMACERequestFullscreenGeometry, &OriginalRequestFullscreenGeometry);
        YTMACEInstallInstanceHook(watchLayer, @"didCompleteFullscreenPresentAnimation",
                                  (IMP)YTMACECompleteFullscreenPresentation, &OriginalCompleteFullscreenPresentation);
        if (DUOIsDuo()) {
            YTMACEInstallInstanceHook(watchLayer, @"viewWillTransitionToSize:withTransitionCoordinator:",
                                      (IMP)YTMACEWatchTransitionToSize, &OriginalWatchTransitionToSize);
        }
    }

    static YTMACEFullscreenObserver *observer;
    observer = [YTMACEFullscreenObserver new];
    [NSNotificationCenter.defaultCenter addObserver:observer
                                           selector:@selector(timeChanged:)
                                               name:@"YTMACEPlaybackTimeDidChange"
                                             object:nil];
}
