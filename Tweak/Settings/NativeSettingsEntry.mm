#import "YTMACESettingsPages.h"
#import "YTMACESettingsSearch.h"
#import "../Runtime/Localization.h"
#import "YTMACERootOptionsController.h"
#import "YTMACEDownloadsController.h"
#import "../Runtime/Hooking.h"
#import "../UI/Assets.h"
#import "../YTMACE.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const NSUInteger YTMACENativeSettingsCategory = 0x796b6361;
static const NSUInteger YTMACENativeSettingsGroup = 0x796b6163;
static NSString *const YTMACEInertIdentifier = @"YTMACEInertItem";
static const NSInteger YTMACESearchFieldTag = 0x5954534B;
static const void *YTMACEDeveloperHoldKey = &YTMACEDeveloperHoldKey;
static const void *YTMACESettingIconImageKey = &YTMACESettingIconImageKey;
static IMP OriginalSettingsCategoryOrder;
static IMP OriginalUpdateSettingsSection;
static IMP OriginalOrderedSettingsGroups;
static IMP OriginalSettingsGroupTitle;
static IMP OriginalOrderedGroupCategories;
static IMP OriginalSettingsCellLayout;

typedef UIViewController * _Nonnull (^YTMACENativeBuilder)(void);

static NSArray<NSDictionary *> *YTMACENativeLayout(void) {
    NSMutableArray *layout = [NSMutableArray arrayWithArray:@[
        @{@"kind": @"search"},
        @{@"kind": @"row", @"title": @"Downloads & Library"}
    ]];
    for (NSDictionary *section in YTMACESettingsMenu()) {
        [layout addObject:@{@"kind": @"header", @"title": section[@"header"]}];
        for (NSDictionary *row in section[@"rows"]) {
            [layout addObject:@{@"kind": @"row", @"title": row[@"title"], @"id": row[@"id"]}];
        }
    }
    [layout addObjectsFromArray:@[
        @{@"kind": @"header", @"title": @"ABOUT"},
        @{@"kind": @"row", @"title": @"itzzace", @"developer": @YES},
        @{@"kind": @"footer"}
    ]];
    return layout;
}

static NSDictionary *YTMACENativeMenuRow(NSString *title) {
    for (NSDictionary *section in YTMACESettingsMenu()) {
        for (NSDictionary *row in section[@"rows"]) {
            if ([row[@"title"] isEqualToString:title]) return row;
        }
    }
    return nil;
}

static NSArray *YTMACESettingsCategoryOrder(id receiver, SEL selector) {
    NSArray *order = OriginalSettingsCategoryOrder == NULL ? @[] :
        ((id (*)(id, SEL))OriginalSettingsCategoryOrder)(receiver, selector);
    if ([order containsObject:@(YTMACENativeSettingsCategory)]) return order;
    NSMutableArray *updated = [order mutableCopy] ?: [NSMutableArray array];
    NSUInteger index = [updated indexOfObject:@1];
    [updated insertObject:@(YTMACENativeSettingsCategory)
                  atIndex:index == NSNotFound ? updated.count : index + 1];
    return updated;
}

static NSArray *YTMACEOrderedSettingsGroups(id receiver, SEL selector) {
    NSArray *groups = OriginalOrderedSettingsGroups == NULL ? @[] :
        ((id (*)(id, SEL))OriginalOrderedSettingsGroups)(receiver, selector);
    Class groupClass = NSClassFromString(@"YTSettingsGroupData");
    SEL initializer = NSSelectorFromString(@"initWithGroupType:");
    if (groupClass == Nil || ![groupClass instancesRespondToSelector:initializer]) return groups;
    id group = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(
        [groupClass alloc], initializer, YTMACENativeSettingsGroup);
    if (group == nil) return groups;
    NSMutableArray *updated = [groups mutableCopy] ?: [NSMutableArray array];
    [updated insertObject:group atIndex:0];
    return updated;
}

static NSString *YTMACESettingsGroupTitle(id receiver, SEL selector, NSUInteger type) {
    if (type == YTMACENativeSettingsGroup) return @"YTMACE";
    return OriginalSettingsGroupTitle == NULL ? nil :
        ((id (*)(id, SEL, NSUInteger))OriginalSettingsGroupTitle)(receiver, selector, type);
}

static NSArray *YTMACEOrderedGroupCategories(id receiver, SEL selector, NSUInteger type) {
    if (type == YTMACENativeSettingsGroup) return @[@(YTMACENativeSettingsCategory)];
    return OriginalOrderedGroupCategories == NULL ? @[] :
        ((id (*)(id, SEL, NSUInteger))OriginalOrderedGroupCategories)(receiver, selector, type);
}

static NSString *YTMACENativeSettingsSubtitle(NSString *title) {
    NSString *value = YTMACENativeMenuRow(title)[@"detail"];
    if ([title isEqualToString:@"Downloads & Library"]) value = @"Saved video, audio, Shorts, imports and backups";
    if ([title isEqualToString:@"itzzace"]) value = @"Developer";
    return value != nil ? YTMACELocalized(value) : nil;
}

static UIImage *YTMACESettingIconStoredImage(id receiver) {
    return objc_getAssociatedObject(receiver, YTMACESettingIconImageKey);
}

static UIImage *YTMACETintedIcon(UIImage *image, UIColor *color) {
    if (image == nil) return nil;
    UIColor *fill = color ?: UIColor.labelColor;
    UIGraphicsImageRendererFormat *format =
        UIGraphicsImageRendererFormat.preferredFormat;
    format.opaque = NO;
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
    UIImage *tinted = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        CGRect bounds = CGRectMake(0.0, 0.0, image.size.width, image.size.height);
        [image drawInRect:bounds];
        [fill set];
        UIRectFillUsingBlendMode(bounds, kCGBlendModeSourceIn);
    }];
    return [tinted imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static id YTMACEIconImageForStyle(id receiver, SEL selector, long long style) {
    (void)selector;
    (void)style;
    return YTMACETintedIcon(YTMACESettingIconStoredImage(receiver), nil);
}

static id YTMACEIconImageForColor(id receiver, SEL selector, UIColor *color) {
    (void)selector;
    return YTMACETintedIcon(YTMACESettingIconStoredImage(receiver), color);
}

static id YTMACEIconImageForSelected(id receiver, SEL selector, BOOL selected) {
    (void)selector;
    (void)selected;
    return YTMACETintedIcon(YTMACESettingIconStoredImage(receiver), nil);
}

static id YTMACEIconImagePlain(id receiver, SEL selector) {
    (void)selector;
    return YTMACETintedIcon(YTMACESettingIconStoredImage(receiver), nil);
}

static Class YTMACESettingIconClass(void) {
    static Class iconClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class superclass = NSClassFromString(@"YTIIcon");
        if (superclass == Nil) return;
        iconClass = objc_allocateClassPair(superclass, "YTMACESettingIcon", 0);
        if (iconClass == Nil) return;
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageWithPageStyle:"),
                        (IMP)YTMACEIconImageForStyle, "@24@0:8q16");
        class_addMethod(iconClass, NSSelectorFromString(@"delhiIconImageWithPageStyle:"),
                        (IMP)YTMACEIconImageForStyle, "@24@0:8q16");
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageWithColor:"),
                        (IMP)YTMACEIconImageForColor, "@24@0:8@16");
        class_addMethod(iconClass, NSSelectorFromString(@"newIconImageWithColor:"),
                        (IMP)YTMACEIconImageForColor, "@24@0:8@16");
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageWithSelected:"),
                        (IMP)YTMACEIconImageForSelected, "@20@0:8B16");
        class_addMethod(iconClass, NSSelectorFromString(@"delhiIconImageWithSelected:"),
                        (IMP)YTMACEIconImageForSelected, "@20@0:8B16");
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageForContextMenu"),
                        (IMP)YTMACEIconImagePlain, "@16@0:8");
        objc_registerClassPair(iconClass);
    });
    return iconClass;
}

static UIImage *YTMACENativeSettingsIconImage(NSString *title) {
    if ([title isEqualToString:@"SponsorBlock"]) {
        return YTMACEAssetImage(@"sponsorblock_shield_template", @"play.shield");
    }
    if ([title isEqualToString:@"Shorts"]) return YTMACEShortsImage(NO);
    if ([title isEqualToString:@"Downloads & Library"]) {
        return YTMACEDownloadTabImage(NO);
    }
    NSString *symbol = [title isEqualToString:@"itzzace"] ? @"person.crop.circle" : YTMACENativeMenuRow(title)[@"symbol"];
    return symbol.length != 0 ? [UIImage systemImageNamed:symbol] : nil;
}

static UIImage *YTMACESquaredIcon(UIImage *image) {
    if (image == nil) return nil;
    CGFloat side = MAX(image.size.width, image.size.height);
    if (side <= 0.0) return image;
    UIGraphicsImageRendererFormat *format =
        UIGraphicsImageRendererFormat.preferredFormat;
    format.opaque = NO;
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                               format:format];
    UIImage *padded = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [image drawInRect:CGRectMake((side - image.size.width) / 2.0,
                                     (side - image.size.height) / 2.0,
                                     image.size.width, image.size.height)];
    }];
    return [padded imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static void YTMACEApplyNativeSettingsIcon(id item, NSString *title) {
    SEL setSettingIcon = NSSelectorFromString(@"setSettingIcon:");
    if (item == nil || ![item respondsToSelector:setSettingIcon]) return;
    Class iconClass = YTMACESettingIconClass();
    UIImage *image = YTMACESquaredIcon(YTMACENativeSettingsIconImage(title));
    if (iconClass == Nil || image == nil) return;
    id icon = [iconClass new];
    objc_setAssociatedObject(icon, YTMACESettingIconImageKey, image,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, id))objc_msgSend)(item, setSettingIcon, icon);
}

static id YTMACENativePlainItem(NSString *title, NSString *description) {
    Class itemClass = NSClassFromString(@"YTSettingsSectionItem");
    if (itemClass == Nil) return nil;
    SEL described = NSSelectorFromString(
        @"itemWithTitle:titleDescription:accessibilityIdentifier:detailTextBlock:"
         "selectBlock:");
    if (description != nil && [itemClass respondsToSelector:described]) {
        return ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
            itemClass, described, title, description,
            YTMACEInertIdentifier, nil, nil);
    }
    SEL plain = NSSelectorFromString(
        @"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (![itemClass respondsToSelector:plain]) return nil;
    return ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
        itemClass, plain, title, YTMACEInertIdentifier, nil, nil);
}

static void YTMACEMakeItemInert(id item) {
    if (item == nil) return;
    for (NSString *name in @[@"setInkEnabled:", @"setEnabled:", @"setSettingEnabled:"]) {
        SEL selector = NSSelectorFromString(name);
        if ([item respondsToSelector:selector]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(item, selector, NO);
        }
    }
}

@interface YTMACEDeveloperHoldTarget : NSObject
@property(nonatomic, weak) UIView *cell;
@end

@implementation YTMACEDeveloperHoldTarget

- (void)handleHold:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    UIResponder *responder = self.cell;
    while (responder != nil && ![responder isKindOfClass:UIViewController.class]) {
        responder = responder.nextResponder;
    }
    UINavigationController *navigation =
        ((UIViewController *)responder).navigationController;
    if (navigation == nil) return;
    [navigation pushViewController:YTMACEMakeDownloadLogController() animated:YES];
}

@end

static void YTMACESettingsCellLayout(id receiver, SEL selector) {
    if (OriginalSettingsCellLayout != NULL) {
        ((void (*)(id, SEL))OriginalSettingsCellLayout)(receiver, selector);
    }
    if (![receiver isKindOfClass:UIView.class]) return;
    UIView *cell = receiver;
    NSString *identifier = cell.accessibilityIdentifier;
    UIView *host = cell;
    if ([cell respondsToSelector:@selector(contentView)]) {
        UIView *content = ((UIView *(*)(id, SEL))objc_msgSend)(
            cell, @selector(contentView));
        if (content != nil) host = content;
    }
    UISearchBar *field = (UISearchBar *)[host viewWithTag:YTMACESearchFieldTag];
    if ([identifier isEqualToString:@"YTMACESearchItem"]) {
        if (field == nil) {
            field = [UISearchBar new];
            field.tag = YTMACESearchFieldTag;
            field.placeholder = YTMACELocalized(@"Search");
            field.searchBarStyle = UISearchBarStyleMinimal;
            field.userInteractionEnabled = NO;
            [host addSubview:field];
        }
        field.frame = CGRectInset(host.bounds, -8.0, 0.0);
        [host bringSubviewToFront:field];
        cell.userInteractionEnabled = YES;
        return;
    }
    if (field != nil) [field removeFromSuperview];
    if ([identifier isEqualToString:@"YTMACEDeveloperItem"] &&
        objc_getAssociatedObject(cell, YTMACEDeveloperHoldKey) == nil) {
        YTMACEDeveloperHoldTarget *target = [YTMACEDeveloperHoldTarget new];
        target.cell = cell;
        UILongPressGestureRecognizer *hold =
            [[UILongPressGestureRecognizer alloc] initWithTarget:target
                                                          action:@selector(handleHold:)];
        hold.minimumPressDuration = 4.0;
        [cell addGestureRecognizer:hold];
        objc_setAssociatedObject(cell, YTMACEDeveloperHoldKey, target,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    cell.userInteractionEnabled = ![identifier isEqualToString:YTMACEInertIdentifier];
}

static id YTMACENativeSearchRow(id settingsController) {
    Class itemClass = NSClassFromString(@"YTSettingsSectionItem");
    SEL plain = NSSelectorFromString(
        @"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (itemClass == Nil || ![itemClass respondsToSelector:plain]) return nil;
    __weak id weakController = settingsController;
    BOOL (^select)(id, NSUInteger) = ^BOOL(__unused id cell, __unused NSUInteger index) {
        id controller = weakController;
        if (![controller isKindOfClass:UIViewController.class]) return NO;
        YTMACEPresentSettingsSearchOverlay(controller);
        return YES;
    };
    return ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
        itemClass, plain, @" ", @"YTMACESearchItem", nil, [select copy]);
}

static id YTMACENativeSettingsItem(NSString *title,
                                   id settingsController,
                                   YTMACENativeBuilder builder) {
    Class itemClass = NSClassFromString(@"YTSettingsSectionItem");
    SEL selector = NSSelectorFromString(
        @"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (itemClass == Nil || ![itemClass respondsToSelector:selector]) return nil;
    NSString *(^detail)(void) = builder == nil
        ? (NSString *(^)(void))nil
        : ^NSString *{ return @"›"; };
    BOOL (^select)(id, NSUInteger) = builder == nil
        ? (BOOL (^)(id, NSUInteger))nil
        : ^BOOL(__unused id cell, __unused NSUInteger index) {
            UIViewController *controller = builder();
            if (controller == nil) return NO;
            SEL push = NSSelectorFromString(@"pushViewController:");
            if ([settingsController respondsToSelector:push]) {
                ((void (*)(id, SEL, id))objc_msgSend)(settingsController, push, controller);
                return YES;
            }
            UINavigationController *navigation =
                [settingsController isKindOfClass:UIViewController.class]
                    ? ((UIViewController *)settingsController).navigationController : nil;
            [navigation pushViewController:controller animated:YES];
            return navigation != nil;
        };
    SEL described = NSSelectorFromString(
        @"itemWithTitle:titleDescription:accessibilityIdentifier:detailTextBlock:"
         "selectBlock:");
    NSString *subtitle = YTMACENativeSettingsSubtitle(title);
    NSString *localizedTitle = YTMACELocalized(title);
    id item = nil;
    if (subtitle.length != 0 && [itemClass respondsToSelector:described]) {
        item = ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
            itemClass, described, localizedTitle, subtitle,
            @"YTMACENativeSettingsItem", detail, select);
    } else {
        item = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
            itemClass, selector, localizedTitle, @"YTMACENativeSettingsItem",
            detail, select);
    }
    YTMACEApplyNativeSettingsIcon(item, title);
    return item;
}

static void YTMACEUpdateNativeSettingsSection(id receiver, SEL selector,
                                              NSUInteger category, id entry) {
    if (category != YTMACENativeSettingsCategory) {
        if (OriginalUpdateSettingsSection != NULL) {
            ((void (*)(id, SEL, NSUInteger, id))OriginalUpdateSettingsSection)(
                receiver, selector, category, entry);
        }
        return;
    }

    id settingsController = nil;
    @try {
        settingsController = [receiver valueForKey:@"_settingsViewControllerDelegate"];
    } @catch (__unused NSException *exception) {
        return;
    }
    NSMutableDictionary<NSString *, YTMACENativeBuilder> *builders = [@{
        @"Downloads & Library": [^UIViewController *{
            YTMACEDownloadsController *controller = [YTMACEDownloadsController new];
            controller.hidesSettingsButton = YES;
            return controller;
        } copy],
        @"itzzace": [^UIViewController *{
            NSURL *URL = [NSURL URLWithString:@"https://github.com/itzzace/ytmace"];
            [UIApplication.sharedApplication openURL:URL options:@{}
                                   completionHandler:nil];
            return nil;
        } copy]
    } mutableCopy];
    for (NSDictionary *section in YTMACESettingsMenu()) {
        for (NSDictionary *row in section[@"rows"]) {
            NSString *pageID = row[@"id"];
            builders[row[@"title"]] = [^UIViewController *{ return YTMACEMakeSettingsPage(pageID); } copy];
        }
    }

    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *definition in YTMACENativeLayout()) {
        NSString *kind = definition[@"kind"];
        NSString *title = definition[@"title"];
        id item = nil;
        if ([kind isEqualToString:@"search"]) {
            item = YTMACENativeSearchRow(settingsController);
        } else if ([kind isEqualToString:@"header"]) {
            item = YTMACENativePlainItem(nil, YTMACELocalized(title));
            YTMACEMakeItemInert(item);
        } else if ([kind isEqualToString:@"footer"]) {
            NSString *info = [YTMACEDeviceInformationText()
                stringByReplacingOccurrencesOfString:@"\n" withString:@"  •  "];
            item = YTMACENativePlainItem(nil, info);
            YTMACEMakeItemInert(item);
        } else {
            item = YTMACENativeSettingsItem(title, settingsController, builders[title]);
            if ([definition[@"developer"] boolValue] && item != nil) {
                SEL setIdentifier = NSSelectorFromString(@"setAccessibilityIdentifier:");
                if ([item respondsToSelector:setIdentifier]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(
                        item, setIdentifier, @"YTMACEDeveloperItem");
                }
            }
        }
        if (item != nil) [items addObject:item];
    }

    SEL modern = NSSelectorFromString(
        @"setSectionItems:forCategory:title:icon:titleDescription:headerHidden:");
    SEL legacy = NSSelectorFromString(
        @"setSectionItems:forCategory:title:titleDescription:headerHidden:");
    if ([settingsController respondsToSelector:modern]) {
        id icon = [NSClassFromString(@"YTIIcon") new];
        SEL setIconType = NSSelectorFromString(@"setIconType:");
        if ([icon respondsToSelector:setIconType]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(icon, setIconType, 44);
        }
        ((void (*)(id, SEL, id, NSUInteger, id, id, id, BOOL))objc_msgSend)(
            settingsController, modern, items, category, @"YTMACE", icon, nil, NO);
    } else if ([settingsController respondsToSelector:legacy]) {
        ((void (*)(id, SEL, id, NSUInteger, id, id, BOOL))objc_msgSend)(
            settingsController, legacy, items, category, @"YTMACE", nil, NO);
    }
}

void YTMACEInstallNativeSettingsHooks(void) {
    YTMACEInstallClassHook(@"YTAppSettingsPresentationData", @"settingsCategoryOrder",
                           (IMP)YTMACESettingsCategoryOrder,
                           &OriginalSettingsCategoryOrder);
    YTMACEInstallInstanceHook(@"YTSettingsSectionItemManager",
                              @"updateSectionForCategory:withEntry:",
                              (IMP)YTMACEUpdateNativeSettingsSection,
                              &OriginalUpdateSettingsSection);
    YTMACEInstallInstanceHook(@"YTSettingsCell", @"layoutSubviews",
                              (IMP)YTMACESettingsCellLayout,
                              &OriginalSettingsCellLayout);
    YTMACEInstallClassHook(@"YTAppSettingsGroupPresentationData", @"orderedGroups",
                           (IMP)YTMACEOrderedSettingsGroups,
                           &OriginalOrderedSettingsGroups);
    YTMACEInstallInstanceHook(@"YTSettingsGroupData", @"titleForSettingGroupType:",
                              (IMP)YTMACESettingsGroupTitle,
                              &OriginalSettingsGroupTitle);
    YTMACEInstallInstanceHook(@"YTSettingsGroupData", @"orderedCategoriesForGroupType:",
                              (IMP)YTMACEOrderedGroupCategories,
                              &OriginalOrderedGroupCategories);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (NSUInteger attempt = 1; attempt <= 60; attempt++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(attempt * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                YTMACEInstallNativeSettingsHooks();
            });
        }
    });
}
