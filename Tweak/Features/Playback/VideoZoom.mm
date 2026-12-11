#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

static IMP YTMACEZoomOrigBegin;
static IMP YTMACEZoomOrigZoom;
static IMP YTMACEZoomOrigEnd;
static IMP YTMACEZoomOrigMaxState;
static IMP YTMACEZoomOrigLayout;
static BOOL YTMACEZoomReleasing;
static BOOL YTMACEZoomResyncPending;
static const double YTMACEZoomUnlimitedMax = 50.0;

static NSInteger YTMACEZoomMode(void) {
    id stored = YTMACEPreferenceObject(@"YTMACE.Preference.Playback.VideoZoom");
    return [stored respondsToSelector:@selector(integerValue)] ? [stored integerValue] : 0;
}

static double YTMACEZoomDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return NAN;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

static void YTMACEZoomSetDouble(id object, NSString *name, double value) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return;
    ((void (*)(id, SEL, double))objc_msgSend)(object, selector, value);
}

static void YTMACEZoomCall(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return;
    ((void (*)(id, SEL))objc_msgSend)(object, selector);
}

static double YTMACEZoomFillFactor(id controller) {
    static Ivar ivar;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Ivar found = class_getInstanceVariable(object_getClass(controller), "_snappedZoomFactor");
        const char *type = found != NULL ? ivar_getTypeEncoding(found) : NULL;
        if (type != NULL && strcmp(type, "d") == 0) ivar = found;
    });
    if (ivar == NULL) return NAN;
    return *(double *)((uint8_t *)(__bridge void *)controller + ivar_getOffset(ivar));
}

static void YTMACEZoomBegin(id self, SEL _cmd, CGPoint point) {
    if (YTMACEZoomMode() == 2) {
        YTMACEZoomSetDouble(self, @"setMaxFreeZoomFactor:", YTMACEZoomUnlimitedMax);
        YTMACEZoomSetDouble(self, @"setMaxFreeZoomLimit:", YTMACEZoomUnlimitedMax * 1.2);
    }
    ((void (*)(id, SEL, CGPoint))YTMACEZoomOrigBegin)(self, _cmd, point);
}

static void YTMACEZoomDidZoom(id self, SEL _cmd, double zoom, BOOL twoFinger) {
    if (zoom > 1.0 && YTMACEZoomMode() == 1) {
        const double fill = YTMACEZoomFillFactor(self);
        const double current = YTMACEZoomDouble(self, @"videoZoomFactor");
        if (fill >= 1.0 && current > 0.0) {
            if (current >= fill) {
                zoom = 1.0;
            } else if (current * zoom > fill) {
                zoom = fill / current;
            }
        }
    }
    ((void (*)(id, SEL, double, BOOL))YTMACEZoomOrigZoom)(self, _cmd, zoom, twoFinger);
}

static void YTMACEZoomEnd(id self, SEL _cmd) {
    YTMACEZoomReleasing = YES;
    ((void (*)(id, SEL))YTMACEZoomOrigEnd)(self, _cmd);
    YTMACEZoomReleasing = NO;
}

static void YTMACEZoomMaxState(id self, SEL _cmd) {
    if (YTMACEZoomMode() != 2 || !YTMACEZoomReleasing) {
        ((void (*)(id, SEL))YTMACEZoomOrigMaxState)(self, _cmd);
        return;
    }
    const double current = YTMACEZoomDouble(self, @"videoZoomFactor");
    if (current <= YTMACEZoomUnlimitedMax) return;
    YTMACEZoomSetDouble(self, @"setVideoZoomFactor:", YTMACEZoomUnlimitedMax);
    YTMACEZoomSetDouble(self, @"updateRenderingViewFrameWithAnimationDuration:", 0.25);
}

static void YTMACEZoomLayout(id self, SEL _cmd, int layout) {
    ((void (*)(id, SEL, int))YTMACEZoomOrigLayout)(self, _cmd, layout);
    if (YTMACEZoomDouble(self, @"videoZoomFactor") <= 1.001 || YTMACEZoomResyncPending) return;
    YTMACEZoomResyncPending = YES;
    __weak id weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        YTMACEZoomResyncPending = NO;
        id strongSelf = weakSelf;
        if (strongSelf == nil) return;
        YTMACEZoomCall(strongSelf, @"resetVideoFrameToOriginalState");
    });
}

void YTMACEInstallVideoZoomHooks(void) {
    NSString *zoomClass = @"YTVideoFreeZoomOverlayController";
    YTMACEInstallInstanceHook(zoomClass, @"freeZoomViewPinchDidBeginAtPoint:",
                              (IMP)YTMACEZoomBegin, &YTMACEZoomOrigBegin);
    YTMACEInstallInstanceHook(zoomClass, @"freeZoomViewDidZoom:isTwoFingerZoom:",
                              (IMP)YTMACEZoomDidZoom, &YTMACEZoomOrigZoom);
    YTMACEInstallInstanceHook(zoomClass, @"freeZoomViewPinchDidEnd",
                              (IMP)YTMACEZoomEnd, &YTMACEZoomOrigEnd);
    YTMACEInstallInstanceHook(zoomClass, @"resetVideoFrameToMaxFreeState",
                              (IMP)YTMACEZoomMaxState, &YTMACEZoomOrigMaxState);
    YTMACEInstallInstanceHook(zoomClass, @"freeZoomViewDidSetPlayerViewLayout:",
                              (IMP)YTMACEZoomLayout, &YTMACEZoomOrigLayout);
}
