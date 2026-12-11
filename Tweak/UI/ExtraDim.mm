#import "../YTMACE.h"
#import "../Runtime/Preferences.h"

#import <UIKit/UIKit.h>

static NSString *const YTMACEExtraDimKey = @"YTMACE.Preference.Appearance.ExtraDim";
static UIWindow *YTMACEDimWindow;

// The dim window sits above the app, so iOS asks it for orientation and
// status bar. Pass those through to the app's own window.
static UIViewController *YTMACEAppViewController(UIWindow *dimWindow) {
    UIWindow *appWindow = nil;
    for (UIWindow *window in dimWindow.windowScene.windows) {
        if (window == dimWindow || window.hidden || window.rootViewController == nil) continue;
        if (window.isKeyWindow) { appWindow = window; break; }
        if (appWindow == nil) appWindow = window;
    }
    UIViewController *controller = appWindow.rootViewController;
    while (controller.presentedViewController != nil &&
           !controller.presentedViewController.isBeingDismissed) {
        controller = controller.presentedViewController;
    }
    return controller;
}

@interface YTMACEDimWindowController : UIViewController
@end

@implementation YTMACEDimWindowController
- (UIViewController *)ytmace_appController {
    return YTMACEAppViewController(self.view.window);
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *app = [self ytmace_appController];
    return app != nil ? app.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}
- (BOOL)shouldAutorotate {
    UIViewController *app = [self ytmace_appController];
    return app != nil ? app.shouldAutorotate : YES;
}
- (UIViewController *)childViewControllerForStatusBarHidden {
    return [self ytmace_appController];
}
- (UIViewController *)childViewControllerForStatusBarStyle {
    return [self ytmace_appController];
}
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden {
    return [self ytmace_appController];
}
@end

@interface YTMACEDimOverlayWindow : UIWindow
@end

@implementation YTMACEDimOverlayWindow
- (BOOL)_canAffectStatusBarAppearance {
    return NO;
}
- (BOOL)_canBecomeKeyWindow {
    return NO;
}
@end

static UIWindowScene *YTMACEActiveScene(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)scene;
    }
    return nil;
}

static void YTMACEUpdateExtraDim(void) {
    double percent = YTMACEMasterEnabled() ? [YTMACEPreferenceObject(YTMACEExtraDimKey) doubleValue] : 0.0;
    CGFloat alpha = (CGFloat)MAX(0.0, MIN(85.0, percent)) / 100.0;
    if (alpha <= 0.001) {
        YTMACEDimWindow.hidden = YES;
        return;
    }
    UIWindowScene *scene = YTMACEActiveScene();
    if (scene == nil) return;
    if (YTMACEDimWindow == nil || YTMACEDimWindow.windowScene != scene) {
        YTMACEDimWindow = [[YTMACEDimOverlayWindow alloc] initWithWindowScene:scene];
        YTMACEDimWindow.rootViewController = [YTMACEDimWindowController new];
        YTMACEDimWindow.rootViewController.view.backgroundColor = UIColor.clearColor;
        YTMACEDimWindow.windowLevel = UIWindowLevelStatusBar + 100.0;
        YTMACEDimWindow.userInteractionEnabled = NO;
    }
    YTMACEDimWindow.backgroundColor = [UIColor colorWithWhite:0.0 alpha:alpha];
    YTMACEDimWindow.hidden = NO;
}

__attribute__((constructor)) static void YTMACEInstallExtraDim(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification,
                                       YTMACEPreferencesDidChangeNotification]) {
        [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *note) {
            YTMACEUpdateExtraDim();
        }];
    }
}
