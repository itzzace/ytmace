#import "OpenLink.h"
#import "NavigationVisibility.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>

static IMP OriginalHeaderLogoLayout;
static IMP OriginalLogoViewLayout;
static IMP OriginalHeaderLogoSetHidden;
static IMP OriginalLogoViewSetHidden;
static IMP OriginalYTImageSetHidden;
static IMP OriginalQTMButtonLayout;
static IMP OriginalQTMButtonSetHidden;
static IMP OriginalQTMButtonSetIdentifier;
static IMP OriginalQTMButtonDidMoveToWindow;
static IMP OriginalQTMButtonSetTint;
static IMP OriginalQTMButtonSetImage;
static IMP OriginalNavigationImageSetTint;
static IMP OriginalNavigationImageSetImage;
static IMP OriginalYTImageViewLayout;
static IMP OriginalMainWindowTraitChanged;
static IMP OriginalRightNavigationTraitChanged;
static NSMutableDictionary<NSString *, NSValue *> *YTMACENavigationOriginals;
static const void *YTMACENavigationHiddenAssociation = &YTMACENavigationHiddenAssociation;
static BOOL YTMACENavigationObserverInstalled;
static NSHashTable<UIView *> *YTMACENavigationOwners;
static UIUserInterfaceStyle YTMACENavigationStyle = UIUserInterfaceStyleUnspecified;

static void YTMACEApplyNavigationWindows(void);
static void YTMACEApplyNavigationSelectors(id owner);
static BOOL YTMACEInsideRightNavigation(UIView *view);
static BOOL YTMACEIsNavigationIcon(UIView *view);

static NSValue *YTMACENavigationIMPValue(IMP implementation) {
    return [NSValue value:&implementation withObjCType:@encode(IMP)];
}

static IMP YTMACENavigationIMP(NSValue *value) {
    IMP implementation = NULL;
    [value getValue:&implementation];
    return implementation;
}

static NSString *YTMACENavigationHookKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(cls), NSStringFromSelector(selector)];
}

static IMP YTMACENavigationOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        NSValue *value = YTMACENavigationOriginals[
            YTMACENavigationHookKey(cls, selector)
        ];
        if (value != nil) return YTMACENavigationIMP(value);
    }
    return NULL;
}

static void YTMACESetNavigationHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityLabel hasPrefix:@"YTMACE"] ||
        [view.accessibilityIdentifier hasPrefix:@"YTMACE"]) {
        return;
    }
    NSNumber *baseline = objc_getAssociatedObject(
        view,
        YTMACENavigationHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     YTMACENavigationHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 YTMACENavigationHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL YTMACEIsMessagesToken(NSString *token) {
    return [token containsString:@"id.connections.inbox.button"] ||
        [token containsString:@"connectionsinboxbutton"] ||
        [token containsString:@"connections_inbox"] ||
        [token containsString:@"messages_inbox"] ||
        [token containsString:@"messagebutton"] ||
        [token containsString:@"messages button"] ||
        [token containsString:@"chatbutton"] ||
        [token containsString:@"inboxbutton"];
}

static id YTMACENavigationButton(id receiver, SEL selector) {
    IMP original = YTMACENavigationOriginal(receiver, selector);
    id value = original == NULL
        ? nil
        : ((id (*)(id, SEL))original)(receiver, selector);
    if ([value isKindOfClass:UIView.class]) {
        NSString *selectorName = NSStringFromSelector(selector).lowercaseString;
        BOOL messages = YTMACEIsMessagesToken(selectorName) ||
            [selectorName isEqualToString:@"connectionsbutton"] ||
            [selectorName isEqualToString:@"messagesbutton"] ||
            [selectorName isEqualToString:@"messagebutton"] ||
            [selectorName isEqualToString:@"chatbutton"] ||
            [selectorName isEqualToString:@"inboxbutton"];
        YTMACESetNavigationHidden(
            value,
            YTMACEFeatureEnabled(messages
                ? @"YTMACE.Preference.Navigation.MessagesHidden"
                : @"YTMACE.Preference.Navigation.NotificationsHidden")
        );
    }
    return value;
}

static void YTMACEInstallNavigationMethodHooks(void) {
    if (YTMACENavigationOriginals == nil) {
        YTMACENavigationOriginals = [NSMutableDictionary dictionary];
    }
    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *cacheKey =
        [@"YTMACENavigationHookTargets." stringByAppendingString:version];
    NSDictionary<NSString *, NSValue *> *replacements = @{
        @"notificationButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton),
        @"newNotificationButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton),
        @"connectionsButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton),
        @"messagesButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton),
        @"messageButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton),
        @"chatButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton),
        @"inboxButton":
            YTMACENavigationIMPValue((IMP)YTMACENavigationButton)
    };
    void (^applyTargets)(NSArray<NSString *> *) =
        ^(NSArray<NSString *> *targets) {
            for (NSString *target in targets) {
                NSArray<NSString *> *parts =
                    [target componentsSeparatedByString:@"|"];
                if (parts.count != 2) continue;
                Class cls = NSClassFromString(parts[0]);
                SEL selector = NSSelectorFromString(parts[1]);
                Method method = class_getInstanceMethod(cls, selector);
                NSValue *replacement = replacements[parts[1]];
                if (method == NULL || replacement == nil) continue;
                IMP hook = YTMACENavigationIMP(replacement);
                IMP original = method_getImplementation(method);
                if (original == hook) continue;
                YTMACENavigationOriginals[
                    YTMACENavigationHookKey(cls, selector)
                ] = YTMACENavigationIMPValue(original);
                method_setImplementation(method, hook);
            }
        };
    applyTargets([NSUserDefaults.standardUserDefaults arrayForKey:cacheKey]);
}

static void YTMACEDiscoverNavigationMethodHooks(void) {
    NSSet<NSString *> *selectors = [NSSet setWithArray:@[
        @"notificationButton",
        @"newNotificationButton",
        @"connectionsButton",
        @"messagesButton",
        @"messageButton",
        @"chatButton",
        @"inboxButton"
    ]];
    NSMutableOrderedSet<NSString *> *targets = [NSMutableOrderedSet orderedSet];
    for (NSString *scanName in YTMACEAppClassNames()) {
        Class cls = NSClassFromString(scanName);
        if (cls == Nil) continue;
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0; methodIndex < methodCount; methodIndex++) {
            Method method = methods[methodIndex];
            SEL selector = method_getName(method);
            NSString *selectorName = NSStringFromSelector(selector);
            if (![selectors containsObject:selectorName]) continue;
            [targets addObject:[NSString stringWithFormat:@"%@|%@",
                NSStringFromClass(cls), selectorName]];
        }
        free(methods);
    }

    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *cacheKey =
        [@"YTMACENavigationHookTargets." stringByAppendingString:version];
    NSArray<NSString *> *result = targets.array;
    [NSUserDefaults.standardUserDefaults setObject:result forKey:cacheKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        YTMACEInstallNavigationMethodHooks();
        YTMACEApplyNavigationWindows();
    });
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

static BOOL YTMACENavigationShouldHide(UIView *view) {
    if (!YTMACEIsNavigationIcon(view)) return NO;
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@",
                        NSStringFromClass(view.class),
                        view.accessibilityIdentifier ?: @"",
                        view.accessibilityLabel ?: @""] lowercaseString];
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.AccountHidden") &&
        ([token containsString:@"account"] ||
         [token containsString:@"avatar"] ||
         [token containsString:@"profile"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.SearchHidden") &&
        [token containsString:@"search"]) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.CastHidden") &&
        ([token containsString:@"cast"] ||
         [token containsString:@"airplay"] ||
         [token containsString:@"routebutton"] ||
         YTMACEMatchesAncestorButton(view, @"MDXButton"))) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.NotificationsHidden") &&
        ([token containsString:@"notification"] ||
         [token containsString:@"bell"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.MessagesHidden") &&
        YTMACEInsideRightNavigation(view) && YTMACEIsMessagesToken(token)) {
        return YES;
    }
    return NO;
}

static BOOL YTMACEIsNavigationIcon(UIView *view) {
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@",
                        NSStringFromClass(view.class),
                        view.accessibilityIdentifier ?: @"",
                        view.accessibilityLabel ?: @""] lowercaseString];
    if ([token containsString:@"account"] ||
        [token containsString:@"avatar"] ||
        [token containsString:@"profile"] ||
        [token containsString:@"logo"]) return NO;
    if ([token containsString:@"notification"] ||
        [token containsString:@"bell"] ||
        [token containsString:@"search"] ||
        [token containsString:@"cast"] ||
        [token containsString:@"airplay"] ||
        [token containsString:@"routebutton"] ||
        (YTMACEInsideRightNavigation(view) && YTMACEIsMessagesToken(token))) {
        return YES;
    }
    if (![view isKindOfClass:UIButton.class] &&
        ![view isKindOfClass:UIImageView.class]) return NO;
    for (UIView *ancestor = view.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        NSString *name = NSStringFromClass(ancestor.class).lowercaseString;
        if ([name containsString:@"rightnavigation"] ||
            [name containsString:@"headernavigation"] ||
            [name containsString:@"topbar"]) return YES;
    }
    return NO;
}

static UIColor *YTMACENavigationForeground(UIView *view) {
    if (YTMACEInsideRightNavigation(view)) {
        UIUserInterfaceStyle style = YTMACENavigationStyle;
        if (style == UIUserInterfaceStyleUnspecified) {
            style = view.window.traitCollection.userInterfaceStyle;
        }
        if (style == UIUserInterfaceStyleUnspecified) {
            style = view.traitCollection.userInterfaceStyle;
        }
        return style == UIUserInterfaceStyleDark
            ? UIColor.whiteColor : UIColor.blackColor;
    }
    for (UIView *current = view.superview; current != nil;
         current = current.superview) {
        UIColor *resolved = [current.backgroundColor
            resolvedColorWithTraitCollection:view.traitCollection];
        CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
        if ([resolved getRed:&red green:&green blue:&blue alpha:&alpha] &&
            alpha > 0.5) {
            CGFloat luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722;
            return luminance < 0.5 ? UIColor.whiteColor : UIColor.blackColor;
        }
    }
    return view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
        ? UIColor.whiteColor : UIColor.blackColor;
}

static BOOL YTMACEInsideRightNavigation(UIView *view) {
    for (UIView *current = view; current != nil; current = current.superview) {
        if ([NSStringFromClass(current.class)
                isEqualToString:@"YTRightNavigationButtons"]) return YES;
    }
    return NO;
}

static void YTMACEApplyNavigationTint(UIView *view, UIColor *color) {
    view.tintColor = color;
    if ([view isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)view;
        for (NSNumber *stateValue in @[@(UIControlStateNormal),
                                        @(UIControlStateHighlighted),
                                        @(UIControlStateSelected)]) {
            UIControlState state = (UIControlState)stateValue.unsignedIntegerValue;
            UIImage *image = [button imageForState:state];
            if (image != nil) {
                [button setImage:[image imageWithRenderingMode:
                    UIImageRenderingModeAlwaysTemplate] forState:state];
            }
        }
    } else if ([view isKindOfClass:UIImageView.class]) {
        UIImageView *imageView = (UIImageView *)view;
        if (imageView.image != nil) {
            imageView.image = [imageView.image imageWithRenderingMode:
                UIImageRenderingModeAlwaysTemplate];
        }
    }
    for (UIView *subview in view.subviews) {
        YTMACEApplyNavigationTint(subview, color);
    }
}

static void YTMACEApplyNavigationTree(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTRightNavigationButtons"]) {
        YTMACEApplyNavigationSelectors(view);
    }
    YTMACESetNavigationHidden(view, YTMACENavigationShouldHide(view));
    if (YTMACEFeatureEnabled(YTMACEOLEDKey) &&
        YTMACEIsNavigationIcon(view)) {
        YTMACEApplyNavigationTint(view, YTMACENavigationForeground(view));
    }
    for (UIView *subview in view.subviews) {
        YTMACEApplyNavigationTree(subview);
    }
}

void YTMACERefreshNavigationAppearance(void) {
    if (!YTMACEFeatureEnabled(YTMACEOLEDKey)) return;
    YTMACEApplyNavigationWindows();
    for (UIView *owner in YTMACENavigationOwners.allObjects) {
        YTMACEApplyNavigationSelectors(owner);
    }
}

static void YTMACEApplyNavigationWindows(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden) YTMACEApplyNavigationTree(window);
        }
    }
}

static UIView *YTMACENavigationValue(id owner, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if ([owner respondsToSelector:selector]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(owner, selector);
        if ([value isKindOfClass:UIView.class]) return value;
    }
    @try {
        id value = [owner valueForKey:name];
        return [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void YTMACEApplyNavigationSelectors(id owner) {
    NSDictionary<NSString *, NSArray<NSString *> *> *groups = @{
        @"YTMACE.Preference.Navigation.NotificationsHidden": @[
            @"notificationButton", @"newNotificationButton",
            @"notificationBellButton", @"notificationBellView"
        ],
        @"YTMACE.Preference.Navigation.MessagesHidden": @[
            @"connectionsButton", @"messagesButton", @"messageButton",
            @"chatButton", @"inboxButton"
        ],
        @"YTMACE.Preference.Navigation.SearchHidden": @[@"searchButton"],
        @"YTMACE.Preference.Navigation.CastHidden": @[@"castButton", @"MDXButton"],
        @"YTMACE.Preference.Navigation.AccountHidden": @[@"accountButton", @"avatarButton"]
    };
    for (NSString *key in groups) {
        BOOL hidden = YTMACEFeatureEnabled(key);
        for (NSString *name in groups[key]) {
            UIView *target = YTMACENavigationValue(owner, name);
            YTMACESetNavigationHidden(target, hidden);
            if (target != nil && !hidden &&
                YTMACEFeatureEnabled(YTMACEOLEDKey)) {
                YTMACEApplyNavigationTint(
                    target, YTMACENavigationForeground(target));
            }
        }
    }
}

void YTMACEApplyRightNavigationVisibility(UIView *view) {
    if (YTMACENavigationOwners == nil) {
        YTMACENavigationOwners = [NSHashTable weakObjectsHashTable];
    }
    [YTMACENavigationOwners addObject:view];
    YTMACEApplyNavigationSelectors(view);
    YTMACEAttachOpenLink(YTMACENavigationValue(view, @"searchButton"));
    YTMACEApplyNavigationTree(view);
}

static void YTMACEHeaderLogoLayout(UIView *receiver, SEL selector) {
    if (OriginalHeaderLogoLayout != NULL) {
        ((void (*)(id, SEL))OriginalHeaderLogoLayout)(receiver, selector);
    }
    YTMACESetNavigationHidden(
        receiver,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.LogoHidden")
    );
}

static void YTMACELogoViewLayout(UIView *receiver, SEL selector) {
    if (OriginalLogoViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalLogoViewLayout)(receiver, selector);
    }
    YTMACESetNavigationHidden(
        receiver,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.LogoHidden")
    );
}

static void YTMACEHeaderLogoSetHidden(UIView *receiver,
                                      SEL selector,
                                      BOOL hidden) {
    if (hidden || !YTMACEFeatureEnabled(
            @"YTMACE.Preference.Navigation.LogoHidden")) {
        if (OriginalHeaderLogoSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalHeaderLogoSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalHeaderLogoSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalHeaderLogoSetHidden)(
            receiver, selector, YES);
    }
}

static void YTMACELogoViewSetHidden(UIView *receiver,
                                    SEL selector,
                                    BOOL hidden) {
    if (hidden || !YTMACEFeatureEnabled(
            @"YTMACE.Preference.Navigation.LogoHidden")) {
        if (OriginalLogoViewSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalLogoViewSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalLogoViewSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalLogoViewSetHidden)(
            receiver, selector, YES);
    }
}

static void YTMACEYTImageSetHidden(UIView *receiver,
                                   SEL selector,
                                   BOOL hidden) {
    NSString *label = receiver.accessibilityLabel;
    if (hidden ||
        (![receiver.accessibilityIdentifier isEqualToString:@"id.youtube.logo"] &&
         !(label.length != 0 &&
           [label caseInsensitiveCompare:@"YouTube"] == NSOrderedSame)) ||
        !YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.LogoHidden")) {
        if (OriginalYTImageSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalYTImageSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalYTImageSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalYTImageSetHidden)(
            receiver, selector, YES);
    }
}

// The setting that hides this top bar button, if any. Ids first, since
// labels change with the app language.
static NSString *YTMACEQTMButtonHideKey(UIView *receiver) {
    NSString *identifier = receiver.accessibilityIdentifier.lowercaseString;
    NSString *label = receiver.accessibilityLabel.lowercaseString;
    if ([identifier isEqualToString:@"id.connections.inbox.button"] ||
        [label isEqualToString:@"messages"] ||
        [label isEqualToString:@"message"] ||
        [label isEqualToString:@"chat"] ||
        [label isEqualToString:@"inbox"]) {
        return @"YTMACE.Preference.Navigation.MessagesHidden";
    }
    if ([identifier isEqualToString:@"id.ui.navigation.search.button"] ||
        [label isEqualToString:@"search"]) {
        return @"YTMACE.Preference.Navigation.SearchHidden";
    }
    if ([label isEqualToString:@"notifications"] ||
        [label isEqualToString:@"notification"]) {
        return @"YTMACE.Preference.Navigation.NotificationsHidden";
    }
    return nil;
}

static void YTMACEQTMButtonLayout(UIView *receiver, SEL selector) {
    if (OriginalQTMButtonLayout != NULL) {
        ((void (*)(id, SEL))OriginalQTMButtonLayout)(receiver, selector);
    }
    NSString *key = YTMACEQTMButtonHideKey(receiver);
    if (key != nil) YTMACESetNavigationHidden(receiver, YTMACEFeatureEnabled(key));
    if (YTMACEFeatureEnabled(YTMACEOLEDKey) &&
        YTMACEIsNavigationIcon(receiver)) {
        YTMACEApplyNavigationTint(receiver,
                                  YTMACENavigationForeground(receiver));
    }
}

// Some tabs (You) show their top bar buttons again after layout, so keep
// hidden buttons hidden here too.
static void YTMACEQTMButtonSetHidden(UIView *receiver, SEL selector, BOOL hidden) {
    if (!hidden) {
        NSString *key = YTMACEQTMButtonHideKey(receiver);
        if (key != nil && YTMACEFeatureEnabled(key) &&
            YTMACEInsideRightNavigation(receiver)) hidden = YES;
    }
    ((void (*)(id, SEL, BOOL))OriginalQTMButtonSetHidden)(receiver, selector, hidden);
}

// YouTube sets the id after the button is laid out, so check again then.
static void YTMACEQTMButtonSetIdentifier(UIView *receiver, SEL selector, NSString *value) {
    ((void (*)(id, SEL, id))OriginalQTMButtonSetIdentifier)(receiver, selector, value);
    NSString *key = YTMACEQTMButtonHideKey(receiver);
    if (key != nil && YTMACEFeatureEnabled(key) && YTMACEInsideRightNavigation(receiver)) {
        YTMACESetNavigationHidden(receiver, YES);
    }
}

static void YTMACEQTMButtonDidMoveToWindow(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalQTMButtonDidMoveToWindow)(receiver, selector);
    if (receiver.window == nil) return;
    NSString *key = YTMACEQTMButtonHideKey(receiver);
    if (key != nil && YTMACEFeatureEnabled(key) && YTMACEInsideRightNavigation(receiver)) {
        YTMACESetNavigationHidden(receiver, YES);
    }
}

static void YTMACEQTMButtonSetTint(UIView *receiver,
                                   SEL selector,
                                   UIColor *color) {
    if (YTMACEFeatureEnabled(YTMACEOLEDKey) &&
        YTMACEInsideRightNavigation(receiver)) {
        color = YTMACENavigationForeground(receiver);
    }
    if (OriginalQTMButtonSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalQTMButtonSetTint)(
            receiver, selector, color);
    }
}

static void YTMACENavigationImageSetTint(UIView *receiver,
                                         SEL selector,
                                         UIColor *color) {
    if (YTMACEFeatureEnabled(YTMACEOLEDKey) &&
        YTMACEInsideRightNavigation(receiver)) {
        color = YTMACENavigationForeground(receiver);
    }
    if (OriginalNavigationImageSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetTint)(
            receiver, selector, color);
    }
}

static void YTMACEQTMButtonSetImage(UIButton *receiver,
                                    SEL selector,
                                    UIImage *image,
                                    UIControlState state) {
    BOOL styled = YTMACEFeatureEnabled(YTMACEOLEDKey) &&
        YTMACEInsideRightNavigation(receiver);
    if (styled && image != nil) {
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    if (OriginalQTMButtonSetImage != NULL) {
        ((void (*)(id, SEL, id, UIControlState))OriginalQTMButtonSetImage)(
            receiver, selector, image, state);
    }
    if (styled && OriginalQTMButtonSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalQTMButtonSetTint)(
            receiver, @selector(setTintColor:),
            YTMACENavigationForeground(receiver));
    }
}

static void YTMACENavigationImageSetImage(UIImageView *receiver,
                                          SEL selector,
                                          UIImage *image) {
    BOOL styled = YTMACEFeatureEnabled(YTMACEOLEDKey) &&
        YTMACEInsideRightNavigation(receiver);
    if (styled && image != nil) {
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    if (OriginalNavigationImageSetImage != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetImage)(
            receiver, selector, image);
    }
    if (styled && OriginalNavigationImageSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetTint)(
            receiver, @selector(setTintColor:),
            YTMACENavigationForeground(receiver));
    }
}

static void YTMACEMainWindowTraitChanged(UIWindow *receiver,
                                         SEL selector,
                                         UITraitCollection *previous) {
    if (OriginalMainWindowTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalMainWindowTraitChanged)(
            receiver, selector, previous);
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified ||
        style == previous.userInterfaceStyle) return;
    YTMACENavigationStyle = style;
    if (YTMACEFeatureEnabled(YTMACEOLEDKey)) {
        YTMACERefreshNavigationAppearance();
    }
}

static void YTMACERightNavigationTraitChanged(UIView *receiver,
                                              SEL selector,
                                              UITraitCollection *previous) {
    if (OriginalRightNavigationTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalRightNavigationTraitChanged)(
            receiver, selector, previous);
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style != UIUserInterfaceStyleUnspecified) {
        YTMACENavigationStyle = style;
    }
    if (YTMACEFeatureEnabled(YTMACEOLEDKey)) {
        YTMACEApplyRightNavigationVisibility(receiver);
    }
}

static void YTMACEYTImageViewLayout(UIView *receiver, SEL selector) {
    if (OriginalYTImageViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalYTImageViewLayout)(receiver, selector);
    }
    NSString *label = receiver.accessibilityLabel;
    if ([receiver.accessibilityIdentifier isEqualToString:@"id.youtube.logo"] ||
        (label.length != 0 &&
         [label caseInsensitiveCompare:@"YouTube"] == NSOrderedSame)) {
        YTMACESetNavigationHidden(
            receiver,
            YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.LogoHidden")
        );
    }
}

void YTMACEInstallNavigationVisibilityHooks(void) {
    YTMACEInstallNavigationMethodHooks();
    YTMACEInstallInstanceHook(@"YTHeaderLogoView",
                              @"layoutSubviews",
                              (IMP)YTMACEHeaderLogoLayout,
                              &OriginalHeaderLogoLayout);
    YTMACEInstallInstanceHook(@"YTHeaderLogoView",
                              @"setHidden:",
                              (IMP)YTMACEHeaderLogoSetHidden,
                              &OriginalHeaderLogoSetHidden);
    YTMACEInstallInstanceHook(@"YTLogoView",
                              @"layoutSubviews",
                              (IMP)YTMACELogoViewLayout,
                              &OriginalLogoViewLayout);
    YTMACEInstallInstanceHook(@"YTLogoView",
                              @"setHidden:",
                              (IMP)YTMACELogoViewSetHidden,
                              &OriginalLogoViewSetHidden);
    YTMACEInstallInstanceHook(@"YTQTMButton",
                              @"layoutSubviews",
                              (IMP)YTMACEQTMButtonLayout,
                              &OriginalQTMButtonLayout);
    YTMACEInstallInstanceHook(@"YTQTMButton",
                              @"setHidden:",
                              (IMP)YTMACEQTMButtonSetHidden,
                              &OriginalQTMButtonSetHidden);
    YTMACEInstallInstanceHook(@"YTQTMButton",
                              @"setAccessibilityIdentifier:",
                              (IMP)YTMACEQTMButtonSetIdentifier,
                              &OriginalQTMButtonSetIdentifier);
    YTMACEInstallInstanceHook(@"YTQTMButton",
                              @"didMoveToWindow",
                              (IMP)YTMACEQTMButtonDidMoveToWindow,
                              &OriginalQTMButtonDidMoveToWindow);
    YTMACEInstallInstanceHook(@"YTQTMButton",
                              @"setTintColor:",
                              (IMP)YTMACEQTMButtonSetTint,
                              &OriginalQTMButtonSetTint);
    YTMACEInstallInstanceHook(@"YTQTMButton",
                              @"setImage:forState:",
                              (IMP)YTMACEQTMButtonSetImage,
                              &OriginalQTMButtonSetImage);
    YTMACEInstallInstanceHook(@"UIImageView",
                              @"setTintColor:",
                              (IMP)YTMACENavigationImageSetTint,
                              &OriginalNavigationImageSetTint);
    YTMACEInstallInstanceHook(@"UIImageView",
                              @"setImage:",
                              (IMP)YTMACENavigationImageSetImage,
                              &OriginalNavigationImageSetImage);
    YTMACEInstallInstanceHook(@"YTImageView",
                              @"layoutSubviews",
                              (IMP)YTMACEYTImageViewLayout,
                              &OriginalYTImageViewLayout);
    YTMACEInstallInstanceHook(@"YTImageView",
                              @"setHidden:",
                              (IMP)YTMACEYTImageSetHidden,
                              &OriginalYTImageSetHidden);
    YTMACEInstallInstanceHook(@"YTMainWindow",
                              @"traitCollectionDidChange:",
                              (IMP)YTMACEMainWindowTraitChanged,
                              &OriginalMainWindowTraitChanged);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons",
                              @"traitCollectionDidChange:",
                              (IMP)YTMACERightNavigationTraitChanged,
                              &OriginalRightNavigationTraitChanged);
    YTMACEApplyNavigationWindows();
    if (!YTMACENavigationObserverInstalled) {
        YTMACENavigationObserverInstalled = YES;
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *notification) {
                NSString *version = NSBundle.mainBundle
                    .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
                NSString *cacheKey = [@"YTMACENavigationHookTargets."
                    stringByAppendingString:version];
                if ([NSUserDefaults.standardUserDefaults
                        arrayForKey:cacheKey].count == 0) {
                    static dispatch_once_t discoveryToken;
                    dispatch_once(&discoveryToken, ^{
                        dispatch_async(
                            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                                YTMACEDiscoverNavigationMethodHooks();
                            }
                        );
                    });
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        YTMACEApplyNavigationWindows();
                    });
            }];
    }
}
