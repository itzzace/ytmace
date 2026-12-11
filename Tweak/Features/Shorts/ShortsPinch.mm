#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const YTMACEShortsPinchKey =
    @"YTMACE.Preference.Shorts.PinchFullscreen";

static IMP OriginalDidPinch;
static IMP OriginalReelWillDisappear;

static BOOL YTMACEShortsImmersive;

static id YTMACEPinchSend(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (receiver == nil || ![receiver respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static id YTMACEAppViewController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIViewController *root = window.rootViewController;
            if ([root respondsToSelector:NSSelectorFromString(@"hidePivotBar")]) {
                return root;
            }
        }
    }
    return nil;
}

static const void *YTMACEPinchAlphaKey = &YTMACEPinchAlphaKey;

static void YTMACEFadeOverlaySubviews(UIView *overlay, BOOL hidden) {
    for (UIView *subview in overlay.subviews) {
        if (hidden) {
            if (objc_getAssociatedObject(subview, YTMACEPinchAlphaKey) == nil) {
                objc_setAssociatedObject(subview, YTMACEPinchAlphaKey,
                                         @(subview.alpha),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            subview.alpha = 0.0;
        } else {
            NSNumber *saved = objc_getAssociatedObject(subview,
                                                       YTMACEPinchAlphaKey);
            if (saved != nil) {
                subview.alpha = saved.doubleValue;
                objc_setAssociatedObject(subview, YTMACEPinchAlphaKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
}

static void YTMACESettleOverlay(UIView *overlay) {
    if (overlay == nil) return;
    __weak UIView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *strong = weakOverlay;
        if (strong == nil) return;
        [strong setNeedsLayout];
        [strong layoutIfNeeded];
        for (UIView *subview in strong.subviews) {
            [subview setNeedsLayout];
            [subview layoutIfNeeded];
        }
    });
}

static UIView *YTMACEReelOverlay(UIViewController *shorts) {
    id content = YTMACEPinchSend(shorts, @"contentView") ?: shorts.view;
    id overlay = YTMACEPinchSend(content, @"playbackOverlay");
    return [overlay isKindOfClass:UIView.class] ? overlay : nil;
}

static void YTMACESetShortsImmersive(BOOL immersive, UIViewController *shorts) {
    if (immersive == YTMACEShortsImmersive) return;
    YTMACEShortsImmersive = immersive;

    id app = YTMACEAppViewController();
    SEL toggle = NSSelectorFromString(immersive ? @"hidePivotBar" : @"showPivotBar");
    if ([app respondsToSelector:toggle]) {
        ((void (*)(id, SEL))objc_msgSend)(app, toggle);
    }
    UIView *overlay = YTMACEReelOverlay(shorts);
    if (overlay == nil) return;
    [UIView animateWithDuration:0.2 animations:^{
        YTMACEFadeOverlaySubviews(overlay, immersive);
    } completion:^(BOOL finished) {
        (void)finished;
        if (!immersive) YTMACESettleOverlay(overlay);
    }];
}

static UIViewController *YTMACEShortsControllerForPlayerView(id playerView) {
    id delegate = YTMACEPinchSend(playerView, @"playerViewDelegate");
    id parent = YTMACEPinchSend(delegate, @"parentViewController");
    if (![parent isKindOfClass:UIViewController.class]) return nil;
    Class shortsClass = NSClassFromString(@"YTShortsPlayerViewController");
    Class reelClass = NSClassFromString(@"YTReelPlayerViewController");
    if ((shortsClass != Nil && [parent isKindOfClass:shortsClass]) ||
        (reelClass != Nil && [parent isKindOfClass:reelClass])) {
        return parent;
    }
    return nil;
}

static void YTMACEDidPinch(id receiver, SEL selector, id recognizer) {
    if (OriginalDidPinch != NULL) {
        ((void (*)(id, SEL, id))OriginalDidPinch)(receiver, selector, recognizer);
    }
    if (!YTMACEFeatureEnabled(YTMACEShortsPinchKey)) return;
    if (![recognizer isKindOfClass:UIPinchGestureRecognizer.class]) return;

    UIPinchGestureRecognizer *pinch = recognizer;
    if (pinch.state != UIGestureRecognizerStateChanged &&
        pinch.state != UIGestureRecognizerStateEnded) {
        return;
    }
    UIViewController *shorts = YTMACEShortsControllerForPlayerView(receiver);
    if (shorts == nil) return;

    if (pinch.scale > 1.05) {
        YTMACESetShortsImmersive(YES, shorts);
    } else if (pinch.scale < 0.95) {
        YTMACESetShortsImmersive(NO, shorts);
    }
}

static void YTMACEReelWillDisappear(id receiver, SEL selector, BOOL animated) {
    if (YTMACEShortsImmersive) {
        YTMACEShortsImmersive = NO;
        id app = YTMACEAppViewController();
        SEL show = NSSelectorFromString(@"showPivotBar");
        if ([app respondsToSelector:show]) {
            ((void (*)(id, SEL))objc_msgSend)(app, show);
        }
        UIView *overlay = YTMACEReelOverlay(receiver);
        if (overlay != nil) {
            YTMACEFadeOverlaySubviews(overlay, NO);
            YTMACESettleOverlay(overlay);
        }
    }
    if (OriginalReelWillDisappear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalReelWillDisappear)(
            receiver, selector, animated);
    }
}

static IMP OriginalShowPivotBar;

static void YTMACEShowPivotBar(id receiver, SEL selector) {
    if (YTMACEShortsPivotShowBlocked()) {
        UIWindow *window = [receiver respondsToSelector:@selector(view)] ? [(UIViewController *)receiver view].window : nil;
        if (YTMACEShortsContainerForView(window, window) != nil) {
            return;
        }
        YTMACESetShortsNewFullscreen(nil, NO);
        return;
    }
    if (OriginalShowPivotBar != NULL) ((void (*)(id, SEL))OriginalShowPivotBar)(receiver, selector);
}

static IMP OriginalReelRootWillDisappear;

static void YTMACEReelRootWillDisappear(id receiver, SEL selector, BOOL animated) {
    if (YTMACEShortsNewFullscreenActive()) {
        YTMACESetShortsNewFullscreen(nil, NO);
    }
    if (OriginalReelRootWillDisappear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalReelRootWillDisappear)(receiver, selector, animated);
    }
}

void YTMACEInstallShortsPinchHooks(void) {
    YTMACEInstallInstanceHook(@"YTAppViewController", @"showPivotBar",
                              (IMP)YTMACEShowPivotBar, &OriginalShowPivotBar);
    YTMACEInstallInstanceHook(@"YTReelWatchRootViewController", @"viewWillDisappear:",
                              (IMP)YTMACEReelRootWillDisappear, &OriginalReelRootWillDisappear);
    YTMACEInstallInstanceHook(@"YTPlayerView", @"didPinch:",
                              (IMP)YTMACEDidPinch, &OriginalDidPinch);
    YTMACEInstallInstanceHook(@"YTReelPlayerViewController",
                              @"viewWillDisappear:",
                              (IMP)YTMACEReelWillDisappear,
                              &OriginalReelWillDisappear);
}
