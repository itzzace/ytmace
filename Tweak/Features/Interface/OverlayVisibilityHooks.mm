#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"

#import <objc/message.h>
#import "../Downloads/DownloadLog.h"
#import <objc/runtime.h>
extern "C" NSArray<NSString *> *YTMACEFullscreenBarNames(void);
#import <math.h>

static const void *YTMACEOverlayHiddenAssociation = &YTMACEOverlayHiddenAssociation;
static const void *YTMACEOverlayForcedAssociation = &YTMACEOverlayForcedAssociation;
static const void *YTMACEOverlayEnabledAssociation = &YTMACEOverlayEnabledAssociation;
static const void *YTMACEOverlayTransformAssociation = &YTMACEOverlayTransformAssociation;
static const void *YTMACEDoubleTapAssociation = &YTMACEDoubleTapAssociation;
static const void *YTMACEPrevNextParentAssociation = &YTMACEPrevNextParentAssociation;
static const void *YTMACEProductHiddenAssociation = &YTMACEProductHiddenAssociation;
static const void *YTMACETimelyShelfProductAssociation = &YTMACETimelyShelfProductAssociation;
static const NSInteger YTMACETimelyShelfStateHidden = 2;
static IMP OriginalVideoOverlayLayout;
static IMP OriginalShouldHidePreviousButton;
static IMP OriginalShouldHideNextButton;
static IMP OriginalSetPreviousButtonEnabled;
static IMP OriginalSetNextButtonEnabled;
static IMP OriginalDidUpdatePlayerOverlayContent;
static IMP OriginalHasProductsInVideoOverlay;
static IMP OriginalProductsInVideoOverlay;
static IMP OriginalProductPillOverlayDidAddSubview;
static IMP OriginalProductPillControlsDidAddSubview;
static IMP OriginalTimelyShelfDidInsert;
static IMP OriginalTimelyShelfDidUpdate;
static IMP OriginalUpdateTimelyShelfOverlay;
static IMP OriginalUpdateTimelyShelfStateWith;
static IMP OriginalTimelyShelfFrame;
static IMP OriginalTimelyShelfHeightVC;
static IMP OriginalTimelyShelfHeightBar;
static IMP OriginalTimelyShelfHeightInput;
static IMP OriginalPlayerBarShouldShow;
static IMP OriginalAutonavShowEndscreen;
static IMP OriginalWatermarkNodeApply;
static const void *YTMACEWatermarkNodeAssociation = &YTMACEWatermarkNodeAssociation;

static NSUInteger YTMACEProductHiddenCount = 0;

static void YTMACESweepProductViews(UIView *root, BOOL hide);
static void YTMACEApplyProductVisibility(UIView *root);

static BOOL YTMACEOverlayPreference(NSString *key) {
    return YTMACEFeatureEnabled(key);
}

static NSString *YTMACEOverlayToken(UIView *view) {
    return [[NSString stringWithFormat:@"%@ %@ %@",
             NSStringFromClass(view.class),
             view.accessibilityIdentifier ?: @"",
             view.accessibilityLabel ?: @""] lowercaseString];
}

static BOOL YTMACEOverlayTokenMatches(NSString *token,
                                      NSArray<NSString *> *needles) {
    for (NSString *needle in needles) {
        if ([token containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *YTMACEPreviousNextTokens(void) {
    return @[
        @"id.player.previous.button", @"id.player.next.button",
        @"previous.button", @"next.button",
        @"previousbutton", @"nextbutton", @"previous_button", @"next_button",
        @"previous button", @"next button", @"skipprevious", @"skipnext",
        @"replaynextbutton", @"replay_next_button"
    ];
}

static void YTMACESetPreviousNextContainerEnabled(UIView *view, BOOL enabled) {
    if (view == nil) return;
    NSDictionary *baseline = objc_getAssociatedObject(view,
                                                       YTMACEPrevNextParentAssociation);
    if (!enabled) {
        if (baseline == nil) {
            baseline = @{@"interaction": @(view.userInteractionEnabled),
                         @"alpha": @(view.alpha)};
            objc_setAssociatedObject(view, YTMACEPrevNextParentAssociation,
                                     baseline, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.userInteractionEnabled = NO;
        view.alpha = 0.35;
    } else if (baseline != nil) {
        view.userInteractionEnabled = [baseline[@"interaction"] boolValue];
        view.alpha = [baseline[@"alpha"] doubleValue];
        objc_setAssociatedObject(view, YTMACEPrevNextParentAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTMACESetOverlayHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityIdentifier hasPrefix:@"YTMACE"]) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        view,
        YTMACEOverlayHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     YTMACEOverlayHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 YTMACEOverlayHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIView *YTMACEOverlayIvarView(id owner, const char *ivarName) {
    Ivar ivar = class_getInstanceVariable(object_getClass(owner), ivarName);
    return object_getIvar(owner, ivar);
}

static void YTMACEApplyPreviousNextVisibility(id controlsOverlay, BOOL hidden) {
    YTMACESetOverlayHidden(
        YTMACEOverlayIvarView(controlsOverlay, "_previousButtonView"), hidden);
    YTMACESetOverlayHidden(
        YTMACEOverlayIvarView(controlsOverlay, "_nextButtonView"), hidden);
    YTMACESetOverlayHidden(
        YTMACEOverlayIvarView(controlsOverlay, "_previousButtonViewFrostedGlassView"),
        hidden);
    YTMACESetOverlayHidden(
        YTMACEOverlayIvarView(controlsOverlay, "_nextButtonViewFrostedGlassView"),
        hidden);
}

static BOOL YTMACEIsDarkOverlayView(UIView *view) {
    UIView *root = view.superview;
    if (view.class != UIView.class ||
        ![NSStringFromClass(root.class)
            isEqualToString:@"YTMainAppVideoPlayerOverlayView"] ||
        fabs(CGRectGetWidth(view.bounds) - CGRectGetWidth(root.bounds)) >= 2.0 ||
        fabs(CGRectGetHeight(view.bounds) - CGRectGetHeight(root.bounds)) >= 2.0) {
        return NO;
    }
    NSUInteger index = [root.subviews indexOfObjectIdenticalTo:view];
    if (index == NSNotFound || index + 1 >= root.subviews.count) return NO;
    return [NSStringFromClass(root.subviews[index + 1].class)
        isEqualToString:@"YTMainAppVideoOverlayAccessibilityGlassContainerView"];
}

static BOOL YTMACEMatchesAncestorButton(UIView *view, NSString *accessor) {
    SEL selector = NSSelectorFromString(accessor);
    for (UIView *ancestor = view.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        if (![ancestor respondsToSelector:selector]) continue;
        UIView *button = ((id (*)(id, SEL))objc_msgSend)(ancestor, selector);
        if (![button isKindOfClass:UIView.class]) return NO;
        return button == view || [view isDescendantOfView:button];
    }
    return NO;
}

static BOOL YTMACEOverlayShouldHide(UIView *view) {
    NSString *token = YTMACEOverlayToken(view);
    if (YTMACEOverlayPreference(@"YTMACE.Preference.Overlay.DimmingRemoved") &&
        YTMACEIsDarkOverlayView(view)) {
        return YES;
    }
    if (YTMACEOverlayPreference(@"YTMACE.Preference.Overlay.QuickActionsHidden") &&
        YTMACEOverlayTokenMatches(token, @[
            @"quickaction", @"quick_action", @"actionbar", @"action_bar"
        ])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ContinueWatchingDisabled") &&
        YTMACEOverlayTokenMatches(token, @[
            @"continuewatching", @"continue_watching"
        ])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.AutoplayHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"autoplay", @"autonav"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CaptionsButtonHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"caption", @"subtitle", @"closedcaption"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CastHidden") &&
        (YTMACEOverlayTokenMatches(token, @[@"cast", @"airplay", @"routebutton"]) ||
         YTMACEMatchesAncestorButton(view, @"playbackRouteButton"))) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.WatermarkHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"watermark", @"branding"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.InfoCardsHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"infocard", @"info_card", @"cardsbutton"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.EndScreenHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"endscreen", @"end_screen"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PlayPauseHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"playpause", @"play_pause"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.MoreButtonHidden") &&
        YTMACEOverlayTokenMatches(token, @[@"overflowbutton", @"settingsbutton", @"morebutton"])) {
        return YES;
    }
    return NO;
}

static id YTMACEProductOverlayModelValue(id object, NSString *key) {
    if (object == nil || key.length == 0) return nil;
    @try {
        SEL selector = NSSelectorFromString(key);
        if ([object respondsToSelector:selector]) {
            return ((id (*)(id, SEL))objc_msgSend)(object, selector);
        }
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL YTMACEProductOverlayBoolValue(id object, NSString *key) {
    if (object == nil || key.length == 0) return NO;
    @try {
        return [[object valueForKey:key] boolValue];
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL YTMACEIsProductOverlayIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *token = [identifier lowercaseString];
    if ([token isEqualToString:@"player_overlay_product_in_video"]) return YES;
    if ([token containsString:@"player_overlay"] &&
        [token containsString:@"product"]) {
        return YES;
    }
    return NO;
}

static BOOL YTMACEIsTimelyShelfOverlayIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *token = [identifier lowercaseString];
    if ([token isEqualToString:@"player_overlay_timely_shelf"]) return YES;
    if ([token containsString:@"player_overlay"] &&
        [token containsString:@"timely_shelf"]) {
        return YES;
    }
    return NO;
}

static BOOL YTMACEProductPayloadMatches(id object) {
    if (object == nil || [object isKindOfClass:UIView.class]) return NO;
    for (NSString *key in @[@"productsInVideoOverlayRenderer",
                            @"productsInVideoEntity",
                            @"productsInVideoEntityModel",
                            @"productCard",
                            @"shoppingAdInfoCardContentRenderer",
                            @"infoCardProduct"]) {
        if (YTMACEProductOverlayModelValue(object, key) != nil) return YES;
    }
    if (YTMACEProductOverlayBoolValue(object, @"hasProductCard")) {
        return YES;
    }
    if (YTMACEProductOverlayBoolValue(
            object, @"hasShoppingAdInfoCardContentRenderer")) {
        return YES;
    }
    NSString *classToken = [NSStringFromClass([object class]) lowercaseString];
    if (classToken.length != 0 &&
        ([classToken containsString:@"productsinvideo"] ||
         [classToken containsString:@"productinvideo"] ||
         [classToken containsString:@"infocardproduct"] ||
         [classToken containsString:@"shoppingadinfocard"])) {
        return YES;
    }
    return NO;
}

static BOOL YTMACETimelyShelfShoppingPayloadMatches(id object) {
    if (object == nil || [object isKindOfClass:UIView.class]) return NO;
    if (YTMACEProductPayloadMatches(object)) return YES;
    for (NSString *key in @[@"taggedProducts",
                            @"creatorProduct",
                            @"shoppingData"]) {
        if (YTMACEProductOverlayModelValue(object, key) != nil) return YES;
    }
    if (YTMACEProductOverlayBoolValue(object, @"hasTaggedProducts")) {
        return YES;
    }
    NSString *classToken = [NSStringFromClass([object class]) lowercaseString];
    if (classToken.length != 0 &&
        ([classToken containsString:@"shopping"] ||
         [classToken containsString:@"taggedproduct"] ||
         [classToken containsString:@"creatorproduct"] ||
         [classToken containsString:@"merchandise"])) {
        return YES;
    }
    for (NSString *key in @[@"overlayIdentifier", @"elementIdentifier"]) {
        id raw = YTMACEProductOverlayModelValue(object, key);
        if ([raw isKindOfClass:NSString.class] &&
            [[raw lowercaseString] containsString:@"shopping"]) {
            return YES;
        }
    }
    return NO;
}

static id YTMACETimelyShelfElementsRenderer(id overlay) {
    id controller =
        YTMACEProductOverlayModelValue(overlay, @"elementsOverlayViewController");
    return YTMACEProductOverlayModelValue(controller, @"renderer");
}

static BOOL YTMACETimelyShelfElementsShopping(id overlay) {
    NSData *data = YTMACEProductOverlayModelValue(
        YTMACETimelyShelfElementsRenderer(overlay), @"data");
    if (![data isKindOfClass:NSData.class] || data.length == 0) return NO;
    NSData *marker =
        [@"shopping_timely_shelf" dataUsingEncoding:NSASCIIStringEncoding];
    return [data rangeOfData:marker
                     options:0
                       range:NSMakeRange(0, data.length)].location != NSNotFound;
}

BOOL YTMACEProductOverlayMatches(id overlay) {
    if (overlay == nil) return NO;
    NSString *identifier =
        YTMACEProductOverlayModelValue(overlay, @"overlayIdentifier");
    if ([identifier isKindOfClass:NSString.class] &&
        YTMACEIsProductOverlayIdentifier(identifier)) {
        return YES;
    }
    if (YTMACEProductPayloadMatches(overlay)) return YES;
    id renderer = YTMACEProductOverlayModelValue(overlay, @"renderer");
    if (renderer == overlay) renderer = nil;
    NSString *rendererIdentifier = nil;
    if (renderer != nil) {
        rendererIdentifier =
            YTMACEProductOverlayModelValue(renderer, @"overlayIdentifier");
        if ([rendererIdentifier isKindOfClass:NSString.class] &&
            YTMACEIsProductOverlayIdentifier(rendererIdentifier)) {
            return YES;
        }
        if (YTMACEProductPayloadMatches(renderer)) return YES;
    }
    BOOL timely =
        ([identifier isKindOfClass:NSString.class] &&
         YTMACEIsTimelyShelfOverlayIdentifier(identifier)) ||
        ([rendererIdentifier isKindOfClass:NSString.class] &&
         YTMACEIsTimelyShelfOverlayIdentifier(rendererIdentifier));
    if (timely &&
        (YTMACETimelyShelfShoppingPayloadMatches(overlay) ||
         (renderer != nil && YTMACETimelyShelfShoppingPayloadMatches(renderer)) ||
         YTMACETimelyShelfElementsShopping(overlay))) {
        return YES;
    }
    return NO;
}

static BOOL YTMACEShouldDropProductOverlay(id overlay) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACEProductOverlayMatches(overlay);
}

static void YTMACEForwardProductOverlay(id receiver, SEL selector,
                                         id provider, id overlay,
                                         IMP original) {
    if (YTMACEShouldDropProductOverlay(overlay)) return;
    if (original != NULL) {
        ((void (*)(id, SEL, id, id))original)(
            receiver, selector, provider, overlay);
    }
}

static void YTMACEProductPillDidAddSubviewHook(UIView *receiver, SEL selector,
                                                UIView *subview) {
    static Class controlsClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        controlsClass = NSClassFromString(@"YTMainAppControlsOverlayView");
    });
    IMP original = (controlsClass != Nil &&
                    [receiver isKindOfClass:controlsClass])
        ? OriginalProductPillControlsDidAddSubview
        : OriginalProductPillOverlayDidAddSubview;
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, subview);
    }
    YTMACEApplyProductVisibility(subview);
}

static NSArray<NSString *> *YTMACEProductPillTokens(void) {
    static NSArray<NSString *> *tokens;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tokens = @[
            @"product_in_video", @"products_in_video",
            @"tagged_product", @"creator_product",
            @"shopping", @"merchandise",
            @"products", @"tagged"
        ];
    });
    return tokens;
}

// "product" only as the start of a word: labels are localized, and Spanish
// "reproductor" (the player's gear is "Configuración del reproductor")
// would otherwise hide it.
static BOOL YTMACEProductTokenHasBareProduct(NSString *token) {
    NSUInteger start = 0;
    while (start < token.length) {
        const NSRange found = [token rangeOfString:@"product" options:0
                                             range:NSMakeRange(start, token.length - start)];
        if (found.location == NSNotFound) return NO;
        start = NSMaxRange(found);
        if (found.location > 0 &&
            [NSCharacterSet.letterCharacterSet characterIsMember:[token characterAtIndex:found.location - 1]]) {
            continue;
        }
        NSString *rest = [token substringFromIndex:found.location];
        if ([rest hasPrefix:@"production"] || [rest hasPrefix:@"producer"] || [rest hasPrefix:@"productivity"]) continue;
        return YES;
    }
    return NO;
}

static BOOL YTMACEViewLooksLikeProductPill(UIView *view) {
    if (view == nil) return NO;
    // YouTube's own player buttons are never product pills.
    NSString *identifier = view.accessibilityIdentifier;
    if ([identifier hasPrefix:@"id.player."] || [identifier hasPrefix:@"id.autoplay."] ||
        [identifier hasPrefix:@"id.mdx."]) {
        return NO;
    }
    NSString *token = YTMACEOverlayToken(view);
    return YTMACEOverlayTokenMatches(token, YTMACEProductPillTokens()) ||
        YTMACEProductTokenHasBareProduct(token);
}

static void YTMACEProductHiddenCounted(UIView *view, BOOL willHide) {
    NSNumber *baseline = objc_getAssociatedObject(
        view, YTMACEProductHiddenAssociation);
    if (willHide) {
        if (baseline == nil && !view.hidden) YTMACEProductHiddenCount++;
    } else if (baseline != nil) {
        if (YTMACEProductHiddenCount > 0) YTMACEProductHiddenCount--;
    }
}

static BOOL YTMACEProductTokenInString(NSString *string) {
    if (string.length == 0) return NO;
    NSString *token = [string lowercaseString];
    return YTMACEOverlayTokenMatches(token, YTMACEProductPillTokens()) ||
        YTMACEProductTokenHasBareProduct(token);
}

static void YTMACEProductSetHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityIdentifier hasPrefix:@"YTMACE"]) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        view,
        YTMACEProductHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     YTMACEProductHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 YTMACEProductHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIView *YTMACEFindForeignTextExcept(UIView *view, UIView *skip,
                                               NSUInteger depth) {
    if (view == nil || view == skip || depth > 4) return nil;
    if (view.hidden) return nil;
    if (depth == 0) {
        if (!YTMACEProductTokenInString(view.accessibilityLabel) &&
            view.accessibilityLabel.length > 1) {
            return view;
        }
    } else {
        if (YTMACEProductTokenInString(view.accessibilityLabel)) {
            return nil;
        }
        if (view.accessibilityLabel.length > 1) return view;
    }
    if (depth > 0) {
        if ([view isKindOfClass:UILabel.class]) {
            if (!YTMACEProductTokenInString(((UILabel *)view).text) &&
                ((UILabel *)view).text.length > 1) {
                return view;
            }
        } else if ([view isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)view;
            if (!YTMACEProductTokenInString(button.currentTitle) &&
                button.currentTitle.length > 1) {
                return view;
            }
            if (!YTMACEProductTokenInString(button.accessibilityIdentifier) &&
                button.accessibilityIdentifier.length > 1) {
                return view;
            }
        } else if ([view isKindOfClass:UIControl.class]) {
            if (!YTMACEProductTokenInString(view.accessibilityIdentifier) &&
                view.accessibilityIdentifier.length > 1) {
                return view;
            }
        }
    }
    for (UIView *subview in view.subviews) {
        UIView *found = YTMACEFindForeignTextExcept(subview, skip, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void YTMACEHideProductPill(UIView *pill, BOOL hide) {
    YTMACEProductHiddenCounted(pill, hide);
    YTMACEProductSetHidden(pill, hide);
    if (!hide) return;
    UIView *child = pill;
    for (NSUInteger level = 0; level < 4; level++) {
        UIView *parent = child.superview;
        if (parent == nil || parent == child) break;
        NSString *parentClass = NSStringFromClass(parent.class);
        if ([parentClass containsString:@"VideoPlayerOverlay"] ||
            [parentClass containsString:@"ControlsOverlay"]) {
            break;
        }
        CGFloat h = CGRectGetHeight(parent.bounds);
        if (h <= 0.5 || h > 320.0) {
            if (!YTMACEViewLooksLikeProductPill(parent)) break;
        }
        if (YTMACEFindForeignTextExcept(parent, child, 0) != nil) break;
        YTMACEProductHiddenCounted(parent, YES);
        YTMACEProductSetHidden(parent, YES);
        child = parent;
    }
    if (child.superview != nil) {
        [child.superview setNeedsLayout];
    }
}

static void YTMACESetOverlayForcedVisible(UIView *view, BOOL forced) {
    NSDictionary *baseline = objc_getAssociatedObject(
        view,
        YTMACEOverlayForcedAssociation
    );
    if (forced) {
        if (baseline == nil) {
            baseline = @{@"hidden": @(view.hidden), @"alpha": @(view.alpha)};
            objc_setAssociatedObject(view,
                                     YTMACEOverlayForcedAssociation,
                                     baseline,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = NO;
        view.alpha = 1.0;
    } else if (baseline != nil) {
        view.hidden = [baseline[@"hidden"] boolValue];
        view.alpha = [baseline[@"alpha"] doubleValue];
        objc_setAssociatedObject(view,
                                 YTMACEOverlayForcedAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTMACEApplyOverlayBehavior(UIView *view) {
    NSString *token = YTMACEOverlayToken(view);
    BOOL playPause = YTMACEOverlayTokenMatches(token, @[
        @"playpause", @"play_pause", @"playbackbutton"
    ]);
    BOOL control = [view isKindOfClass:UIControl.class] ||
        YTMACEOverlayTokenMatches(token, @[@"control", @"button"]);
    BOOL force = (YTMACEOverlayPreference(@"YTMACE.Preference.Overlay.AlwaysShowPlayPause") && playPause) ||
        (YTMACEOverlayPreference(@"YTMACE.Preference.Overlay.AlwaysShowControls") && control);
    YTMACESetOverlayForcedVisible(view, force);

    BOOL previousNext = YTMACEOverlayTokenMatches(
        token, YTMACEPreviousNextTokens());
    BOOL disablePreviousNext = YTMACEOverlayPreference(
        @"YTMACE.Preference.Overlay.PreviousNextDisabled");
    if ([view isKindOfClass:UIControl.class]) {
        UIControl *controlView = (UIControl *)view;
        NSNumber *baseline = objc_getAssociatedObject(
            view,
            YTMACEOverlayEnabledAssociation
        );
        if (disablePreviousNext && previousNext) {
            if (baseline == nil) {
                objc_setAssociatedObject(view,
                                         YTMACEOverlayEnabledAssociation,
                                         @(controlView.enabled),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            controlView.enabled = NO;
            controlView.alpha = 0.35;
        } else if (baseline != nil) {
            controlView.enabled = baseline.boolValue;
            controlView.alpha = 1.0;
            objc_setAssociatedObject(view,
                                     YTMACEOverlayEnabledAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (previousNext) {
        UIView *container = view.superview;
        if ([NSStringFromClass(container.class)
                containsString:@"TransportControlsButtonView"]) {
            YTMACESetPreviousNextContainerEnabled(container,
                                                   !disablePreviousNext);
        }
    }

    NSValue *transform = objc_getAssociatedObject(
        view,
        YTMACEOverlayTransformAssociation
    );
    if (YTMACEOverlayPreference(@"YTMACE.Preference.Overlay.CompactPreviousNext") && previousNext) {
        if (transform == nil) {
            objc_setAssociatedObject(view,
                                     YTMACEOverlayTransformAssociation,
                                     [NSValue valueWithCGAffineTransform:view.transform],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.transform = CGAffineTransformScale(
            transform != nil ? transform.CGAffineTransformValue : view.transform,
            0.78,
            0.78
        );
    } else if (transform != nil) {
        view.transform = transform.CGAffineTransformValue;
        objc_setAssociatedObject(view,
                                 YTMACEOverlayTransformAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if (![recognizer isKindOfClass:UITapGestureRecognizer.class] ||
            ((UITapGestureRecognizer *)recognizer).numberOfTapsRequired < 2) {
            continue;
        }
        NSNumber *baseline = objc_getAssociatedObject(
            recognizer,
            YTMACEDoubleTapAssociation
        );
        if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.DoubleTapDisabled")) {
            if (baseline == nil) {
                objc_setAssociatedObject(recognizer,
                                         YTMACEDoubleTapAssociation,
                                         @(recognizer.enabled),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            recognizer.enabled = NO;
        } else if (baseline != nil) {
            recognizer.enabled = baseline.boolValue;
            objc_setAssociatedObject(recognizer,
                                     YTMACEDoubleTapAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void YTMACEApplyOverlayTree(UIView *view) {
    YTMACEApplyOverlayBehavior(view);
    YTMACESetOverlayHidden(view, YTMACEOverlayShouldHide(view));
    for (UIView *subview in view.subviews) {
        YTMACEApplyOverlayTree(subview);
    }
}

static void YTMACEApplyOverlaySelectors(id overlay) {
    NSDictionary<NSString *, NSString *> *selectors = @{
        @"autoplaySwitch": @"YTMACE.Preference.Overlay.AutoplayHidden",
        @"autoplayButton": @"YTMACE.Preference.Overlay.AutoplayHidden",
        @"captionsButton": @"YTMACE.Preference.Overlay.CaptionsButtonHidden",
        @"closedCaptionsButton": @"YTMACE.Preference.Overlay.CaptionsButtonHidden",
        @"castButton": @"YTMACE.Preference.Overlay.CastHidden",
        @"playbackRouteButton": @"YTMACE.Preference.Overlay.CastHidden",
        @"closedCaptionsOrSubtitlesButton": @"YTMACE.Preference.Overlay.CaptionsButtonHidden",
        @"infoCardButton": @"YTMACE.Preference.Overlay.InfoCardsHidden",
        @"watermarkView": @"YTMACE.Preference.Overlay.WatermarkHidden",
        @"featuredChannelWatermarkImageView": @"YTMACE.Preference.Overlay.WatermarkHidden",
        @"endscreenView": @"YTMACE.Preference.Overlay.EndScreenHidden",
        @"creatorEndscreenView": @"YTMACE.Preference.Overlay.EndScreenHidden",
        @"playPauseButton": @"YTMACE.Preference.Overlay.PlayPauseHidden",
        @"overflowButton": @"YTMACE.Preference.Overlay.MoreButtonHidden",
        @"settingsButton": @"YTMACE.Preference.Overlay.MoreButtonHidden"
    };
    for (NSString *name in selectors) {
        SEL selector = NSSelectorFromString(name);
        if (![overlay respondsToSelector:selector]) {
            continue;
        }
        id value = ((id (*)(id, SEL))objc_msgSend)(overlay, selector);
        if ([value isKindOfClass:UIView.class]) {
            YTMACESetOverlayHidden(value,
                                   YTMACEFeatureEnabled(selectors[name]));
        }
    }
}

static void YTMACESweepProductViews(UIView *root, BOOL hide) {
    if (root == nil) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count != 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (view.hidden &&
            objc_getAssociatedObject(view,
                                     YTMACEProductHiddenAssociation) != nil) {
            if (!hide) {
                YTMACEProductHiddenCounted(view, NO);
                YTMACEProductSetHidden(view, NO);
            } else {
                continue;
            }
        }
        if (hide && YTMACEViewLooksLikeProductPill(view)) {
            YTMACEHideProductPill(view, YES);
            continue;
        }
        if (!hide &&
            objc_getAssociatedObject(view,
                                     YTMACEProductHiddenAssociation) != nil) {
            YTMACEProductHiddenCounted(view, NO);
            YTMACEProductSetHidden(view, NO);
        }
        [stack addObjectsFromArray:view.subviews];
    }
}

static void YTMACEApplyProductVisibility(UIView *root) {
    if (root == nil) return;
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden")) {
        YTMACESweepProductViews(root, YES);
    } else if (YTMACEProductHiddenCount > 0) {
        YTMACESweepProductViews(root, NO);
        if (YTMACEProductHiddenCount > 0) {
            YTMACEProductHiddenCount = 0;
        }
    }
}

BOOL YTMACEProductIdentifierMatches(NSString *identifier) {
    if (identifier.length == 0) return NO;
    return YTMACEProductTokenInString(identifier);
}

static id YTMACEElementsValue(id object, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTMACENodeIsInVideoSubtitle(id node) {
    id controller = YTMACEElementsValue(node, @"nodeController");
    for (NSUInteger depth = 0; controller != nil && depth < 8; depth++) {
        id component = YTMACEElementsValue(controller, @"owningComponent");
        if (component != nil) {
            NSString *uri = [YTMACEElementsValue(component, @"templateURI") description];
            return [uri hasPrefix:@"video_subtitle.eml"];
        }
        controller = YTMACEElementsValue(controller, @"parent");
    }
    return NO;
}

static BOOL YTMACESubtitleSeparatorCharacter(unichar character, BOOL *bullet) {
    if (character == 0x2022 || character == 0x00B7) {
        *bullet = YES;
        return YES;
    }
    return [NSCharacterSet.whitespaceCharacterSet characterIsMember:character];
}

static NSArray<NSValue *> *YTMACESubtitleSeparators(NSString *string) {
    NSMutableArray<NSValue *> *separators = [NSMutableArray array];
    NSUInteger length = string.length;
    for (NSUInteger index = 0; index < length;) {
        BOOL bullet = NO;
        NSUInteger start = index;
        while (index < length &&
               YTMACESubtitleSeparatorCharacter([string characterAtIndex:index], &bullet)) {
            index++;
        }
        if (index == start) {
            index++;
            continue;
        }
        if (index - start >= 2 || bullet) {
            [separators addObject:[NSValue valueWithRange:NSMakeRange(start, index - start)]];
        }
    }
    return separators;
}

static BOOL YTMACEIsProductCount(NSString *segment) {
    NSString *text = [segment lowercaseString];
    if (text.length == 0 ||
        ![NSCharacterSet.decimalDigitCharacterSet characterIsMember:[text characterAtIndex:0]] ||
        !YTMACEProductTokenHasBareProduct(text)) {
        return NO;
    }
    NSArray<NSString *> *words = [text componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceCharacterSet];
    return words.count <= 2;
}

NSAttributedString *YTMACESubtitleWithoutProductCount(id node, NSAttributedString *text) {
    if (![text isKindOfClass:NSAttributedString.class] || text.length == 0 ||
        [text.string rangeOfString:@"product"
                           options:NSCaseInsensitiveSearch].location == NSNotFound ||
        !YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden")) {
        return text;
    }
    NSString *string = text.string;
    NSArray<NSValue *> *separators = YTMACESubtitleSeparators(string);
    NSMutableArray<NSValue *> *pieces = [NSMutableArray array];
    NSMutableIndexSet *counts = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *gaps = [NSMutableIndexSet indexSet];
    NSUInteger start = 0;
    for (NSUInteger slot = 0; slot <= separators.count; slot++) {
        NSRange separator = slot < separators.count ? separators[slot].rangeValue
                                                    : NSMakeRange(string.length, 0);
        NSRange segment = NSMakeRange(start, separator.location - start);
        if (segment.length != 0) {
            if (YTMACEIsProductCount([string substringWithRange:segment])) {
                [counts addIndex:pieces.count];
            }
            [pieces addObject:[NSValue valueWithRange:segment]];
        }
        if (separator.length != 0) {
            [gaps addIndex:pieces.count];
            [pieces addObject:[NSValue valueWithRange:separator]];
        }
        start = NSMaxRange(separator);
    }
    if (counts.count == 0 || !YTMACENodeIsInVideoSubtitle(node)) return text;

    NSMutableAttributedString *filtered = [NSMutableAttributedString new];
    BOOL leading = separators.count != 0 && separators.firstObject.rangeValue.location == 0;
    BOOL kept = NO;
    NSRange pending = NSMakeRange(NSNotFound, 0);
    for (NSUInteger index = 0; index < pieces.count; index++) {
        NSRange range = pieces[index].rangeValue;
        if ([gaps containsIndex:index]) {
            pending = range;
            continue;
        }
        if ([counts containsIndex:index]) continue;
        if (pending.location != NSNotFound && (kept || leading)) {
            [filtered appendAttributedString:[text attributedSubstringFromRange:pending]];
        }
        [filtered appendAttributedString:[text attributedSubstringFromRange:range]];
        kept = YES;
        pending = NSMakeRange(NSNotFound, 0);
    }
    BOOL trailing = separators.count != 0 &&
        NSMaxRange(separators.lastObject.rangeValue) == string.length;
    if (trailing && pending.location != NSNotFound && (kept || leading)) {
        [filtered appendAttributedString:[text attributedSubstringFromRange:pending]];
    }
    return filtered;
}

static IMP OriginalTextNodeSetNodeController;

static void YTMACETextNodeSetNodeController(id receiver, SEL selector, id controller) {
    if (OriginalTextNodeSetNodeController != NULL) {
        ((void (*)(id, SEL, id))OriginalTextNodeSetNodeController)(receiver, selector,
                                                                   controller);
    }
    NSAttributedString *text = YTMACEElementsValue(receiver, @"attributedText");
    NSAttributedString *filtered = YTMACESubtitleWithoutProductCount(receiver, text);
    if (filtered != text) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            receiver, NSSelectorFromString(@"setAttributedText:"), filtered);
    }
}

BOOL YTMACEViewIsInsidePlayerOverlay(UIView *view) {
    NSUInteger depth = 0;
    for (UIView *node = view; node != nil && depth < 12;
         node = node.superview, depth++) {
        NSString *className = NSStringFromClass(node.class);
        if ([className isEqualToString:@"YTMainAppVideoPlayerOverlayView"] ||
            [className isEqualToString:@"YTMainAppControlsOverlayView"]) {
            return YES;
        }
    }
    return NO;
}

void YTMACEHideProductSubtree(UIView *root) {
    if (root == nil || !YTMACEViewIsInsidePlayerOverlay(root)) return;
    YTMACESweepProductViews(root, YES);
}

static void YTMACEVideoOverlayLayout(UIView *receiver, SEL selector) {
    if (OriginalVideoOverlayLayout != NULL) {
        ((void (*)(id, SEL))OriginalVideoOverlayLayout)(receiver, selector);
    }
    YTMACEApplyOverlaySelectors(receiver);
    YTMACEApplyProductVisibility(receiver);
    if (YTMACEOverlayPreference(@"YTMACE.Preference.Overlay.DimmingRemoved")) {
        for (UIView *subview in receiver.subviews) {
            if (YTMACEIsDarkOverlayView(subview)) {
                YTMACESetOverlayHidden(subview, YES);
            }
        }
    }
}

static void YTMACEDidUpdatePlayerOverlayContent(id receiver, SEL selector,
                                                 id provider, id overlay) {
    YTMACEForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalDidUpdatePlayerOverlayContent);
}

static BOOL YTMACEHasProductsInVideoOverlay(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden")) return NO;
    return OriginalHasProductsInVideoOverlay != NULL &&
        ((BOOL (*)(id, SEL))OriginalHasProductsInVideoOverlay)(receiver, selector);
}

static id YTMACEProductsInVideoOverlay(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden")) return nil;
    return OriginalProductsInVideoOverlay == NULL ? nil :
        ((id (*)(id, SEL))OriginalProductsInVideoOverlay)(receiver, selector);
}

static void YTMACETimelyShelfDidInsert(id receiver, SEL selector,
                                         id provider, id overlay) {
    YTMACEForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalTimelyShelfDidInsert);
}

static void YTMACETimelyShelfDidUpdate(id receiver, SEL selector,
                                        id provider, id overlay) {
    YTMACEForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalTimelyShelfDidUpdate);
}

static void YTMACEUpdateTimelyShelfOverlay(id receiver, SEL selector,
                                            id overlay) {
    if (YTMACEShouldDropProductOverlay(overlay)) {
        return;
    }
    if (OriginalUpdateTimelyShelfOverlay != NULL) {
        ((void (*)(id, SEL, id))OriginalUpdateTimelyShelfOverlay)(
            receiver, selector, overlay);
    }
}

static BOOL YTMACETimelyShelfOverlayIsProduct(id overlay) {
    if (overlay == nil) return NO;
    id renderer = YTMACETimelyShelfElementsRenderer(overlay);
    if (renderer == nil) return YTMACEProductOverlayMatches(overlay);
    NSNumber *cached =
        objc_getAssociatedObject(renderer, YTMACETimelyShelfProductAssociation);
    if (cached == nil) {
        cached = @(YTMACEProductOverlayMatches(overlay));
        objc_setAssociatedObject(renderer, YTMACETimelyShelfProductAssociation,
                                 cached, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return cached.boolValue;
}

static BOOL YTMACETimelyShelfShowsProduct(id manager) {
    if (manager == nil) return NO;
    id active =
        YTMACEProductOverlayModelValue(manager, @"activeTimelyShelfOverlay");
    if (active != nil) return YTMACETimelyShelfOverlayIsProduct(active);
    if (YTMACEProductOverlayBoolValue(manager,
                                      @"isIosMultipleTimelyShelvesEnabled")) {
        return NO;
    }
    NSDictionary *shelves =
        YTMACEProductOverlayModelValue(manager, @"timelyShelfDictionary");
    if (![shelves isKindOfClass:NSDictionary.class]) return NO;
    for (id overlay in shelves.allValues) {
        if (YTMACETimelyShelfOverlayIsProduct(overlay)) return YES;
    }
    return NO;
}

static id YTMACETimelyShelfManagerForOwner(id owner) {
    SEL managerSelector = NSSelectorFromString(@"timelyShelfStateManager");
    if (![owner respondsToSelector:managerSelector] &&
        [owner respondsToSelector:@selector(delegate)]) {
        owner = ((id (*)(id, SEL))objc_msgSend)(owner, @selector(delegate));
    }
    if (![owner respondsToSelector:managerSelector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(owner, managerSelector);
}

static void YTMACEUpdateTimelyShelfStateWith(id receiver, SEL selector,
                                              NSInteger state) {
    if (state != YTMACETimelyShelfStateHidden &&
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACETimelyShelfShowsProduct(receiver)) {
        state = YTMACETimelyShelfStateHidden;
    }
    if (OriginalUpdateTimelyShelfStateWith != NULL) {
        ((void (*)(id, SEL, NSInteger))OriginalUpdateTimelyShelfStateWith)(
            receiver, selector, state);
    }
}

static void YTMACETimelyShelfFrame(id receiver, SEL selector,
                                    id shelf, CGRect overlayBounds) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACETimelyShelfOverlayIsProduct(shelf)) {
        id view = YTMACEProductOverlayModelValue(shelf, @"overlayView");
        if ([view isKindOfClass:UIView.class]) {
            UIView *shelfView = (UIView *)view;
            YTMACEProductHiddenCounted(shelfView, YES);
            YTMACEProductSetHidden(shelfView, YES);
            shelfView.frame = CGRectZero;
        }
        return;
    }
    if (OriginalTimelyShelfFrame != NULL) {
        ((void (*)(id, SEL, id, CGRect))OriginalTimelyShelfFrame)(
            receiver, selector, shelf, overlayBounds);
    }
}

static CGFloat YTMACETimelyShelfHeightHook(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACETimelyShelfShowsProduct(
            YTMACETimelyShelfManagerForOwner(receiver))) {
        return 0.0;
    }
    static Class barClass;
    static Class inputClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        barClass = NSClassFromString(@"YTPlayerBarController");
        inputClass = NSClassFromString(@"YTPlayerBarLayoutInput");
    });
    IMP original = OriginalTimelyShelfHeightVC;
    if (barClass != Nil && [receiver isKindOfClass:barClass]) {
        original = OriginalTimelyShelfHeightBar;
    } else if (inputClass != Nil && [receiver isKindOfClass:inputClass]) {
        original = OriginalTimelyShelfHeightInput;
    }
    return original == NULL ? 0.0 :
        ((CGFloat (*)(id, SEL))original)(receiver, selector);
}

static BOOL YTMACEShouldHidePreviousButton(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PreviousNextHidden")) return YES;
    // seeking works without a previous video
    if (YTMACEPreviousNextSeekSeconds() > 0) return NO;
    return OriginalShouldHidePreviousButton == NULL
        ? NO
        : ((BOOL (*)(id, SEL))OriginalShouldHidePreviousButton)(
            receiver, selector);
}

static BOOL YTMACEShouldHideNextButton(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PreviousNextHidden")) return YES;
    if (YTMACEPreviousNextSeekSeconds() > 0) return NO;
    return OriginalShouldHideNextButton == NULL
        ? NO
        : ((BOOL (*)(id, SEL))OriginalShouldHideNextButton)(
            receiver, selector);
}

static void YTMACESetPreviousButtonEnabled(id receiver, SEL selector, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))OriginalSetPreviousButtonEnabled)(
        receiver, selector, enabled || YTMACEPreviousNextSeekSeconds() > 0);
    YTMACEApplyPreviousNextVisibility(
        receiver,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PreviousNextHidden"));
}

static void YTMACESetNextButtonEnabled(id receiver, SEL selector, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))OriginalSetNextButtonEnabled)(
        receiver, selector, enabled || YTMACEPreviousNextSeekSeconds() > 0);
    YTMACEApplyPreviousNextVisibility(
        receiver,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PreviousNextHidden"));
}

static BOOL YTMACEPlayerBarShouldShow(id receiver, SEL selector, id controller) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProgressAlwaysVisible")) {
        return YES;
    }
    return ((BOOL (*)(id, SEL, id))OriginalPlayerBarShouldShow)(receiver, selector, controller);
}

static BOOL YTMACEAutonavFlag(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static void YTMACEAutonavShowEndscreen(id receiver, SEL selector) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.AutoplayPromptHidden")) {
        if (OriginalAutonavShowEndscreen != NULL) {
            ((void (*)(id, SEL))OriginalAutonavShowEndscreen)(receiver, selector);
        }
        return;
    }
    SEL delegateGetter = NSSelectorFromString(@"endscreenDelegate");
    id delegate = [receiver respondsToSelector:delegateGetter] ?
        ((id (*)(id, SEL))objc_msgSend)(receiver, delegateGetter) : nil;
    SEL play = NSSelectorFromString(@"playAutonav");
    if ((YTMACEAutonavFlag(receiver, @"shouldAutonavInBackground") ||
         YTMACEAutonavFlag(receiver, @"shouldStartCountdown")) &&
        !YTMACEAutonavFlag(delegate, @"isVideoInSingleLoop") &&
        [receiver respondsToSelector:play]) {
        ((void (*)(id, SEL))objc_msgSend)(receiver, play);
    }
}

static void YTMACEApplyWatermarkNode(id node) {
    BOOL hide = YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.WatermarkHidden");
    if (!hide && objc_getAssociatedObject(node, YTMACEWatermarkNodeAssociation) == nil) return;
    objc_setAssociatedObject(node, YTMACEWatermarkNodeAssociation, hide ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(node, NSSelectorFromString(@"setHidden:"), hide);
}

static void YTMACEWatermarkNodeApply(id receiver, SEL selector) {
    if (OriginalWatermarkNodeApply != NULL) {
        ((void (*)(id, SEL))OriginalWatermarkNodeApply)(receiver, selector);
    }
    SEL getter = NSSelectorFromString(@"accessibilityIdentifier");
    if (![receiver respondsToSelector:getter] ||
        ![receiver respondsToSelector:NSSelectorFromString(@"setHidden:")]) {
        return;
    }
    id identifier = ((id (*)(id, SEL))objc_msgSend)(receiver, getter);
    if (![identifier isKindOfClass:NSString.class] || ![identifier isEqualToString:@"watermark_image"]) return;
    if (NSThread.isMainThread) {
        YTMACEApplyWatermarkNode(receiver);
        return;
    }
    __weak id weakNode = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{
        id node = weakNode;
        if (node != nil) YTMACEApplyWatermarkNode(node);
    });
}

static NSString *const YTMACEFullscreenActionsKey =
    @"YTMACE.Preference.Overlay.FullscreenActionsHidden";

static CGFloat const YTMACEFullscreenActionsReservedHeight = 34.0;

static IMP OriginalFullscreenActionsLayout;
static IMP OriginalFullscreenEngagementLayout;
static IMP OriginalFullscreenActionBarHeight;
static IMP OriginalFullscreenActionsSizeThatFits;
static void YTMACEApplyHidden(UIView *view, NSString *key) {
    const BOOL hidden = YTMACEFeatureEnabled(key);
    if (view.hidden != hidden) view.hidden = hidden;
}

// Fullscreen bar (under the progress bar): a pill of buttons on the left and
// More videos on the right, both built from Elements nodes. Hidden buttons are
// collapsed to zero width so the pill shrinks to the ones left.
typedef struct { NSInteger unit; CGFloat value; } YTMACEDimension;
static const void *YTMACEFullscreenCollapsedKey = &YTMACEFullscreenCollapsedKey;
static const void *YTMACEFullscreenWidthsKey = &YTMACEFullscreenWidthsKey;

static id YTMACEFullscreenGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return object != nil && [object respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static void YTMACEFullscreenRelayout(id node) {
    for (id current = node; current != nil; current = YTMACEFullscreenGet(current, @"supernode")) {
        SEL invalidate = NSSelectorFromString(@"invalidateCalculatedLayout");
        if ([current respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(current, invalidate);
        SEL needs = NSSelectorFromString(@"setNeedsLayout");
        if ([current respondsToSelector:needs]) ((void (*)(id, SEL))objc_msgSend)(current, needs);
    }
}

static BOOL YTMACEFullscreenCollapse(id node, BOOL collapse) {
    if (node == nil) return NO;
    if ([objc_getAssociatedObject(node, YTMACEFullscreenCollapsedKey) boolValue] == collapse) return NO;
    id style = YTMACEFullscreenGet(node, @"style");
    NSArray<NSString *> *names = @[@"width", @"minWidth", @"maxWidth"];
    if (collapse) {
        NSMutableArray *saved = [NSMutableArray array];
        for (NSString *name in names) {
            SEL getter = NSSelectorFromString(name);
            YTMACEDimension value = {0, 0};
            if ([style respondsToSelector:getter]) {
                value = ((YTMACEDimension (*)(id, SEL))objc_msgSend)(style, getter);
            }
            [saved addObject:[NSValue valueWithBytes:&value objCType:@encode(YTMACEDimension)]];
        }
        objc_setAssociatedObject(node, YTMACEFullscreenWidthsKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<NSValue *> *saved = objc_getAssociatedObject(node, YTMACEFullscreenWidthsKey);
    for (NSUInteger index = 0; index < names.count; index++) {
        NSString *name = names[index];
        SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@%@:",
            [name substringToIndex:1].uppercaseString, [name substringFromIndex:1]]);
        if (![style respondsToSelector:setter]) continue;
        YTMACEDimension value = {1, 0};
        if (!collapse) {
            value = (YTMACEDimension){0, 0};
            if (index < saved.count) [saved[index] getValue:&value];
        }
        ((void (*)(id, SEL, YTMACEDimension))objc_msgSend)(style, setter, value);
    }
    SEL hidden = NSSelectorFromString(@"setHidden:");
    if ([node respondsToSelector:hidden]) ((void (*)(id, SEL, BOOL))objc_msgSend)(node, hidden, collapse);
    objc_setAssociatedObject(node, YTMACEFullscreenCollapsedKey, @(collapse), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static NSString *YTMACEFullscreenID(id node) {
    id value = YTMACEFullscreenGet(node, @"accessibilityIdentifier");
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSArray *YTMACEFullscreenChildren(id node) {
    NSArray *children = YTMACEFullscreenGet(node, @"yogaChildren");
    return [children isKindOfClass:NSArray.class] ? children : @[];
}

// The bar's nodes:
//   root > wrapper > [pill, spacer, More videos]
//   pill > [glass, wrapper > like, wrapper > dislike, ..., wrapper > ⋯]
// Wrappers have no size of their own; each button is the one node inside.
static id YTMACEFullscreenButton(id slot) {
    if (YTMACEFullscreenID(slot).length != 0) return slot;
    for (id child in YTMACEFullscreenChildren(slot)) {
        if (YTMACEFullscreenID(child).length != 0) return child;
    }
    return nil;
}

static BOOL YTMACEFullscreenIsPill(id group) {
    for (id slot in YTMACEFullscreenChildren(group)) {
        if ([YTMACEFullscreenID(YTMACEFullscreenButton(slot)) isEqualToString:@"id.video.like.button"]) return YES;
    }
    return NO;
}

static const void *YTMACEFullscreenNameKey = &YTMACEFullscreenNameKey;

// YTMACE's buttons in the fullscreen zone, as [{id, width}] in their own
// order. Each gets a gap of that width in YouTube's pill, placed by the saved
// order (which names YouTube's buttons and ours), and OverlayButtonHost lays
// the button over it. The gap is a margin on the YouTube button next to it.
// Extra nodes in the pill never become real subnodes, and Texture crashes
// when it later inserts a button at a position counted with them.
NSArray<NSDictionary *> *YTMACEFullscreenGroups = nil;

typedef struct {
    YTMACEDimension top, left, bottom, right, start, end, horizontal, vertical, all;
} YTMACEEdgeInsets;

static const void *YTMACEFullscreenMarginKey = &YTMACEFullscreenMarginKey;
static const void *YTMACEFullscreenGapKey = &YTMACEFullscreenGapKey;
static __weak id YTMACEFullscreenLivePill;
// group id -> {slot, offset, width, gap, after}
static NSDictionary<NSString *, NSDictionary *> *YTMACEFullscreenAnchors;

// Finds element's spot in a layout tree, relative to the tree's node.
static BOOL YTMACEFindInLayout(id layout, id element, CGPoint origin, int depth, CGRect *frame) {
    if (layout == nil || depth > 6) return NO;
    for (id sublayout in YTMACEFullscreenGet(layout, @"sublayouts")) {
        CGPoint position = ((CGPoint (*)(id, SEL))objc_msgSend)(sublayout, NSSelectorFromString(@"position"));
        CGSize size = ((CGSize (*)(id, SEL))objc_msgSend)(sublayout, NSSelectorFromString(@"size"));
        CGPoint at = CGPointMake(origin.x + (isfinite(position.x) ? position.x : 0.0),
                                 origin.y + (isfinite(position.y) ? position.y : 0.0));
        if (YTMACEFullscreenGet(sublayout, @"layoutElement") == element) {
            *frame = (CGRect){at, size};
            return YES;
        }
        if (YTMACEFindInLayout(sublayout, element, at, depth + 1, frame)) return YES;
    }
    return NO;
}

// Where the gap for one of our buttons is, in view's coordinates. It comes
// from the spot of the YouTube button it sits beside in the pill's last layout.
BOOL YTMACEFullscreenGroupFrame(NSString *group, UIView *view, CGRect *frame) {
    NSDictionary *anchor = YTMACEFullscreenAnchors[group];
    id pill = YTMACEFullscreenLivePill;
    id slot = anchor[@"slot"];
    if (slot == nil || pill == nil || view == nil) return NO;
    SEL loaded = NSSelectorFromString(@"isNodeLoaded");
    if (![pill respondsToSelector:loaded] || !((BOOL (*)(id, SEL))objc_msgSend)(pill, loaded)) return NO;
    CALayer *layer = YTMACEFullscreenGet(pill, @"layer");
    if (![layer isKindOfClass:CALayer.class]) return NO;
    BOOL inside = NO;
    for (CALayer *current = layer; current != nil; current = current.superlayer) {
        if (current == view.layer) { inside = YES; break; }
    }
    id layout = YTMACEFullscreenGet(pill, @"calculatedLayout");
    CGRect local;
    if (!inside || !YTMACEFindInLayout(layout, slot, CGPointZero, 0, &local)) return NO;
    const CGFloat width = [anchor[@"width"] doubleValue];
    const CGFloat offset = [anchor[@"offset"] doubleValue];
    if (width < 1.0) return NO;
    const CGFloat x = [anchor[@"after"] boolValue] ? CGRectGetMaxX(local) + offset
                                                  : CGRectGetMinX(local) - [anchor[@"gap"] doubleValue] + offset;
    CGFloat midY = CGRectGetMidY(local);
    if (CGRectGetHeight(local) < 1.0 && layout != nil) {
        midY = ((CGSize (*)(id, SEL))objc_msgSend)(layout, NSSelectorFromString(@"size")).height / 2.0;
    }
    *frame = [layer convertRect:CGRectMake(x, midY - 24.0, width, 48.0) toLayer:view.layer];
    return YES;
}

// Adds our gap to the margin YouTube gave the button. Yoga uses start/end
// over left/right when they're set. Returns YES when it changed.
static BOOL YTMACESetSlotGap(id slot, CGFloat before, CGFloat after) {
    NSValue *applied = objc_getAssociatedObject(slot, YTMACEFullscreenGapKey);
    if (CGSizeEqualToSize(applied != nil ? applied.CGSizeValue : CGSizeZero, CGSizeMake(before, after))) return NO;
    id style = YTMACEFullscreenGet(slot, @"style");
    SEL getter = NSSelectorFromString(@"margin");
    SEL setter = NSSelectorFromString(@"setMargin:");
    if (![style respondsToSelector:getter] || ![style respondsToSelector:setter]) return NO;
    YTMACEEdgeInsets margin;
    NSValue *saved = objc_getAssociatedObject(slot, YTMACEFullscreenMarginKey);
    if (saved == nil) {
        margin = ((YTMACEEdgeInsets (*)(id, SEL))objc_msgSend)(style, getter);
        objc_setAssociatedObject(slot, YTMACEFullscreenMarginKey,
                                 [NSValue valueWithBytes:&margin objCType:@encode(YTMACEEdgeInsets)],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        [saved getValue:&margin];
    }
    YTMACEDimension *leading = margin.start.unit != 0 ? &margin.start : &margin.left;
    YTMACEDimension *trailing = margin.end.unit != 0 ? &margin.end : &margin.right;
    if (before > 0.0) *leading = (YTMACEDimension){1, (leading->unit == 1 ? leading->value : 0.0) + before};
    if (after > 0.0) *trailing = (YTMACEDimension){1, (trailing->unit == 1 ? trailing->value : 0.0) + after};
    ((void (*)(id, SEL, YTMACEEdgeInsets))objc_msgSend)(style, setter, margin);
    objc_setAssociatedObject(slot, YTMACEFullscreenGapKey, [NSValue valueWithCGSize:CGSizeMake(before, after)],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

// Puts YouTube's buttons in the saved order and gives ours their gaps. Buttons
// the order doesn't name keep their place after the named ones; ours not named
// go last. The reorder is done after the current layout pass. Returns YES when
// a gap changed.
static BOOL YTMACEOrderFullscreenPill(id pill, NSArray *slots, NSArray<NSString *> *keys) {
    NSArray *children = YTMACEFullscreenChildren(pill);
    NSArray *order = YTMACEPreferenceObject(@"YTMACE.Preference.Fullscreen.Order");
    if (![order isKindOfClass:NSArray.class]) order = @[];
    NSMutableDictionary<NSString *, NSNumber *> *widths = [NSMutableDictionary dictionary];
    for (NSDictionary *group in YTMACEFullscreenGroups) {
        NSString *identifier = group[@"id"];
        if (identifier.length != 0 && [group[@"width"] doubleValue] > 0.0) widths[identifier] = group[@"width"];
    }
    NSMutableArray *sequence = [NSMutableArray array];
    for (id name in order) {
        if (![name isKindOfClass:NSString.class]) continue;
        id item = widths[name] != nil ? name : nil;
        if (item == nil && slots.count == keys.count) {
            NSUInteger index = [keys indexOfObject:name];
            if (index != NSNotFound) item = slots[index];
        }
        if (item != nil && ![sequence containsObject:item]) [sequence addObject:item];
    }
    // YouTube buttons the saved order doesn't name (e.g. live chat replay) go just before ⋯,
    // which YouTube always keeps last, instead of after it.
    NSUInteger overflowIndex = slots.count == keys.count ? [keys indexOfObject:@"Overflow"] : NSNotFound;
    id overflowSlot = overflowIndex != NSNotFound ? slots[overflowIndex] : nil;
    for (id slot in slots) {
        if ([sequence containsObject:slot]) continue;
        NSUInteger at = overflowSlot != nil ? [sequence indexOfObject:overflowSlot] : NSNotFound;
        if (at != NSNotFound) [sequence insertObject:slot atIndex:at];
        else [sequence addObject:slot];
    }
    for (NSDictionary *group in YTMACEFullscreenGroups) {
        NSString *identifier = group[@"id"];
        if (widths[identifier] != nil && ![sequence containsObject:identifier]) [sequence addObject:identifier];
    }
    // Our groups run up to the next YouTube button, or after the last one.
    NSMutableDictionary<NSString *, NSDictionary *> *anchors = [NSMutableDictionary dictionary];
    NSMapTable *before = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray *sorted = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *pending = [NSMutableArray array];
    CGFloat run = 0.0;
    for (id item in sequence) {
        if ([item isKindOfClass:NSString.class]) {
            [pending addObject:@{@"id": item, @"offset": @(run)}];
            run += widths[item].doubleValue;
            continue;
        }
        for (NSDictionary *entry in pending) {
            anchors[entry[@"id"]] = @{@"slot": item, @"offset": entry[@"offset"], @"width": widths[entry[@"id"]],
                                      @"gap": @(run), @"after": @NO};
        }
        if (run > 0.0) [before setObject:@(run) forKey:item];
        [pending removeAllObjects];
        run = 0.0;
        [sorted addObject:item];
    }
    id last = sorted.lastObject;
    if (last != nil) {
        for (NSDictionary *entry in pending) {
            anchors[entry[@"id"]] = @{@"slot": last, @"offset": entry[@"offset"], @"width": widths[entry[@"id"]],
                                      @"gap": @(run), @"after": @YES};
        }
    }
    BOOL changed = NO;
    for (id slot in slots) {
        changed |= YTMACESetSlotGap(slot, [[before objectForKey:slot] doubleValue],
                                    slot == last && pending.count != 0 ? run : 0.0);
    }
    YTMACEFullscreenAnchors = anchors;

    // Everything else (the glass) keeps its side of the buttons.
    NSMutableArray *leading = [NSMutableArray array];
    NSMutableArray *trailing = [NSMutableArray array];
    BOOL seen = NO;
    for (id child in children) {
        if ([slots containsObject:child]) seen = YES;
        else [seen ? trailing : leading addObject:child];
    }
    NSMutableArray *next = [leading mutableCopy];
    [next addObjectsFromArray:sorted];
    [next addObjectsFromArray:trailing];
    if ([next isEqualToArray:children]) return changed;
    __weak id weakPill = pill;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongPill = weakPill;
        if (![YTMACEFullscreenChildren(strongPill) isEqualToArray:children]) return;
        SEL set = NSSelectorFromString(@"setYogaChildren:");
        if (![strongPill respondsToSelector:set]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(strongPill, set, next);
        } @catch (NSException *exception) {
            YTMACEDebugLog(@"fsbar", @"reorder threw %@", exception.reason);
            return;
        }
        YTMACEFullscreenRelayout(strongPill);
    });
    return changed;
}

static void YTMACEApplyFullscreenBar(UIView *bar) {
    id root = nil;
    for (UIView *subview in bar.subviews) {
        root = YTMACEFullscreenGet(subview, @"keepalive_node");
        if (root != nil) break;
    }
    // Step through single-child wrappers to the row of groups.
    NSArray *groups = YTMACEFullscreenChildren(root);
    for (NSUInteger step = 0; groups.count == 1 && step < 3; step++) {
        groups = YTMACEFullscreenChildren(groups.firstObject);
    }
    id pill = nil;
    for (id group in groups) {
        if (YTMACEFullscreenIsPill(group)) pill = group;
    }
    if (pill == nil) return;
    BOOL changed = NO;
    BOOL hideMore = YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.MoreVideosHidden");
    for (id group in groups) {
        if (group == pill || YTMACEFullscreenChildren(group).count == 0) continue;
        changed |= YTMACEFullscreenCollapse(group, hideMore);
    }
    NSMutableArray *buttons = [NSMutableArray array];
    NSMutableArray *slots = [NSMutableArray array];
    for (id slot in YTMACEFullscreenChildren(pill)) {
        id button = YTMACEFullscreenButton(slot);
        if (button == nil) continue;
        [buttons addObject:button];
        [slots addObject:slot];
    }
    // Comments, Ask and ⋯ share an id; in YouTube's order Comments follows
    // dislike and ⋯ is last. Each button is named the first time it's seen,
    // before any reordering, and keeps that name.
    NSUInteger last = NSNotFound;
    for (NSUInteger index = 0; index < buttons.count; index++) {
        if ([YTMACEFullscreenID(buttons[index]) isEqualToString:@"id.elements.button"]) last = index;
    }
    // When the response's bar was read, the shared-id buttons are named in
    // the order it listed them; that also works when Dislike isn't there.
    NSMutableArray<NSString *> *elementNames = [NSMutableArray array];
    for (NSString *name in YTMACEFullscreenBarNames() ?: @[]) {
        if (![@[@"Like", @"Dislike", @"Save", @"Share", @"LiveChat"] containsObject:name]) {
            [elementNames addObject:[name isEqualToString:@"?"] ? @"" : name];
        }
    }
    NSUInteger elementCount = 0;
    for (id button in buttons) {
        if ([YTMACEFullscreenID(button) isEqualToString:@"id.elements.button"]) elementCount++;
    }
    if (elementNames.count != elementCount) [elementNames removeAllObjects];
    NSUInteger elementIndex = 0;
    BOOL afterDislike = NO;
    NSUInteger shown = 0;
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSUInteger index = 0; index < buttons.count; index++) {
        id button = buttons[index];
        NSString *identifier = YTMACEFullscreenID(button);
        NSString *key = objc_getAssociatedObject(button, YTMACEFullscreenNameKey);
        if (key == nil) {
            if ([identifier isEqualToString:@"id.video.like.button"]) key = @"Like";
            else if ([identifier isEqualToString:@"id.video.dislike.button"]) key = @"Dislike";
            else if ([identifier isEqualToString:@"id.video.add_to.button"]) key = @"Save";
            else if ([identifier isEqualToString:@"id.video.share.button"]) key = @"Share";
            else if ([identifier isEqualToString:@"id.player.chat.toggle.button"]) key = @"LiveChat";
            else if ([identifier isEqualToString:@"id.elements.button"]) {
                key = elementIndex < elementNames.count ? elementNames[elementIndex]
                    : (afterDislike ? @"Comments" : (index == last ? @"Overflow" : @"Ask"));
            }
            if (key != nil) objc_setAssociatedObject(button, YTMACEFullscreenNameKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        if ([identifier isEqualToString:@"id.elements.button"]) elementIndex++;
        [keys addObject:key ?: @""];
        afterDislike = [identifier isEqualToString:@"id.video.dislike.button"];
        BOOL hide = key != nil && YTMACEFeatureEnabled(
            [NSString stringWithFormat:@"YTMACE.Preference.Fullscreen.%@Hidden", key]);
        changed |= YTMACEFullscreenCollapse(button, hide);
        if (slots[index] != button) changed |= YTMACEFullscreenCollapse(slots[index], hide);
        if (!hide) shown++;
    }
    // Nothing left in the pill: hide its glass too, unless YTMACE's buttons use it.
    changed |= YTMACEFullscreenCollapse(pill, buttons.count != 0 && shown == 0 && YTMACEFullscreenGroups.count == 0);
    YTMACEFullscreenLivePill = pill;
    changed |= YTMACEOrderFullscreenPill(pill, slots, keys);
    if (changed) YTMACEFullscreenRelayout(root);
}

static void YTMACEFullscreenActionsLayout(UIView *receiver, SEL selector) {
    if (OriginalFullscreenActionsLayout != NULL) {
        ((void (*)(id, SEL))OriginalFullscreenActionsLayout)(receiver, selector);
    }
    YTMACEApplyHidden(receiver, YTMACEFullscreenActionsKey);
    if (!receiver.hidden) {
        YTMACEApplyFullscreenBar(receiver);
        YTMACEFullscreenBarDidLayout(receiver);
    }
}

static void YTMACEFullscreenEngagementLayout(UIView *receiver, SEL selector) {
    if (OriginalFullscreenEngagementLayout != NULL) {
        ((void (*)(id, SEL))OriginalFullscreenEngagementLayout)(receiver, selector);
    }
    YTMACEApplyHidden(receiver, YTMACEFullscreenActionsKey);
}

static CGFloat YTMACEFullscreenActionBarHeight(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEFullscreenActionsKey)) return 0.0;
    return ((CGFloat (*)(id, SEL))OriginalFullscreenActionBarHeight)(
        receiver, selector);
}

static CGSize YTMACEFullscreenActionsSizeThatFits(id receiver, SEL selector,
                                                   CGSize size) {
    CGSize fitted = ((CGSize (*)(id, SEL, CGSize))
        OriginalFullscreenActionsSizeThatFits)(receiver, selector, size);
    if (!YTMACEFeatureEnabled(YTMACEFullscreenActionsKey)) return fitted;
    return CGSizeMake(fitted.width, YTMACEFullscreenActionsReservedHeight);
}

static IMP OriginalCreatePanelNavigation;

// Products panels ("PAproduct_list") can open on their own when a video
// loads (the landscape and iPad sidebar). With Remove Products on, the
// panel isn't created.
static BOOL YTMACEIsProductsPanelCommand(id command) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden")) return NO;
    NSString *text = [command description];
    return [text containsString:@"PAproduct_list"] || [text containsString:@"shopping_panel"];
}

static id YTMACECreatePanelNavigation(id self, SEL _cmd, id command, id parent, id delegate) {
    if (YTMACEIsProductsPanelCommand(command)) {
        YTMACEDebugLog(@"products", @"blocked products panel");
        return nil;
    }
    return ((id (*)(id, SEL, id, id, id))OriginalCreatePanelNavigation)(self, _cmd, command, parent, delegate);
}

void YTMACEInstallOverlayVisibilityHooks(void) {
    YTMACEInstallInstanceHook(@"YTEngagementPanelViewControllerManager",
                              @"createNavigationControllerWithRootShowCommand:parentResponder:delegate:",
                              (IMP)YTMACECreatePanelNavigation, &OriginalCreatePanelNavigation);
    YTMACEInstallInstanceHook(@"ELMTextNode", @"__setNodeController:",
                              (IMP)YTMACETextNodeSetNodeController,
                              &OriginalTextNodeSetNodeController);
    YTMACEInstallInstanceHook(@"YTFullscreenActionsView", @"layoutSubviews",
                              (IMP)YTMACEFullscreenActionsLayout,
                              &OriginalFullscreenActionsLayout);
    YTMACEInstallInstanceHook(@"YTFullscreenEngagementActionBarView",
                              @"layoutSubviews",
                              (IMP)YTMACEFullscreenEngagementLayout,
                              &OriginalFullscreenEngagementLayout);
    YTMACEInstallInstanceHook(@"YTFullscreenEngagementActionBarView",
                              @"actionBarHeight",
                              (IMP)YTMACEFullscreenActionBarHeight,
                              &OriginalFullscreenActionBarHeight);
    YTMACEInstallInstanceHook(@"YTFullscreenActionsView",
                              @"sizeThatFits:",
                              (IMP)YTMACEFullscreenActionsSizeThatFits,
                              &OriginalFullscreenActionsSizeThatFits);
    YTMACERegisterOverlayConfigurator(@"visibility", ^(UIView *overlay,
                                                        UIStackView *stack) {
        for (UIView *subview in overlay.subviews) {
            if (subview != stack) {
                YTMACEApplyOverlayTree(subview);
            }
        }
        YTMACEApplyOverlaySelectors(overlay);
        YTMACEApplyProductVisibility(overlay);
        YTMACEApplyPreviousNextVisibility(
            overlay,
            YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PreviousNextHidden"));
    });
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"layoutSubviews",
                              (IMP)YTMACEVideoOverlayLayout,
                              &OriginalVideoOverlayLayout);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerOverlayProvider:didUpdateContentForPlayerOverlay:",
                              (IMP)YTMACEDidUpdatePlayerOverlayContent,
                              &OriginalDidUpdatePlayerOverlayContent);
    YTMACEInstallInstanceHook(@"YTIPlayerOverlayRenderer",
                              @"hasProductsInVideoOverlayRenderer",
                              (IMP)YTMACEHasProductsInVideoOverlay,
                              &OriginalHasProductsInVideoOverlay);
    YTMACEInstallInstanceHook(@"YTIPlayerOverlayRenderer",
                              @"productsInVideoOverlayRenderer",
                              (IMP)YTMACEProductsInVideoOverlay,
                              &OriginalProductsInVideoOverlay);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"didAddSubview:",
                              (IMP)YTMACEProductPillDidAddSubviewHook,
                              &OriginalProductPillOverlayDidAddSubview);
    YTMACEInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"didAddSubview:",
                              (IMP)YTMACEProductPillDidAddSubviewHook,
                              &OriginalProductPillControlsDidAddSubview);
    YTMACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"playerOverlayProvider:didInsertPlayerOverlay:",
                              (IMP)YTMACETimelyShelfDidInsert,
                              &OriginalTimelyShelfDidInsert);
    YTMACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"playerOverlayProvider:didUpdateContentForPlayerOverlay:",
                              (IMP)YTMACETimelyShelfDidUpdate,
                              &OriginalTimelyShelfDidUpdate);
    YTMACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"updateTimelyShelfOverlay:",
                              (IMP)YTMACEUpdateTimelyShelfOverlay,
                              &OriginalUpdateTimelyShelfOverlay);
    YTMACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"updateTimelyShelfState:",
                              (IMP)YTMACEUpdateTimelyShelfStateWith,
                              &OriginalUpdateTimelyShelfStateWith);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"setTimelyShelfFrame:fromOverlayBounds:",
                              (IMP)YTMACETimelyShelfFrame,
                              &OriginalTimelyShelfFrame);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"timelyShelfHeight",
                              (IMP)YTMACETimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightVC);
    YTMACEInstallInstanceHook(@"YTPlayerBarController",
                              @"timelyShelfHeight",
                              (IMP)YTMACETimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightBar);
    YTMACEInstallInstanceHook(@"YTPlayerBarLayoutInput",
                              @"timelyShelfHeight",
                              (IMP)YTMACETimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightInput);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"shouldHidePreviousButton",
                              (IMP)YTMACEShouldHidePreviousButton,
                              &OriginalShouldHidePreviousButton);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"shouldHideNextButton",
                              (IMP)YTMACEShouldHideNextButton,
                              &OriginalShouldHideNextButton);
    YTMACEInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"setPreviousButtonEnabled:",
                              (IMP)YTMACESetPreviousButtonEnabled,
                              &OriginalSetPreviousButtonEnabled);
    YTMACEInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"setNextButtonEnabled:",
                              (IMP)YTMACESetNextButtonEnabled,
                              &OriginalSetNextButtonEnabled);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerBarControllerShouldShowPlayerBarView:",
                              (IMP)YTMACEPlayerBarShouldShow,
                              &OriginalPlayerBarShouldShow);
    YTMACEInstallInstanceHook(@"YTAutonavEndscreenController",
                              @"showEndscreen",
                              (IMP)YTMACEAutonavShowEndscreen,
                              &OriginalAutonavShowEndscreen);
    YTMACEInstallInstanceHook(@"ELMImageNode",
                              @"controllerDidApplyProperties",
                              (IMP)YTMACEWatermarkNodeApply,
                              &OriginalWatermarkNodeApply);
}
