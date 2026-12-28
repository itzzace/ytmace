#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalTopMoveToWindow;
static IMP OriginalTopMoveToSuperview;
static IMP OriginalTopLayout;
static IMP OriginalTopPointInside;
static IMP OriginalTopDidAddSubview;
static IMP OriginalTopSetFrame;
static IMP OriginalHeaderLayout;
static IMP OriginalMultiSearchLayout;
static IMP OriginalSettingsLayout;
static IMP OriginalSetHidesShared;
static IMP OriginalSetLeftItems;
static IMP OriginalSetRightItems;
static IMP OriginalSetLeftItem;
static IMP OriginalSetRightItem;
static IMP OriginalMultiSearchMoveToWindow;
static IMP OriginalHeaderMoveToWindow;

static const void *YTMACETopGlassAssociation = &YTMACETopGlassAssociation;
static const void *YTMACESearchBoxGlassAssociation = &YTMACESearchBoxGlassAssociation;
static const void *YTMACESearchBarGlassAssociation = &YTMACESearchBarGlassAssociation;
static const void *YTMACESearchBackGlassAssociation = &YTMACESearchBackGlassAssociation;
static const void *YTMACEHeaderGlassAssociation = &YTMACEHeaderGlassAssociation;
static const void *YTMACEHeaderTouchedAssociation = &YTMACEHeaderTouchedAssociation;
static const void *YTMACESettingsTouchedAssociation = &YTMACESettingsTouchedAssociation;
static const void *YTMACEPillGlassAssociation = &YTMACEPillGlassAssociation;
static const void *YTMACELeftGlassAssociation = &YTMACELeftGlassAssociation;
static const void *YTMACEWrapGlassAssociation = &YTMACEWrapGlassAssociation;
static const void *YTMACESideGlassAssociation = &YTMACESideGlassAssociation;
static const void *YTMACESideButtonsAssociation = &YTMACESideButtonsAssociation;




static BOOL YTMACEGlassChromeEnabled(void) {
    return YTMACELiquidGlassAvailable() && YTMACEFeatureEnabled(@"YTMACE.Preference.Glass.TopBar");
}

static UIVisualEffectView *YTMACEChromeGlass(UIView *owner, const void *key) {
    UIVisualEffectView *glass = objc_getAssociatedObject(owner, key);
    if (glass != nil) return glass;
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
        : [effectClass new];
    glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    glass.backgroundColor = UIColor.clearColor;
    glass.clipsToBounds = YES;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    objc_setAssociatedObject(owner, key, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return glass;
}

static const void *YTMACETouchesMovedAssociation = &YTMACETouchesMovedAssociation;


static void YTMACERemoveChromeGlass(UIView *owner, const void *key) {
    UIVisualEffectView *glass = objc_getAssociatedObject(owner, key);
    [glass removeFromSuperview];
}

static void YTMACEPlaceBehind(UIVisualEffectView *glass, UIView *view, CGRect frame) {
    UIView *host = view.superview;
    if (host == nil) return;
    if (glass.superview != host) {
        [glass removeFromSuperview];
        [host insertSubview:glass belowSubview:view];
    } else {
        NSUInteger glassIndex = [host.subviews indexOfObjectIdenticalTo:glass];
        NSUInteger viewIndex = [host.subviews indexOfObjectIdenticalTo:view];
        if (glassIndex == NSNotFound || viewIndex == NSNotFound || glassIndex + 1 != viewIndex) {
            [host insertSubview:glass belowSubview:view];
        }
    }
    glass.frame = frame;
    glass.layer.cornerRadius = MIN(CGRectGetHeight(frame) * 0.5, 24.0);
}

static void YTMACECollectControls(UIView *view, NSMutableArray<UIView *> *controls) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIControl.class]) {
            [controls addObject:subview];
            continue;
        }
        YTMACECollectControls(subview, controls);
    }
}

@interface YTMACETapProbe : NSObject
+ (instancetype)shared;
@end

@implementation YTMACETapProbe
+ (instancetype)shared {
    static YTMACETapProbe *probe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ probe = [YTMACETapProbe new]; });
    return probe;
}
- (void)forward:(UITapGestureRecognizer *)recognizer {
    UIView *glass = recognizer.view;
    UIControl *control = (UIControl *)glass.superview;
    if (![control isKindOfClass:UIControl.class] || !control.enabled) {
        return;
    }
    [control sendActionsForControlEvents:UIControlEventTouchUpInside];
}

@end

static BOOL YTMACENativeButtons(void) {
    id value = YTMACEPreferenceObject(@"YTMACE.Preference.Glass.NativeButtons");
    return value == nil || [value boolValue];
}

static void YTMACERestoreButtonsForKey(UIView *container, const void *key) {
    UIVisualEffectView *glass = objc_getAssociatedObject(container, key);
    if (glass.superview != container) return;
    for (UIView *subview in glass.contentView.subviews.copy) {
        // YTMACE's copy only lives in the glass; the original shows again.
        if (subview.tag == 0x59544B51) {
            [subview removeFromSuperview];
            continue;
        }
        [container addSubview:subview];
    }
}

static void YTMACERestoreButtons(UIView *container) {
    YTMACERestoreButtonsForKey(container, YTMACETopGlassAssociation);
}

static void YTMACEQuietButtonsIn(UIView *view);

static CGFloat YTMACEResultsSearchHeight(UIView *container) {
    UIView *header = container.superview;
    while (header != nil && ![NSStringFromClass(header.class) isEqualToString:@"YTHeaderView"]) header = header.superview;
    if (header == nil) return 0.0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:header];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 200) {
        UIView *node = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([NSStringFromClass(node.class) isEqualToString:@"YTSearchBarView"]) {
            return node.hidden || node.window == nil ? 0.0 : CGRectGetHeight(node.bounds);
        }
        [queue addObjectsFromArray:node.subviews];
    }
    return 0.0;
}

// YTMACE's own top bar button (the playlist download) lives next to
// YouTube's row; the row's glass pill stretches over it so they share one pill.
static UIView *YTMACETopGlassCompanion(UIView *container) {
    for (UIView *sibling in container.superview.subviews) {
        if (sibling == container || sibling.hidden || sibling.alpha <= 0.01) continue;
        if (sibling.tag == 0x59544B50 || [sibling viewWithTag:0x59544B50] != nil) return sibling;
    }
    return nil;
}

// YouTube's buttons sit inside the glass, so they stretch and move with it.
// YTMACE's button belongs to another bar, so a copy of it goes inside the
// glass and the original stays as an invisible placeholder for the layout.
static const void *YTMACECompanionMirrorAssociation = &YTMACECompanionMirrorAssociation;

static void YTMACEMirrorCompanion(UIView *companion, UIVisualEffectView *glass) {
    UIButton *source = companion.tag == 0x59544B50 && [companion isKindOfClass:UIButton.class]
        ? (UIButton *)companion : (UIButton *)[companion viewWithTag:0x59544B50];
    if (![source isKindOfClass:UIButton.class]) return;
    UIButton *mirror = objc_getAssociatedObject(companion, YTMACECompanionMirrorAssociation);
    if (mirror == nil) {
        mirror = [UIButton buttonWithType:UIButtonTypeSystem];
        mirror.tag = 0x59544B51;
        for (id target in source.allTargets) {
            for (NSString *action in [source actionsForTarget:target
                                              forControlEvent:UIControlEventTouchUpInside]) {
                [mirror addTarget:target action:NSSelectorFromString(action)
                 forControlEvents:UIControlEventTouchUpInside];
            }
        }
        objc_setAssociatedObject(companion, YTMACECompanionMirrorAssociation, mirror,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    mirror.accessibilityLabel = source.accessibilityLabel;
    mirror.tintColor = source.tintColor;
    [mirror setImage:[source imageForState:UIControlStateNormal] forState:UIControlStateNormal];
    if (mirror.superview != glass.contentView) [glass.contentView addSubview:mirror];
    mirror.frame = [companion convertRect:companion.bounds toView:glass.contentView];
    source.alpha = 0.0;
    companion.userInteractionEnabled = NO;
    source.userInteractionEnabled = NO;
}

static void YTMACEApplyNativeGlass(UIView *container, const void *key) {
    UIVisualEffectView *glass = YTMACEChromeGlass(container, key);
    if (glass.superview != container) {
        [glass removeFromSuperview];
        UIVisualEffect *effect = glass.effect;
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            UIVisualEffect *copy = [effect copy];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(copy, interactive, YES);
            glass.effect = copy;
        }
        [container insertSubview:glass atIndex:0];
    }
    glass.userInteractionEnabled = YES;
    glass.clipsToBounds = NO;
    CGRect target = container.bounds;
    CGFloat compact = YTMACEResultsSearchHeight(container);
    if (compact > 20.0 && compact < CGRectGetHeight(target) - 1.0) {
        CGFloat inset = (CGRectGetHeight(target) - compact) * 0.5;
        target = CGRectInset(target, inset, inset);
    }
    UIView *companion = key == YTMACETopGlassAssociation ? YTMACETopGlassCompanion(container) : nil;
    if (companion != nil) {
        CGRect extra = [companion convertRect:companion.bounds toView:container];
        CGFloat minX = MIN(CGRectGetMinX(target), CGRectGetMinX(extra));
        CGFloat maxX = MAX(CGRectGetMaxX(target), CGRectGetMaxX(extra));
        target = CGRectMake(minX, CGRectGetMinY(target), maxX - minX, CGRectGetHeight(target));
    }
    for (UIView *subview in container.subviews.copy) {
        if (subview == glass) continue;
        CGRect frame = subview.frame;
        [glass.contentView addSubview:subview];
        subview.frame = frame;
    }
    glass.frame = target;
    glass.layer.cornerRadius = CGRectGetHeight(target) * 0.5;
    CGRect content = glass.contentView.bounds;
    if (!CGPointEqualToPoint(content.origin, target.origin)) {
        content.origin = target.origin;
        glass.contentView.bounds = content;
    }
    CGFloat rowHeight = CGRectGetHeight(container.bounds);
    for (UIView *subview in glass.contentView.subviews) {
        CGRect frame = subview.frame;
        CGFloat centeredY = (rowHeight - CGRectGetHeight(frame)) * 0.5;
        if (CGRectGetHeight(frame) < rowHeight && fabs(CGRectGetMinY(frame) - centeredY) > 0.5) {
            frame.origin.y = centeredY;
            subview.frame = frame;
        }
    }
    container.backgroundColor = UIColor.clearColor;
    if (companion != nil) YTMACEMirrorCompanion(companion, glass);
    YTMACEQuietButtonsIn(glass.contentView);
}

static void YTMACEApplyNativeTopGlass(UIView *container) {
    YTMACEApplyNativeGlass(container, YTMACETopGlassAssociation);
}

UIView *YTMACEMakeSettingsGlass(void) {
    if (!YTMACELiquidGlassAvailable() || !YTMACETabBarOwnGlass()) return nil;
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
        : [effectClass new];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    glass.clipsToBounds = YES;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return glass;
}

void YTMACEApplyTopNavigationGlass(UIView *container) {
    if (!YTMACEGlassChromeEnabled() || container.window == nil || container.superview == nil ||
        CGRectIsEmpty(container.bounds)) {
        YTMACERestoreButtons(container);
        YTMACERemoveChromeGlass(container, YTMACETopGlassAssociation);
        return;
    }
    NSMutableArray<UIView *> *controls = [NSMutableArray array];
    YTMACECollectControls(container, controls);
    CGRect area = controls.count != 0 ? container.bounds : CGRectNull;
    if (CGRectIsNull(area)) {
        YTMACERemoveChromeGlass(container, YTMACETopGlassAssociation);
        return;
    }
    if (YTMACENativeButtons()) {
        YTMACEApplyNativeTopGlass(container);
        return;
    }
    area = CGRectInset(area, -6.0, -4.0);
    area = CGRectIntersection(area, container.bounds);
    CGFloat height = MAX(44.0, CGRectGetHeight(area));
    CGFloat width = MAX(height, CGRectGetWidth(area));
    CGRect local = CGRectMake(CGRectGetMidX(area) - width * 0.5, CGRectGetMidY(area) - height * 0.5,
                              width, height);
    UIVisualEffectView *glass = YTMACEChromeGlass(container, YTMACETopGlassAssociation);
    if (CGAffineTransformIsIdentity(glass.transform)) {
        YTMACEPlaceBehind(glass, container, [container convertRect:local toView:container.superview]);
    }
    UIView *screen = container.superview;
    while (screen != nil && ![screen.nextResponder isKindOfClass:UIViewController.class]) screen = screen.superview;
    container.backgroundColor = UIColor.clearColor;
}












static void YTMACEPlaceCircle(UIView *owner, const void *key, UIView *button, UIView *host) {
    UIVisualEffectView *glass = YTMACEChromeGlass(owner, key);
    if (glass.superview != host) {
        [glass removeFromSuperview];
        UIView *branch = button;
        while (branch.superview != nil && branch.superview != host) branch = branch.superview;
        if (branch.superview == host) [host insertSubview:glass belowSubview:branch];
        else [host insertSubview:glass atIndex:0];
    }
    CGRect buttonFrame = [button convertRect:button.bounds toView:host];
    CGFloat side = 36.0;
    CGRect frame = CGRectMake(CGRectGetMidX(buttonFrame) - side * 0.5,
                              CGRectGetMidY(buttonFrame) - side * 0.5, side, side);
    if (host == owner) {
        CGRect safe = UIEdgeInsetsInsetRect(host.bounds, host.safeAreaInsets);
        if (!CGRectIsEmpty(safe) && CGRectGetMinY(frame) < CGRectGetMinY(safe)) {
            frame.origin.y = CGRectGetMinY(safe);
        }
    }
    glass.hidden = NO;
    if (CGAffineTransformIsIdentity(glass.transform)) {
        glass.frame = frame;
        glass.layer.cornerRadius = side * 0.5;
    }
    if (button.superview == host) [host insertSubview:glass belowSubview:button];
}




static BOOL YTMACEButtonHasContent(UIButton *button) {
    if (button.hidden || button.alpha <= 0.01) return NO;
    if (button.currentImage != nil || button.currentTitle.length != 0 || button.currentBackgroundImage != nil) {
        return YES;
    }
    for (UIView *subview in button.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIImageView.class]) {
            if (((UIImageView *)subview).image != nil) return YES;
            continue;
        }
        if ([subview isKindOfClass:UILabel.class]) {
            if (((UILabel *)subview).text.length != 0) return YES;
            continue;
        }
        return YES;
    }
    return NO;
}

static void YTMACECollectHeaderButtons(UIView *view, NSMutableArray<UIButton *> *buttons) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        CGSize size = subview.bounds.size;
        if ([subview isKindOfClass:UIButton.class] && size.width <= 64.0 && size.height <= 64.0 &&
            YTMACEButtonHasContent((UIButton *)subview)) {
            [buttons addObject:(UIButton *)subview];
            continue;
        }
        YTMACECollectHeaderButtons(subview, buttons);
    }
}

static void YTMACEUpdateHeader(UIView *header) {
    UIVisualEffectView *existing = objc_getAssociatedObject(header, YTMACEHeaderGlassAssociation);
    if (!YTMACEGlassChromeEnabled() || header.window == nil || CGRectIsEmpty(header.bounds)) {
        if (objc_getAssociatedObject(header, YTMACEHeaderTouchedAssociation) == nil) return;
        objc_setAssociatedObject(header, YTMACEHeaderTouchedAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [existing removeFromSuperview];
        NSMutableArray<UIView *> *rows = [NSMutableArray array];
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:header];
        while (queue.count != 0) {
            UIView *node = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([NSStringFromClass(node.class) isEqualToString:@"YTLeftNavigationButtons"]) [rows addObject:node];
            else [queue addObjectsFromArray:node.subviews];
        }
        for (UIView *row in rows) {
            YTMACERestoreButtonsForKey(row, YTMACELeftGlassAssociation);
            YTMACERemoveChromeGlass(row, YTMACELeftGlassAssociation);
        }
        return;
    }
    objc_setAssociatedObject(header, YTMACEHeaderTouchedAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    YTMACECollectHeaderButtons(header, buttons);
    CGFloat width = CGRectGetWidth(header.bounds);
    UIButton *best = nil;
    CGFloat bestMinX = CGFLOAT_MAX;
    for (UIButton *button in buttons) {
        CGRect frame = [header convertRect:button.bounds fromView:button];
        if (CGRectGetMidX(frame) >= width * 0.5 || CGRectGetMinX(frame) > width * 0.28) continue;
        if (CGRectGetMinX(frame) < bestMinX) {
            bestMinX = CGRectGetMinX(frame);
            best = button;
        }
    }
    if (best == nil) {
        existing.hidden = YES;
        return;
    }
    UIView *row = best.superview;
    while (row != nil && row != header && ![NSStringFromClass(row.class) isEqualToString:@"YTLeftNavigationButtons"]) {
        row = row.superview;
    }
    if (YTMACENativeButtons() && row != nil && row != header) {
        [existing removeFromSuperview];
        YTMACEApplyNativeGlass(row, YTMACELeftGlassAssociation);
        return;
    }
    YTMACEPlaceCircle(header, YTMACEHeaderGlassAssociation, best, header);
}

static void YTMACEHeaderLayout(UIView *receiver, SEL selector) {
    if (OriginalHeaderLayout != NULL) ((void (*)(id, SEL))OriginalHeaderLayout)(receiver, selector);
    YTMACEUpdateHeader(receiver);
}

static void YTMACEHeaderMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalHeaderMoveToWindow != NULL) ((void (*)(id, SEL))OriginalHeaderMoveToWindow)(receiver, selector);
    if (receiver.window != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{ YTMACEUpdateHeader(receiver); });
    }
}

static const void *YTMACEInsideGlassAssociation = &YTMACEInsideGlassAssociation;
static const void *YTMACEMirrorAssociation = &YTMACEMirrorAssociation;
static const void *YTMACEMirroredIconAssociation = &YTMACEMirroredIconAssociation;

static UIImageView *YTMACEFindIcon(UIView *view, UIView *skip) {
    for (UIView *subview in view.subviews) {
        if (subview == skip || subview.hidden) continue;
        if ([subview isKindOfClass:UIImageView.class] && ((UIImageView *)subview).image != nil &&
            !CGRectIsEmpty(subview.bounds)) {
            return (UIImageView *)subview;
        }
        UIImageView *found = YTMACEFindIcon(subview, skip);
        if (found != nil) return found;
    }
    return nil;
}

static BOOL YTMACEMirrorIcon(UIView *button, UIVisualEffectView *glass) {
    UIImageView *icon = objc_getAssociatedObject(button, YTMACEMirroredIconAssociation);
    if (icon == nil || icon.superview == nil || ![icon isDescendantOfView:button]) {
        icon = YTMACEFindIcon(button, glass);
        objc_setAssociatedObject(button, YTMACEMirroredIconAssociation, icon, OBJC_ASSOCIATION_ASSIGN);
    }
    UIImageView *mirror = objc_getAssociatedObject(button, YTMACEMirrorAssociation);
    if (icon == nil) {
        [mirror removeFromSuperview];
        return NO;
    }
    if (mirror == nil) {
        mirror = [UIImageView new];
        mirror.userInteractionEnabled = NO;
        objc_setAssociatedObject(button, YTMACEMirrorAssociation, mirror, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (mirror.superview != glass.contentView) [glass.contentView addSubview:mirror];
    mirror.image = icon.image;
    mirror.tintColor = icon.tintColor;
    mirror.contentMode = icon.contentMode;
    mirror.frame = [icon convertRect:icon.bounds toView:glass.contentView];
    icon.alpha = 0.0;
    return YES;
}

static const void *YTMACEQuietButtonAssociation = &YTMACEQuietButtonAssociation;
static IMP OriginalQTMSetBackground;
static IMP OriginalQTMTouchesBegan;

static BOOL YTMACEButtonIsQuiet(UIView *button) {
    return YTMACEGlassChromeEnabled() && objc_getAssociatedObject(button, YTMACEQuietButtonAssociation) != nil;
}

static void YTMACEHideButtonFeedback(UIView *button) {
    for (NSString *key in @[@"_touchFeedbackView", @"_inkView", @"_hitTargetBorderView"]) {
        id view = nil;
        @try { view = [button valueForKey:key]; } @catch (__unused NSException *exception) {}
        if ([view isKindOfClass:UIView.class]) {
            ((UIView *)view).hidden = YES;
            ((UIView *)view).alpha = 0.0;
        }
    }
}

static void YTMACEQuietSystemButton(UIView *button) {
    if (![button isKindOfClass:UIButton.class]) return;
    for (UIView *subview in button.subviews) {
        if (![NSStringFromClass(subview.class) isEqualToString:@"_UISystemBackgroundView"]) continue;
        subview.hidden = NO;
        subview.alpha = 1.0;
        for (UIView *fill in subview.subviews) {
            CGFloat alpha = fill.backgroundColor != nil ? CGColorGetAlpha(fill.backgroundColor.CGColor) : 0.0;
            if (alpha > 0.0 || fill.layer.borderWidth > 0.0) fill.alpha = 0.0;
        }
    }
}

static void YTMACEQuietButton(UIView *button) {
    static Class qtmClass;
    if (qtmClass == Nil) qtmClass = NSClassFromString(@"YTLightweightQTMButton");
    YTMACEQuietSystemButton(button);
    if (qtmClass == Nil || ![button isKindOfClass:qtmClass]) return;
    objc_setAssociatedObject(button, YTMACEQuietButtonAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEHideButtonFeedback(button);
    SEL enabled = NSSelectorFromString(@"setEnabledBackgroundColor:");
    if ([button respondsToSelector:enabled]) {
        ((void (*)(id, SEL, id))objc_msgSend)(button, enabled, UIColor.clearColor);
    }
    button.backgroundColor = UIColor.clearColor;
    button.layer.backgroundColor = UIColor.clearColor.CGColor;
}

static void YTMACEQuietButtonsIn(UIView *view) {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UIButton.class]) YTMACEQuietButton(subview);
        YTMACEQuietButtonsIn(subview);
    }
}

static void YTMACEQTMSetBackground(UIView *receiver, SEL selector, UIColor *color) {
    if (YTMACEButtonIsQuiet(receiver)) color = UIColor.clearColor;
    if (OriginalQTMSetBackground != NULL) ((void (*)(id, SEL, id))OriginalQTMSetBackground)(receiver, selector, color);
}

static void YTMACEQTMTouchesBegan(UIView *receiver, SEL selector, NSSet *touches, UIEvent *event) {
    if (OriginalQTMTouchesBegan != NULL) {
        ((void (*)(id, SEL, id, id))OriginalQTMTouchesBegan)(receiver, selector, touches, event);
    }
    if (YTMACEButtonIsQuiet(receiver)) YTMACEHideButtonFeedback(receiver);
}

static BOOL YTMACEInsideGlassView(UIView *view, UIView *stop) {
    for (UIView *current = view.superview; current != nil && current != stop; current = current.superview) {
        if ([current isKindOfClass:UIVisualEffectView.class]) return YES;
    }
    return NO;
}

static void YTMACEGlassInsideButton(UIView *button, CGFloat side) {
    YTMACEQuietButton(button);
    if ([button.superview isKindOfClass:NSClassFromString(@"_UIVisualEffectContentView")]) {
        return;
    }
    UIVisualEffectView *glass = objc_getAssociatedObject(button, YTMACEInsideGlassAssociation);
    if (glass == nil) {
        glass = YTMACEChromeGlass(button, YTMACEInsideGlassAssociation);
        UIVisualEffect *effect = glass.effect;
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            UIVisualEffect *copy = [effect copy];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(copy, interactive, YES);
            glass.effect = copy;
        }
        glass.userInteractionEnabled = YES;
        glass.clipsToBounds = YES;
        if ([button isKindOfClass:UIControl.class]) {
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:YTMACETapProbe.shared
                                                                                  action:@selector(forward:)];
            tap.cancelsTouchesInView = NO;
            [glass addGestureRecognizer:tap];
        }
    }
    if (glass.superview != button) [button insertSubview:glass atIndex:0];
    else [button sendSubviewToBack:glass];
    CGRect bounds = button.bounds;
    glass.frame = CGRectMake(CGRectGetMidX(bounds) - side * 0.5, CGRectGetMidY(bounds) - side * 0.5, side, side);
    glass.layer.cornerRadius = side * 0.5;
    glass.hidden = NO;
    button.clipsToBounds = NO;
    YTMACEMirrorIcon(button, glass);
}

static void YTMACEClearInsideGlass(UIView *button) {
    UIView *glass = objc_getAssociatedObject(button, YTMACEInsideGlassAssociation);
    [glass removeFromSuperview];
    UIImageView *icon = objc_getAssociatedObject(button, YTMACEMirroredIconAssociation);
    icon.alpha = 1.0;
}

static void YTMACECollectButtons(UIView *view, NSMutableArray<UIView *> *buttons) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIButton.class]) {
            [buttons addObject:subview];
            continue;
        }
        YTMACECollectButtons(subview, buttons);
    }
}

static void YTMACEUpdateMultiSearch(UIView *field) {
    UIView *pill = field.superview;
    UIView *strip = pill.superview;
    if (pill == nil || strip == nil) return;
    if (!YTMACEGlassChromeEnabled() || field.window == nil || CGRectIsEmpty(pill.bounds)) {
        YTMACERemoveChromeGlass(pill, YTMACEPillGlassAssociation);
        return;
    }
    UIVisualEffectView *glass = YTMACEChromeGlass(pill, YTMACEPillGlassAssociation);
    if (glass.superview != pill) [pill insertSubview:glass atIndex:0];
    else [pill sendSubviewToBack:glass];
    glass.frame = pill.bounds;
    glass.layer.cornerRadius = pill.layer.cornerRadius > 0.0 ? pill.layer.cornerRadius : CGRectGetHeight(pill.bounds) * 0.5;
    pill.backgroundColor = UIColor.clearColor;
    pill.layer.backgroundColor = UIColor.clearColor.CGColor;
    CGRect pillFrame = [pill convertRect:pill.bounds toView:strip];
    NSHashTable<UIView *> *known = objc_getAssociatedObject(strip, YTMACESideButtonsAssociation);
    for (UIView *button in known) {
        UIView *wrap = objc_getAssociatedObject(button, YTMACEWrapGlassAssociation);
        if (wrap != nil && !button.hidden && button.alpha > 0.01) wrap.hidden = NO;
    }
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    for (UIView *subview in strip.subviews) {
        if (subview == pill || subview.hidden || subview.alpha <= 0.01) continue;
        if ([subview isKindOfClass:UIButton.class]) [buttons addObject:subview];
        else YTMACECollectButtons(subview, buttons);
    }
    NSUInteger rightSide = 0;
    for (UIView *button in buttons) {
        CGRect frame = [button convertRect:button.bounds toView:strip];
        if (CGRectGetMinX(frame) >= CGRectGetMaxX(pillFrame) - 2.0 && CGRectGetWidth(frame) <= 64.0) rightSide++;
    }
    NSHashTable<UIView *> *previous = objc_getAssociatedObject(strip, YTMACESideButtonsAssociation);
    NSHashTable<UIView *> *current = [NSHashTable weakObjectsHashTable];
    for (UIView *button in buttons) {
        CGRect frame = [button convertRect:button.bounds toView:strip];
        BOOL beside = CGRectGetMaxX(frame) <= CGRectGetMinX(pillFrame) + 2.0 ||
            CGRectGetMinX(frame) >= CGRectGetMaxX(pillFrame) - 2.0;
        BOOL small = CGRectGetWidth(frame) <= 64.0 && CGRectGetHeight(frame) <= 64.0;
        if (!beside || !small) continue;
        BOOL grouped = CGRectGetMinX(frame) >= CGRectGetMaxX(pillFrame) - 2.0 && rightSide > 1;
        if (grouped || YTMACEInsideGlassView(button, strip)) {
            YTMACEClearInsideGlass(button);
            YTMACEQuietButton(button);
            continue;
        }
        YTMACEGlassInsideButton(button, CGRectGetHeight(pillFrame));
        YTMACERemoveChromeGlass(button, YTMACESideGlassAssociation);
        [current addObject:button];
    }
    for (UIView *button in previous) {
        if ([current containsObject:button]) continue;
        YTMACERemoveChromeGlass(button, YTMACESideGlassAssociation);
        UIView *wrap = objc_getAssociatedObject(button, YTMACEWrapGlassAssociation);
        wrap.hidden = YES;
    }
    objc_setAssociatedObject(strip, YTMACESideButtonsAssociation, current, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static IMP OriginalSearchBarLayout;

static void YTMACESearchBarLayout(UIView *receiver, SEL selector) {
    if (OriginalSearchBarLayout != NULL) ((void (*)(id, SEL))OriginalSearchBarLayout)(receiver, selector);
    if (!YTMACEGlassChromeEnabled() || CGRectIsEmpty(receiver.bounds)) {
        YTMACERemoveChromeGlass(receiver, YTMACESearchBarGlassAssociation);
        return;
    }
    UIVisualEffectView *glass = YTMACEChromeGlass(receiver, YTMACESearchBarGlassAssociation);
    if (glass.superview != receiver) [receiver insertSubview:glass atIndex:0];
    else if (receiver.subviews.firstObject != glass) [receiver sendSubviewToBack:glass];
    glass.frame = receiver.bounds;
    glass.layer.cornerRadius = CGRectGetHeight(receiver.bounds) * 0.5;
    receiver.backgroundColor = UIColor.clearColor;
}

static void YTMACEMultiSearchLayout(UIView *receiver, SEL selector) {
    if (OriginalMultiSearchLayout != NULL) ((void (*)(id, SEL))OriginalMultiSearchLayout)(receiver, selector);
    YTMACEUpdateMultiSearch(receiver);
}

static void YTMACEMultiSearchMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalMultiSearchMoveToWindow != NULL) {
        ((void (*)(id, SEL))OriginalMultiSearchMoveToWindow)(receiver, selector);
    }
    dispatch_async(dispatch_get_main_queue(), ^{ YTMACEUpdateMultiSearch(receiver); });
}

static void YTMACECollectTopButtons(UIView *view, UIView *window, NSMutableArray<UIView *> *buttons) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        CGRect frame = [subview convertRect:subview.bounds toView:window];
        if (CGRectGetMinY(frame) > 140.0) continue;
        BOOL isButton = [subview isKindOfClass:UIButton.class]
            ? YTMACEButtonHasContent((UIButton *)subview)
            : ([subview isKindOfClass:UIControl.class] && ![subview isKindOfClass:UITextField.class] &&
               ![subview isKindOfClass:UISearchBar.class] && subview.subviews.count != 0);
        if (isButton && CGRectGetWidth(frame) <= 64.0 && CGRectGetHeight(frame) <= 64.0 &&
            CGRectGetWidth(frame) >= 20.0) {
            [buttons addObject:subview];
            continue;
        }
        YTMACECollectTopButtons(subview, window, buttons);
    }
}

static void YTMACEShareBarItems(UINavigationItem *item) {
    if (item == nil) return;
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
    [items addObjectsFromArray:item.leftBarButtonItems ?: @[]];
    [items addObjectsFromArray:item.rightBarButtonItems ?: @[]];
    if (item.backBarButtonItem != nil) [items addObject:item.backBarButtonItem];
    SEL getter = NSSelectorFromString(@"hidesSharedBackground");
    SEL setter = NSSelectorFromString(@"setHidesSharedBackground:");
    BOOL wanted = !YTMACEGlassChromeEnabled();
    for (UIBarButtonItem *barItem in items) {
        if (![barItem respondsToSelector:getter] || ![barItem respondsToSelector:setter]) continue;
        BOOL before = ((BOOL (*)(id, SEL))objc_msgSend)(barItem, getter);
        if (before != wanted) ((void (*)(id, SEL, BOOL))objc_msgSend)(barItem, setter, wanted);
    }
}

static void YTMACEUpdateSettingsButtons(UIViewController *controller) {
    UIView *window = controller.view.window;
    if (window == nil) return;
    BOOL enabled = YTMACEGlassChromeEnabled();
    if (!enabled && objc_getAssociatedObject(controller, YTMACESettingsTouchedAssociation) == nil) return;
    objc_setAssociatedObject(controller, YTMACESettingsTouchedAssociation, enabled ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEShareBarItems(controller.navigationItem);
    UIViewController *top = controller.navigationController.topViewController;
    if (top != nil && top != controller) YTMACEShareBarItems(top.navigationItem);
    NSMutableArray<UIView *> *roots = [NSMutableArray arrayWithObject:controller.view];
    UINavigationBar *bar = controller.navigationController.navigationBar;
    if (bar != nil && !bar.hidden) [roots addObject:bar];
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    for (UIView *root in roots) YTMACECollectTopButtons(root, window, buttons);
    for (UIView *button in buttons) {
        BOOL inBar = bar != nil && [button isDescendantOfView:bar];
        if (enabled && inBar) {
            YTMACEClearInsideGlass(button);
            YTMACEQuietButton(button);
        } else if (enabled) {
            YTMACEGlassInsideButton(button, 36.0);
        } else {
            YTMACEClearInsideGlass(button);
        }
    }
}

static void YTMACESettingsLayout(UIViewController *receiver, SEL selector) {
    if (OriginalSettingsLayout != NULL) ((void (*)(id, SEL))OriginalSettingsLayout)(receiver, selector);
    YTMACEUpdateSettingsButtons(receiver);
}

static void YTMACEBarItemSetHidesShared(UIBarButtonItem *receiver, SEL selector, BOOL hides) {
    BOOL applied = YTMACEGlassChromeEnabled() ? NO : hides;
    if (hides && !applied) {
    }
    if (OriginalSetHidesShared != NULL) ((void (*)(id, SEL, BOOL))OriginalSetHidesShared)(receiver, selector, applied);
}

static void YTMACEShareItems(NSArray<UIBarButtonItem *> *items) {
    if (!YTMACEGlassChromeEnabled()) return;
    SEL setter = NSSelectorFromString(@"setHidesSharedBackground:");
    for (UIBarButtonItem *item in items) {
        if ([item respondsToSelector:setter]) ((void (*)(id, SEL, BOOL))objc_msgSend)(item, setter, NO);
    }
}

static void YTMACESetLeftItems(UINavigationItem *receiver, SEL selector, NSArray *items, BOOL animated) {
    YTMACEShareItems(items);
    if (OriginalSetLeftItems != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetLeftItems)(receiver, selector, items, animated);
}

static void YTMACESetRightItems(UINavigationItem *receiver, SEL selector, NSArray *items, BOOL animated) {
    YTMACEShareItems(items);
    if (OriginalSetRightItems != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetRightItems)(receiver, selector, items, animated);
}

static void YTMACESetLeftItem(UINavigationItem *receiver, SEL selector, UIBarButtonItem *item, BOOL animated) {
    if (item != nil) YTMACEShareItems(@[item]);
    if (OriginalSetLeftItem != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetLeftItem)(receiver, selector, item, animated);
}

static void YTMACESetRightItem(UINavigationItem *receiver, SEL selector, UIBarButtonItem *item, BOOL animated) {
    if (item != nil) YTMACEShareItems(@[item]);
    if (OriginalSetRightItem != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetRightItem)(receiver, selector, item, animated);
}

static void YTMACETopRefreshSoon(UIView *container) {
    dispatch_async(dispatch_get_main_queue(), ^{
        YTMACEApplyTopNavigationGlass(container);
    });
}

static void YTMACETopMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalTopMoveToWindow != NULL) ((void (*)(id, SEL))OriginalTopMoveToWindow)(receiver, selector);
    YTMACETopRefreshSoon(receiver);
}

// The row's buttons change after it first shows (coming back to the app,
// YTMACE's playlist button); the pill is sized again on every layout so it
// never keeps an old size.
static void YTMACETopLayout(UIView *receiver, SEL selector) {
    if (selector != NULL && OriginalTopLayout != NULL) {
        ((void (*)(id, SEL))OriginalTopLayout)(receiver, selector);
    }
    static BOOL applying;
    if (receiver == nil || applying || receiver.window == nil) return;
    // Skip when neither the row nor YTMACE's button beside it moved.
    UIView *companion = YTMACETopGlassCompanion(receiver);
    NSString *shape = [NSString stringWithFormat:@"%@|%@|%d",
        NSStringFromCGRect(receiver.bounds),
        companion == nil ? @"" : NSStringFromCGRect([companion convertRect:companion.bounds toView:receiver]),
        YTMACEGlassChromeEnabled()];
    static const void *shapeKey = &shapeKey;
    if ([objc_getAssociatedObject(receiver, shapeKey) isEqualToString:shape] &&
        objc_getAssociatedObject(receiver, YTMACETopGlassAssociation) != nil) {
        return;
    }
    objc_setAssociatedObject(receiver, shapeKey, shape, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    applying = YES;
    YTMACEApplyTopNavigationGlass(receiver);
    applying = NO;
}

// The glass stretches past the row over YTMACE's button; touches there have
// to reach the glass and the button copy inside it.
static BOOL YTMACETopPointInside(UIView *receiver, SEL selector, CGPoint point, UIEvent *event) {
    BOOL inside = OriginalTopPointInside != NULL
        ? ((BOOL (*)(id, SEL, CGPoint, id))OriginalTopPointInside)(receiver, selector, point, event)
        : NO;
    if (inside) return YES;
    UIView *glass = objc_getAssociatedObject(receiver, YTMACETopGlassAssociation);
    return glass.superview == receiver && !glass.hidden && CGRectContainsPoint(glass.frame, point);
}

static void YTMACETopLayout(UIView *receiver, SEL selector);

// YouTube adds buttons to the row (the gear on the You tab) and resizes it
// after it first shows, without laying it out again.
static void YTMACETopDidAddSubview(UIView *receiver, SEL selector, UIView *subview) {
    if (OriginalTopDidAddSubview != NULL) {
        ((void (*)(id, SEL, id))OriginalTopDidAddSubview)(receiver, selector, subview);
    }
    if ([subview isKindOfClass:UIVisualEffectView.class]) return;
    __weak UIView *weakRow = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{ YTMACETopLayout(weakRow, NULL); });
}

static void YTMACETopSetFrame(UIView *receiver, SEL selector, CGRect frame) {
    CGSize before = receiver.bounds.size;
    if (OriginalTopSetFrame != NULL) ((void (*)(id, SEL, CGRect))OriginalTopSetFrame)(receiver, selector, frame);
    if (CGSizeEqualToSize(before, receiver.bounds.size)) return;
    __weak UIView *weakRow = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{ YTMACETopLayout(weakRow, NULL); });
}

static void YTMACETopMoveToSuperview(UIView *receiver, SEL selector) {
    if (OriginalTopMoveToSuperview != NULL) ((void (*)(id, SEL))OriginalTopMoveToSuperview)(receiver, selector);
    YTMACETopRefreshSoon(receiver);
}


// Music's own top bar (YTMNavigationBarView): its buttons sit directly in the
// bar. Top Bar Buttons: 0 Off, 1 Grouped (one capsule per side), 2 Individual
// (each button inside its own circle, so both stretch when it's pressed). An
// old YES reads as Grouped.
static IMP OriginalMusicNavLayout;
static const void *YTMACEMusicNavGlassAssociation = &YTMACEMusicNavGlassAssociation;

static NSInteger YTMACEMusicTopGlassMode(void) {
    if (!YTMACELiquidGlassAvailable()) return 0;
    id value = YTMACEPreferenceObject(@"YTMACE.Preference.Glass.TopBar");
    NSInteger mode = [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
    return mode == 1 || mode == 2 ? mode : 0;
}

static UIVisualEffectView *YTMACEMusicNavGlass(NSMutableArray<UIVisualEffectView *> *pool, NSUInteger index) {
    while (pool.count <= index) {
        Class effectClass = NSClassFromString(@"UIGlassEffect");
        SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
        UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
            ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
            : [effectClass new];
        UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.userInteractionEnabled = NO;
        glass.clipsToBounds = YES;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        [pool addObject:glass];
    }
    return pool[index];
}

static void YTMACEMusicNavPlace(UIView *bar, UIVisualEffectView *glass, CGRect frame, UIView *below) {
    if (glass.superview != bar || [bar.subviews indexOfObjectIdenticalTo:glass] + 1 != [bar.subviews indexOfObjectIdenticalTo:below]) {
        [bar insertSubview:glass belowSubview:below];
    }
    glass.hidden = NO;
    glass.frame = frame;
    glass.layer.cornerRadius = CGRectGetHeight(frame) * 0.5;
}

static const NSInteger YTMACEMusicNavWrapTag = 0x4D4E4157;

static BOOL YTMACEIsMusicNavWrap(UIView *view) {
    return view.tag == YTMACEMusicNavWrapTag && [view isKindOfClass:UIVisualEffectView.class];
}

// Takes a button's own glass away and puts the button back in the bar.
static void YTMACEMusicNavUnwrap(UIView *bar, UIVisualEffectView *glass) {
    for (UIView *item in glass.contentView.subviews.copy) {
        CGRect frame = item.frame;
        [bar addSubview:item];
        item.frame = frame;
    }
    [glass removeFromSuperview];
}

// A pressed button can stretch past the bar. Under it the header cuts it off,
// and in Library the chip row (a solid view) covers it. So while one is pressed
// the bar goes on top and the header stops clipping; both are put back after,
// since the header needs the clipping when it collapses on scroll.
static const void *YTMACEMusicNavFreedAssociation = &YTMACEMusicNavFreedAssociation;
static const void *YTMACEMusicNavPressAssociation = &YTMACEMusicNavPressAssociation;

@interface YTMACEMusicNavPress : NSObject <UIGestureRecognizerDelegate>
@end

@implementation YTMACEMusicNavPress

+ (instancetype)shared {
    static YTMACEMusicNavPress *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [self new]; });
    return shared;
}

- (void)pressed:(UILongPressGestureRecognizer *)press {
    UIView *bar = press.view.superview;
    if (bar == nil) return;
    if (press.state == UIGestureRecognizerStateBegan) {
        // A new press cancels the restore the last one scheduled.
        objc_setAssociatedObject(bar, YTMACEMusicNavPressAssociation, [NSObject new], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSMutableArray<UIView *> *freed = objc_getAssociatedObject(bar, YTMACEMusicNavFreedAssociation);
        if (freed == nil) {
            freed = [NSMutableArray array];
            objc_setAssociatedObject(bar, YTMACEMusicNavFreedAssociation, freed, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        bar.layer.zPosition = 1.0;
        // The header only, not the page behind it.
        for (UIView *view = bar.superview; view != nil && CGRectGetHeight(view.bounds) < 300.0; view = view.superview) {
            if (!view.clipsToBounds) continue;
            view.clipsToBounds = NO;
            [freed addObject:view];
        }
    } else if (press.state == UIGestureRecognizerStateEnded || press.state == UIGestureRecognizerStateCancelled ||
               press.state == UIGestureRecognizerStateFailed) {
        // Give the glass time to spring back.
        id token = objc_getAssociatedObject(bar, YTMACEMusicNavPressAssociation);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (objc_getAssociatedObject(bar, YTMACEMusicNavPressAssociation) != token) return;
            NSMutableArray<UIView *> *freed = objc_getAssociatedObject(bar, YTMACEMusicNavFreedAssociation);
            for (UIView *view in freed) view.clipsToBounds = YES;
            [freed removeAllObjects];
            bar.layer.zPosition = 0.0;
        });
    }
}

- (BOOL)gestureRecognizer:(__unused UIGestureRecognizer *)gesture
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(__unused UIGestureRecognizer *)other {
    return YES;
}

@end

static void YTMACEMusicNavWrap(UIView *bar, UIButton *button) {
    UIView *around = button.superview.superview;
    UIVisualEffectView *glass = around.superview == bar && YTMACEIsMusicNavWrap(around)
        ? (UIVisualEffectView *)around : nil;
    if (glass == nil) {
        Class effectClass = NSClassFromString(@"UIGlassEffect");
        SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
        UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
            ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
            : [effectClass new];
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactive, YES);
        }
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.tag = YTMACEMusicNavWrapTag;
        UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc]
            initWithTarget:YTMACEMusicNavPress.shared action:@selector(pressed:)];
        press.minimumPressDuration = 0.0;
        press.allowableMovement = CGFLOAT_MAX;
        press.cancelsTouchesInView = NO;
        press.delaysTouchesEnded = NO;
        press.delegate = YTMACEMusicNavPress.shared;
        [glass addGestureRecognizer:press];
        glass.clipsToBounds = NO;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
    }
    const CGRect b = button.frame;
    if (glass.superview != bar) [bar addSubview:glass];
    if (button.superview != glass.contentView) {
        [glass.contentView addSubview:button];
        button.frame = b;
    }
    const CGFloat height = MIN(MAX(40.0, CGRectGetHeight(b) - 4.0), 44.0);
    const CGFloat width = MAX(height, CGRectGetWidth(b) - 4.0);
    const CGRect frame = CGRectMake(CGRectGetMidX(b) - width * 0.5, CGRectGetMidY(b) - height * 0.5, width, height);
    // Center and bounds, not frame: the glass is scaled while it's pressed.
    const CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    if (!CGPointEqualToPoint(glass.center, center)) glass.center = center;
    if (!CGSizeEqualToSize(glass.bounds.size, frame.size)) glass.bounds = CGRectMake(0.0, 0.0, width, height);
    glass.layer.cornerRadius = height * 0.5;
    // The inside keeps the bar's coordinates, so Music can keep placing its buttons.
    CGRect content = glass.contentView.bounds;
    if (!CGPointEqualToPoint(content.origin, frame.origin)) {
        content.origin = frame.origin;
        glass.contentView.bounds = content;
    }
}

static void YTMACEUpdateMusicNav(UIView *bar) {
    NSMutableArray<UIVisualEffectView *> *pool = objc_getAssociatedObject(bar, YTMACEMusicNavGlassAssociation);
    NSInteger mode = YTMACEMusicTopGlassMode();
    // Glass whose button is gone or hidden, or all of it when not Individual.
    for (UIView *subview in bar.subviews.copy) {
        if (!YTMACEIsMusicNavWrap(subview)) continue;
        UIView *item = ((UIVisualEffectView *)subview).contentView.subviews.firstObject;
        if (mode != 2 || item == nil || item.hidden || item.alpha <= 0.01) {
            YTMACEMusicNavUnwrap(bar, (UIVisualEffectView *)subview);
        }
    }
    if (mode == 0) {
        for (UIVisualEffectView *glass in pool) [glass removeFromSuperview];
        return;
    }
    if (pool == nil) {
        pool = [NSMutableArray array];
        objc_setAssociatedObject(bar, YTMACEMusicNavGlassAssociation, pool, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableArray<UIButton *> *left = [NSMutableArray array], *right = [NSMutableArray array];
    CGFloat width = CGRectGetWidth(bar.bounds);
    for (UIView *child in bar.subviews) {
        UIView *subview = YTMACEIsMusicNavWrap(child)
            ? ((UIVisualEffectView *)child).contentView.subviews.firstObject : child;
        if (![subview isKindOfClass:UIButton.class]) continue;
        CGSize size = subview.bounds.size;
        // Icon buttons only: page titles like "Library" are buttons too.
        if (size.height > 64.0 || size.width > 64.0 || !YTMACEButtonHasContent((UIButton *)subview)) continue;
        [(CGRectGetMidX(subview.frame) < width * 0.5 ? left : right) addObject:(UIButton *)subview];
    }
    NSComparator byX = ^NSComparisonResult(UIView *a, UIView *b) {
        return CGRectGetMinX(a.frame) < CGRectGetMinX(b.frame) ? NSOrderedAscending : NSOrderedDescending;
    };
    [left sortUsingComparator:byX];
    [right sortUsingComparator:byX];
    NSUInteger used = 0;
    const CGFloat side = 40.0;
    for (NSArray<UIButton *> *group in @[left, right]) {
        if (group.count == 0) continue;
        if (mode == 1) {
            CGRect frame = CGRectNull;
            for (UIButton *button in group) frame = CGRectUnion(frame, button.frame);
            CGFloat height = MIN(MAX(side, CGRectGetHeight(frame)), 44.0);
            frame = CGRectMake(CGRectGetMinX(frame) - 2.0, CGRectGetMidY(frame) - height * 0.5,
                               CGRectGetWidth(frame) + 4.0, height);
            UIView *below = group.firstObject;
            for (UIButton *button in group) {
                if ([bar.subviews indexOfObjectIdenticalTo:button] < [bar.subviews indexOfObjectIdenticalTo:below]) below = button;
            }
            YTMACEMusicNavPlace(bar, YTMACEMusicNavGlass(pool, used++), frame, below);
            continue;
        }
        for (UIButton *button in group) YTMACEMusicNavWrap(bar, button);
    }
    for (NSUInteger i = used; i < pool.count; i++) [pool[i] removeFromSuperview];
}

static void YTMACEMusicNavLayout(UIView *receiver, SEL selector) {
    if (OriginalMusicNavLayout != NULL) ((void (*)(id, SEL))OriginalMusicNavLayout)(receiver, selector);
    YTMACEUpdateMusicNav(receiver);
}

__attribute__((constructor)) static void YTMACEInstallGlassChrome(void) {
    if (!YTMACELiquidGlassAvailable()) return;
    YTMACEInstallInstanceHook(@"YTMNavigationBarView", @"layoutSubviews",
                              (IMP)YTMACEMusicNavLayout, &OriginalMusicNavLayout);
    [NSNotificationCenter.defaultCenter addObserverForName:YTMACEPreferencesDidChangeNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
            for (UIWindow *window in UIApplication.sharedApplication.windows) {
                NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
                Class bar = NSClassFromString(@"YTMNavigationBarView");
                while (queue.count != 0) {
                    UIView *view = queue.firstObject;
                    [queue removeObjectAtIndex:0];
                    if (bar != Nil && [view isKindOfClass:bar]) [view setNeedsLayout];
                    else [queue addObjectsFromArray:view.subviews];
                }
            }
        }];
    YTMACEInstallInstanceHook(@"YTLightweightQTMButton", @"setBackgroundColor:",
                              (IMP)YTMACEQTMSetBackground, &OriginalQTMSetBackground);
    YTMACEInstallInstanceHook(@"YTLightweightQTMButton", @"touchesBegan:withEvent:",
                              (IMP)YTMACEQTMTouchesBegan, &OriginalQTMTouchesBegan);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"didMoveToWindow",
                              (IMP)YTMACETopMoveToWindow, &OriginalTopMoveToWindow);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"didMoveToSuperview",
                              (IMP)YTMACETopMoveToSuperview, &OriginalTopMoveToSuperview);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"layoutSubviews",
                              (IMP)YTMACETopLayout, &OriginalTopLayout);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"pointInside:withEvent:",
                              (IMP)YTMACETopPointInside, &OriginalTopPointInside);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"didAddSubview:",
                              (IMP)YTMACETopDidAddSubview, &OriginalTopDidAddSubview);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"setFrame:",
                              (IMP)YTMACETopSetFrame, &OriginalTopSetFrame);
    if (!YTMACEGlassChromeEnabled()) return;
    YTMACEInstallInstanceHook(@"YTMultiLineSearchBarView", @"layoutSubviews",
                                           (IMP)YTMACEMultiSearchLayout, &OriginalMultiSearchLayout);
    YTMACEInstallInstanceHook(@"YTSearchBarView", @"layoutSubviews",
                              (IMP)YTMACESearchBarLayout, &OriginalSearchBarLayout);
    YTMACEInstallInstanceHook(@"YTMultiLineSearchBarView", @"didMoveToWindow",
                              (IMP)YTMACEMultiSearchMoveToWindow, &OriginalMultiSearchMoveToWindow);
    YTMACEInstallInstanceHook(@"UIBarButtonItem", @"setHidesSharedBackground:",
                                            (IMP)YTMACEBarItemSetHidesShared, &OriginalSetHidesShared);
    YTMACEInstallInstanceHook(@"UINavigationItem", @"setLeftBarButtonItems:animated:",
                                               (IMP)YTMACESetLeftItems, &OriginalSetLeftItems);
    YTMACEInstallInstanceHook(@"UINavigationItem", @"setRightBarButtonItems:animated:",
                                                (IMP)YTMACESetRightItems, &OriginalSetRightItems);
    YTMACEInstallInstanceHook(@"UINavigationItem", @"setLeftBarButtonItem:animated:",
                                              (IMP)YTMACESetLeftItem, &OriginalSetLeftItem);
    YTMACEInstallInstanceHook(@"UINavigationItem", @"setRightBarButtonItem:animated:",
                                               (IMP)YTMACESetRightItem, &OriginalSetRightItem);
    YTMACEInstallInstanceHook(@"YTSettingsViewController", @"viewDidLayoutSubviews",
                                              (IMP)YTMACESettingsLayout, &OriginalSettingsLayout);
    YTMACEInstallInstanceHook(@"YTHeaderView", @"layoutSubviews",
                                            (IMP)YTMACEHeaderLayout, &OriginalHeaderLayout);
    YTMACEInstallInstanceHook(@"YTHeaderView", @"didMoveToWindow",
                              (IMP)YTMACEHeaderMoveToWindow, &OriginalHeaderMoveToWindow);
}
