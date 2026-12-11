#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Previous and next skip back and forward instead of changing video.
static NSString *const YTMACEPreviousNextSeekKey = @"YTMACE.Preference.Overlay.PreviousNextSeek";
static const void *YTMACESeekOriginalImageAssociation = &YTMACESeekOriginalImageAssociation;
static const void *YTMACESeekAppliedImageAssociation = &YTMACESeekAppliedImageAssociation;
static NSMutableDictionary<NSString *, NSValue *> *YTMACESeekOriginals;

NSInteger YTMACEPreviousNextSeekSeconds(void) {
    if (!YTMACEMasterEnabled()) return 0;
    const NSInteger seconds = [YTMACEPreferenceObject(YTMACEPreviousNextSeekKey) integerValue];
    return seconds == 5 || seconds == 10 || seconds == 15 || seconds == 30 ? seconds : 0;
}

static id YTMACESeekGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static double YTMACESeekDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return 0.0;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

// The player behind an overlay view controller or overlay view.
static id YTMACESeekPlayer(id receiver) {
    for (id candidate = receiver; candidate != nil;) {
        if ([NSStringFromClass([candidate class]) isEqualToString:@"YTPlayerViewController"]) return candidate;
        id parent = YTMACESeekGet(candidate, @"parentViewController");
        if (parent == nil && [candidate isKindOfClass:UIResponder.class]) parent = [candidate nextResponder];
        candidate = parent;
    }
    return nil;
}

static void YTMACESeekBy(id receiver, NSInteger direction) {
    id player = YTMACESeekPlayer(receiver);
    SEL seek = NSSelectorFromString(@"seekToTime:");
    if (![player respondsToSelector:seek]) {
        YTMACEDebugLog(@"prevnext", @"no player for %@", NSStringFromClass([receiver class]));
        return;
    }
    const double total = YTMACESeekDouble(player, @"currentVideoTotalMediaTime");
    double time = YTMACESeekDouble(player, @"currentVideoMediaTime") +
        (double)(direction * YTMACEPreviousNextSeekSeconds());
    time = MAX(0.0, total > 1.0 ? MIN(total - 0.5, time) : time);
    ((void (*)(id, SEL, double))objc_msgSend)(player, seek, time);
    YTMACEDebugLog(@"prevnext", @"seek %+ld to %.1f", (long)(direction * YTMACEPreviousNextSeekSeconds()), time);
}

static IMP YTMACESeekOriginal(id receiver, SEL selector) {
    for (Class cls = [receiver class]; cls != Nil; cls = class_getSuperclass(cls)) {
        NSValue *value = YTMACESeekOriginals[[NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(cls), NSStringFromSelector(selector)]];
        if (value != nil) return (IMP)value.pointerValue;
    }
    return NULL;
}

static void YTMACESeekPressed(id receiver, SEL selector, NSInteger direction, id argument, BOOL takesArgument) {
    if (YTMACEPreviousNextSeekSeconds() > 0) {
        YTMACESeekBy(receiver, direction);
        return;
    }
    IMP original = YTMACESeekOriginal(receiver, selector);
    if (original == NULL) return;
    if (takesArgument) ((void (*)(id, SEL, id))original)(receiver, selector, argument);
    else ((void (*)(id, SEL))original)(receiver, selector);
}

static void YTMACESeekPreviousArg(id receiver, SEL selector, id argument) {
    YTMACESeekPressed(receiver, selector, -1, argument, YES);
}

static void YTMACESeekNextArg(id receiver, SEL selector, id argument) {
    YTMACESeekPressed(receiver, selector, 1, argument, YES);
}

static void YTMACESeekPrevious(id receiver, SEL selector) {
    YTMACESeekPressed(receiver, selector, -1, nil, NO);
}

static void YTMACESeekNext(id receiver, SEL selector) {
    YTMACESeekPressed(receiver, selector, 1, nil, NO);
}

static UIButton *YTMACESeekButtonIn(UIView *view) {
    if ([view isKindOfClass:UIButton.class]) return (UIButton *)view;
    for (UIView *subview in view.subviews) {
        UIButton *button = YTMACESeekButtonIn(subview);
        if (button != nil) return button;
    }
    return nil;
}

// gobackward.10 / goforward.10 while seeking, YouTube's own icons otherwise.
// YouTube can set its icon again at any time, so compare what is shown.
static void YTMACESeekStyleButton(UIView *container, BOOL forward) {
    UIButton *button = YTMACESeekButtonIn(container);
    if (button == nil) return;
    const NSInteger seconds = YTMACEPreviousNextSeekSeconds();
    UIImage *current = [button imageForState:UIControlStateNormal];
    UIImage *applied = objc_getAssociatedObject(button, YTMACESeekAppliedImageAssociation);
    if (seconds == 0) {
        UIImage *saved = objc_getAssociatedObject(button, YTMACESeekOriginalImageAssociation);
        if (applied != nil && current == applied && saved != nil) {
            [button setImage:saved forState:UIControlStateNormal];
        }
        objc_setAssociatedObject(button, YTMACESeekOriginalImageAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(button, YTMACESeekAppliedImageAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    NSString *symbol = [NSString stringWithFormat:@"%@.%ld", forward ? @"goforward" : @"gobackward", (long)seconds];
    if (applied != nil && current == applied && [applied.accessibilityIdentifier isEqualToString:symbol]) return;
    if (current != nil && current != applied) {
        objc_setAssociatedObject(button, YTMACESeekOriginalImageAssociation, current, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    const CGFloat size = MAX(18.0, MIN(CGRectGetWidth(button.bounds), CGRectGetHeight(button.bounds)) * 0.5);
    UIImage *image = [[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold]]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    if (image == nil) return;
    image.accessibilityIdentifier = symbol;
    [button setImage:image forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    objc_setAssociatedObject(button, YTMACESeekAppliedImageAssociation, image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIView *YTMACESeekIvar(id owner, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(owner), name);
    id value = ivar != NULL ? object_getIvar(owner, ivar) : nil;
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static void YTMACESeekHook(NSString *className, NSString *selector, IMP replacement) {
    IMP original = NULL;
    if (!YTMACEInstallInstanceHook(className, selector, replacement, &original) || original == NULL) return;
    YTMACESeekOriginals[[NSString stringWithFormat:@"%@|%@", className, selector]] =
        [NSValue valueWithPointer:(void *)original];
    YTMACEDebugLog(@"prevnext", @"hook %@ %@", className, selector);
}

void YTMACEInstallPreviousNextSeekHooks(void) {
    YTMACESeekOriginals = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"YTMainAppVideoPlayerOverlayViewController", @"YTMainAppControlsOverlayView"]) {
        YTMACESeekHook(name, @"didPressPrevious:", (IMP)YTMACESeekPreviousArg);
        YTMACESeekHook(name, @"didPressNext:", (IMP)YTMACESeekNextArg);
        YTMACESeekHook(name, @"didPressPrevious", (IMP)YTMACESeekPrevious);
        YTMACESeekHook(name, @"didPressNext", (IMP)YTMACESeekNext);
    }
    YTMACERegisterOverlayConfigurator(@"prevnextseek", ^(UIView *overlay, __unused UIStackView *stack) {
        YTMACESeekStyleButton(YTMACESeekIvar(overlay, "_previousButtonView"), NO);
        YTMACESeekStyleButton(YTMACESeekIvar(overlay, "_nextButtonView"), YES);
    });
}
