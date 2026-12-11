#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "AiSList.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>

static BOOL YTMACEShortsSuggestionPillHidden(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"YTMACE.Preference.Shorts.SuggestionPillHidden"];
    if (stored == nil) {
        BOOL legacy = [NSUserDefaults.standardUserDefaults boolForKey:@"YTMACE.Preference.Overlay.CommentPreviewsHidden"];
        [NSUserDefaults.standardUserDefaults setBool:legacy forKey:@"YTMACE.Preference.Shorts.SuggestionPillHidden"];
    }
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.SuggestionPillHidden");
}

static IMP OriginalDisplayViewDidMove;
static IMP OriginalActionCellPrepareForReuse;
static IMP OriginalFixedBarLayout;
static IMP OriginalDisplayViewSetIdentifier;
static IMP OriginalAddSections;
static IMP OriginalSectionControllers;
static IMP OriginalEnableSubheaderBar;
static IMP OriginalChipBarUpdate;
static IMP OriginalChipCloudSetEntry;
static IMP OriginalSubsChipFilter;
static IMP OriginalChipCloudLayout;
static IMP OriginalSubsSetChipFilterView;
static IMP OriginalMaximumSubheaderHeight;
static IMP OriginalMaximumSubheaderHeightGetter;
static IMP OriginalSubheaderDefaultHeight;
static IMP OriginalSetHeaderHeights;
static IMP OriginalShouldHideSubheader;
static IMP OriginalPaidContentLayout;
static IMP OriginalPaidContentDidAppear;
static IMP OriginalPaidContentPlaybackStarted;
static IMP OriginalSetPaidContentPlayerData;
static IMP OriginalSetPaidContentRenderer;
static IMP OriginalHasPaidContentOverlay;
static IMP OriginalPaidContentOverlay;
static IMP OriginalOverlayPaidContentPlayerData;
static IMP OriginalInlinePaidContentPlayerData;
static IMP OriginalDidInsertPlayerOverlay;
static IMP OriginalScrollableActionButtonsArray;
static IMP OriginalScrollableActionBarButtonsArray;
static IMP OriginalScrollableButtonsArray;
static IMP OriginalScrollableActionsArray;
static IMP OriginalActionButtonsArray;
static IMP OriginalActionBarButtonsArray;
static IMP OriginalButtonsArray;
static IMP OriginalActionsArray;
static IMP OriginalActionViewDidMove;
static IMP OriginalActionsViewDidMove;
static IMP OriginalActionCellDidMove;
static IMP OriginalCreateActionViews;
static IMP OriginalActionCellControllerInit;
static IMP OriginalActionCellSize;
static IMP OriginalActionCellSizeWithInsets;
static IMP OriginalASCollectionViewLayout;
static IMP OriginalContentHostCellLayout;
static const void *YTMACEContentHiddenAssociation = &YTMACEContentHiddenAssociation;
static const void *YTMACEHostCellAssociation = &YTMACEHostCellAssociation;
static _Atomic NSUInteger YTMACEHostCellCount;
static NSString *YTMACENormalizedDescription(id object);
static const void *YTMACEActionCellPreferenceAssociation =
    &YTMACEActionCellPreferenceAssociation;
static const void *YTMACEActionLayoutRefreshAssociation =
    &YTMACEActionLayoutRefreshAssociation;
static const void *YTMACEActionGroupCompactAssociation =
    &YTMACEActionGroupCompactAssociation;
static BOOL YTMACEContentContains(NSString *token,
                                  NSArray<NSString *> *needles);
static id YTMACEContentValue(id object, NSString *key);
static NSArray<NSString *> *YTMACEProductsMarkers(void);
static BOOL YTMACEHideTopics(void);
static BOOL YTMACEEnsureStructuralActionHook(void);
static BOOL YTMACEEnsureActionCellControllerHooks(void);
static BOOL YTMACEEnsureActionCollectionLayoutHook(void);

static BOOL YTMACEViewIsInsideWatchActionBar(UIView *view) {
    for (UIView *candidate = view; candidate != nil; candidate = candidate.superview) {
        NSString *identifier = [candidate.accessibilityIdentifier lowercaseString] ?: @"";
        NSString *className = NSStringFromClass(candidate.class) ?: @"";
        if ([identifier containsString:@"scrollable_action_bar"] ||
            [className containsString:@"SlimVideoScrollableDetailsActionsView"] ||
            [className containsString:@"SlimVideoScrollableActionBarCell"]) {
            return YES;
        }
        if ([candidate isKindOfClass:UICollectionView.class] &&
            CGRectGetHeight(candidate.bounds) <= 64.0 &&
            CGRectGetHeight(candidate.bounds) > 0.0) {
            return YES;
        }
    }
    return NO;
}

static NSString *YTMACEActionPreference(id item) {
    NSString *token = [[[NSString stringWithFormat:@"%@ %@",
        NSStringFromClass([item class]), YTMACENormalizedDescription(item)] lowercaseString]
        stringByReplacingOccurrencesOfString:@"." withString:@"_"];
    NSArray<NSArray<NSString *> *> *rules = @[
        @[@"YTMACE.Preference.ActionBar.DislikeHidden", @"dislike"],
        @[@"YTMACE.Preference.ActionBar.ShareHidden", @"share"],
        @[@"YTMACE.Preference.ActionBar.DownloadHidden", @"offline", @"download"],
        @[@"YTMACE.Preference.ActionBar.SaveHidden", @"save", @"add_to"],
        @[@"YTMACE.Preference.ActionBar.ClipHidden", @"clip"],
        @[@"YTMACE.Preference.ActionBar.RemixHidden", @"remix"],
        @[@"YTMACE.Preference.ActionBar.ThanksHidden", @"thanks"],
        @[@"YTMACE.Preference.ActionBar.HypeHidden", @"hype"],
        @[@"YTMACE.Preference.ActionBar.ReportHidden", @"id_player_watch_flag_button", @"report"],
        @[@"YTMACE.Preference.ActionBar.AskHidden", @"ask", @"gemini"],
        @[@"YTMACE.Preference.ActionBar.OverflowHidden", @"overflow"],
        @[@"YTMACE.Preference.ActionBar.LikeHidden", @"like"]
    ];
    for (NSArray<NSString *> *rule in rules) {
        for (NSUInteger index = 1; index < rule.count; index++) {
            if ([token containsString:rule[index]]) return rule.firstObject;
        }
    }
    return nil;
}

static BOOL YTMACEAnyActionPreferenceEnabled(void) {
    for (NSString *key in @[
        @"YTMACE.Preference.ActionBar.LikeHidden",
        @"YTMACE.Preference.ActionBar.DislikeHidden",
        @"YTMACE.Preference.ActionBar.ShareHidden",
        @"YTMACE.Preference.ActionBar.DownloadHidden",
        @"YTMACE.Preference.ActionBar.SaveHidden",
        @"YTMACE.Preference.ActionBar.ClipHidden",
        @"YTMACE.Preference.ActionBar.RemixHidden",
        @"YTMACE.Preference.ActionBar.ThanksHidden",
        @"YTMACE.Preference.ActionBar.HypeHidden",
        @"YTMACE.Preference.ActionBar.ReportHidden",
        @"YTMACE.Preference.ActionBar.AskHidden",
        @"YTMACE.Preference.ActionBar.OverflowHidden"
    ]) {
        if (YTMACEFeatureEnabled(key)) return YES;
    }
    return NO;
}

static NSString *YTMACEIconPreferenceInView(UIView *view);

static NSString *YTMACEActionPreferenceForView(UIView *view) {
    if (view == nil || !YTMACEViewIsInsideWatchActionBar(view)) return nil;
    for (NSString *name in @[@"entry", @"renderer", @"buttonRenderer",
                             @"model", @"elementRenderer"]) {
        SEL selector = NSSelectorFromString(name);
        if (![view respondsToSelector:selector]) continue;
        id related = ((id (*)(id, SEL))objc_msgSend)(view, selector);
        if (related == nil || [related isKindOfClass:UIView.class]) continue;
        NSString *preference = YTMACEActionPreference(related);
        if (preference.length != 0) {
            return preference;
        }
    }
    NSString *token = [[[NSString stringWithFormat:@"%@ %@",
        NSStringFromClass(view.class), view.accessibilityIdentifier ?: @""]
        lowercaseString]
        stringByReplacingOccurrencesOfString:@"." withString:@"_"];
    NSString *wide = [[NSString stringWithFormat:@"%@ %@", token,
        view.accessibilityLabel ?: @""] lowercaseString];
    NSArray<NSArray<NSString *> *> *rules = @[
        @[@"YTMACE.Preference.ActionBar.DislikeHidden", @"id_video_dislike_button", @"dislike"],
        @[@"YTMACE.Preference.ActionBar.ShareHidden", @"id_video_share_button", @"share"],
        @[@"YTMACE.Preference.ActionBar.DownloadHidden", @"offline", @"download"],
        @[@"YTMACE.Preference.ActionBar.SaveHidden", @"save", @"add_to"],
        @[@"YTMACE.Preference.ActionBar.ClipHidden", @"clip"],
        @[@"YTMACE.Preference.ActionBar.RemixHidden", @"remix"],
        @[@"YTMACE.Preference.ActionBar.ThanksHidden", @"thanks"],
        @[@"YTMACE.Preference.ActionBar.HypeHidden", @"hype"],
        @[@"YTMACE.Preference.ActionBar.ReportHidden", @"id_player_watch_flag_button", @"report"],
        @[@"YTMACE.Preference.ActionBar.AskHidden", @"ask", @"gemini"],
        @[@"YTMACE.Preference.ActionBar.LikeHidden", @"id_video_like_button", @"like"]
    ];
    BOOL dislikeToken = [token containsString:@"dislike"] ||
        [wide containsString:@"dislike"];
    for (NSArray<NSString *> *rule in rules) {
        if (dislikeToken &&
            [rule.firstObject isEqualToString:
                @"YTMACE.Preference.ActionBar.LikeHidden"]) {
            continue;
        }
        for (NSUInteger index = 1; index < rule.count; index++) {
            if ([token containsString:rule[index]]) {
                return rule.firstObject;
            }
        }
    }
    NSString *iconPreference = YTMACEIconPreferenceInView(view);
    if (iconPreference.length != 0) return iconPreference;
    for (NSArray<NSString *> *rule in rules) {
        if (dislikeToken &&
            [rule.firstObject isEqualToString:
                @"YTMACE.Preference.ActionBar.LikeHidden"]) {
            continue;
        }
        for (NSUInteger index = 1; index < rule.count; index++) {
            if ([wide containsString:rule[index]]) {
                NSMutableArray<NSString *> *shape = [NSMutableArray array];
                NSMutableArray<UIView *> *pending =
                    [NSMutableArray arrayWithObject:view];
                NSUInteger seen = 0;
                while (pending.count != 0 && seen < 40) {
                    UIView *node = pending.firstObject;
                    [pending removeObjectAtIndex:0];
                    seen++;
                    NSMutableString *entry = [NSMutableString stringWithString:
                        NSStringFromClass([node class])];
                    if (node.accessibilityIdentifier.length != 0) {
                        [entry appendFormat:@"#%@", node.accessibilityIdentifier];
                    }
                    for (NSString *probe in @[@"iconType", @"icon", @"image",
                                              @"renderer", @"entry", @"model"]) {
                        SEL selector = NSSelectorFromString(probe);
                        if (![node respondsToSelector:selector]) continue;
                        [entry appendFormat:@" %@?", probe];
                    }
                    [shape addObject:entry];
                    [pending addObjectsFromArray:node.subviews];
                }
                return rule.firstObject;
            }
        }
    }
    return nil;
}

static void YTMACECreateActionViews(id receiver, SEL selector,
                                    NSArray *renderers) {
    NSArray *filtered = renderers;
    if ([renderers isKindOfClass:NSArray.class]) {
        static NSUInteger rendererLogged = 0;
        if (rendererLogged < 3) {
            rendererLogged++;
            NSMutableArray<NSString *> *shape = [NSMutableArray array];
            for (id renderer in renderers) {
                NSString *match = YTMACEActionPreference(renderer);
                NSMutableString *entry = [NSMutableString stringWithString:
                    NSStringFromClass([renderer class])];
                for (NSString *probe in @[@"likeButton", @"dislikeButton",
                                          @"segmentedLikeDislikeButton",
                                          @"buttonRenderer", @"targetId",
                                          @"trackingParams"]) {
                    SEL selector = NSSelectorFromString(probe);
                    if ([renderer respondsToSelector:selector]) {
                        [entry appendFormat:@" %@?", probe];
                    }
                }
                if (match.length != 0) {
                    [entry appendFormat:@" ->%@",
                        [match componentsSeparatedByString:@"."].lastObject];
                }
                [shape addObject:entry];
            }
        }
    }
    if ([renderers isKindOfClass:NSArray.class] &&
        renderers.count != 0 && YTMACEAnyActionPreferenceEnabled()) {
        NSMutableArray *kept = [NSMutableArray arrayWithCapacity:renderers.count];
        for (id renderer in renderers) {
            NSString *preference = YTMACEActionPreference(renderer);
            if (preference.length != 0 && YTMACEFeatureEnabled(preference)) {
                continue;
            }
            [kept addObject:renderer];
        }
        if (kept.count != renderers.count) filtered = kept;
    }
    if (OriginalCreateActionViews != NULL) {
        ((void (*)(id, SEL, id))OriginalCreateActionViews)(
            receiver, selector, filtered);
    }
}

static void YTMACEEnsureActionCellReuseHook(void);

static BOOL YTMACEEnsureStructuralActionHook(void) {
    YTMACEEnsureActionCellReuseHook();
    if (OriginalCreateActionViews != NULL) return YES;

    BOOL installed = YTMACEInstallInstanceHook(
        @"YTSlimVideoScrollableDetailsActionsView",
        @"createActionViewsFromSupportedRenderers:",
        (IMP)YTMACECreateActionViews,
        &OriginalCreateActionViews
    );
    if (installed && OriginalCreateActionViews != NULL) return YES;
    return NO;
}

static NSString *YTMACEActionPreferenceForController(id controller) {
    NSString *cached = objc_getAssociatedObject(
        controller, YTMACEActionCellPreferenceAssociation);
    if (cached.length != 0) return cached;

    for (Class cls = [controller class]; cls != Nil; cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        for (unsigned int index = 0; index < count; index++) {
            const char *type = ivar_getTypeEncoding(ivars[index]);
            const char *name = ivar_getName(ivars[index]);
            if (type == NULL || type[0] != '@' || name == NULL) continue;
            NSString *ivarName = [[NSString stringWithUTF8String:name] lowercaseString];
            if (![ivarName containsString:@"entry"] &&
                ![ivarName containsString:@"render"] &&
                ![ivarName containsString:@"button"] &&
                ![ivarName containsString:@"cell"]) {
                continue;
            }
            id value = object_getIvar(controller, ivars[index]);
            if (value == nil) continue;
            NSString *preference = [value isKindOfClass:UIView.class]
                ? YTMACEActionPreferenceForView(value)
                : YTMACEActionPreference(value);
            if (preference.length == 0) continue;
            free(ivars);
            objc_setAssociatedObject(controller,
                                     YTMACEActionCellPreferenceAssociation,
                                     preference,
                                     OBJC_ASSOCIATION_COPY_NONATOMIC);
            return preference;
        }
        free(ivars);
    }
    return nil;
}

static id YTMACEActionCellControllerInit(id receiver, SEL selector,
                                          id entry, id parentResponder) {
    id result = OriginalActionCellControllerInit == NULL ? receiver :
        ((id (*)(id, SEL, id, id))OriginalActionCellControllerInit)(
            receiver, selector, entry, parentResponder);
    NSString *preference = YTMACEActionPreference(entry);
    if (result != nil && preference.length != 0) {
        objc_setAssociatedObject(result,
                                 YTMACEActionCellPreferenceAssociation,
                                 preference,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return result;
}

static NSArray<NSString *> *YTMACEActionButtonIdentifiers(UIView *view);
static BOOL YTMACEIsActionButtonIdentifier(NSString *identifier);

// YouTube's server-driven buttons (Ask, Report, ...) have no identifier and a
// translated label, but every icon is loaded by a fixed resource name such as
// "youtube_fill_experimental/spark_24pt". Remember that name on the image node
// that asked for it, so buttons can be matched in any language.
static IMP OriginalLocalImage;
static IMP OriginalResourceImage;
static IMP OriginalResourceImageBoost;
extern "C" void YTMACEShortsTopBarChildMoved(UIView *view);

static __thread void *YTMACELoadingImageNode;
static const void *YTMACEIconNameAssociation = &YTMACEIconNameAssociation;

static BOOL YTMACEIsShortsTopBarIcon(NSString *name) {
    NSString *icon = name.lastPathComponent.lowercaseString;
    return [icon hasPrefix:@"bubble_stack"] || [icon containsString:@"search"];
}

static void YTMACETagLoadingNode(NSString *name) {
    void *node = YTMACELoadingImageNode;
    if (node == NULL || ![name isKindOfClass:NSString.class]) return;
    objc_setAssociatedObject((__bridge id)node, YTMACEIconNameAssociation,
                             name, OBJC_ASSOCIATION_COPY_NONATOMIC);
    // The icon can arrive after the button is on screen.
    if (YTMACEIsShortsTopBarIcon(name)) {
        __weak id weakNode = (__bridge id)node;
        [NSOperationQueue.mainQueue addOperationWithBlock:^{
            id strongNode = weakNode;
            if (strongNode == nil ||
                !((BOOL (*)(id, SEL))objc_msgSend)(strongNode, NSSelectorFromString(@"isNodeLoaded"))) return;
            UIView *view = ((UIView *(*)(id, SEL))objc_msgSend)(strongNode, NSSelectorFromString(@"view"));
            if (view.window != nil) YTMACEShortsTopBarChildMoved(view);
        }];
    }
}

extern "C" NSString *YTMACEElementIconName(UIView *view) {
    if (![view respondsToSelector:NSSelectorFromString(@"asyncdisplaykit_node")]) return nil;
    id node = ((id (*)(id, SEL))objc_msgSend)(view, NSSelectorFromString(@"asyncdisplaykit_node"));
    return node == nil ? nil : objc_getAssociatedObject(node, YTMACEIconNameAssociation);
}

static id YTMACELocalImage(id node, SEL selector, const void *image,
                           BOOL *boosted) {
    void *previous = YTMACELoadingImageNode;
    YTMACELoadingImageNode = (__bridge void *)node;
    id result = ((id (*)(id, SEL, const void *, BOOL *))OriginalLocalImage)(
        node, selector, image, boosted);
    YTMACELoadingImageNode = previous;
    return result;
}

static id YTMACEResourceImage(id loader, SEL selector, NSString *name,
                              id color, id bundle) {
    YTMACETagLoadingNode(name);
    return ((id (*)(id, SEL, id, id, id))OriginalResourceImage)(
        loader, selector, name, color, bundle);
}

static id YTMACEResourceImageBoost(id loader, SEL selector, NSString *name,
                                   id color, id bundle, float ratio) {
    YTMACETagLoadingNode(name);
    return ((id (*)(id, SEL, id, id, id, float))OriginalResourceImageBoost)(
        loader, selector, name, color, bundle, ratio);
}

static void YTMACEEnsureIconNameHooks(void);
extern "C" void YTMACEEnsureElementIconNames(void) { YTMACEEnsureIconNameHooks(); }

static void YTMACEEnsureIconNameHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class node = NSClassFromString(@"ELMImageNode");
        Method local = node == Nil ? NULL : class_getInstanceMethod(node,
            NSSelectorFromString(@"localImageWithImage:boosted:"));
        const char *types = local == NULL ? NULL : method_getTypeEncoding(local);
        // Only hook the shape this was written for: (const void *, BOOL *).
        if (types == NULL || strcmp(types, "@32@0:8r^v16^B24") != 0) return;
        YTMACEInstallInstanceHook(@"YTELMResourceLoaderImpl",
                                  @"imageWithName:color:bundleId:",
                                  (IMP)YTMACEResourceImage,
                                  &OriginalResourceImage);
        YTMACEInstallInstanceHook(@"YTELMResourceLoaderImpl",
                                  @"imageWithName:color:bundleId:hdrUIBoostRatio:",
                                  (IMP)YTMACEResourceImageBoost,
                                  &OriginalResourceImageBoost);
        YTMACEInstallInstanceHook(@"ELMImageNode",
                                  @"localImageWithImage:boosted:",
                                  (IMP)YTMACELocalImage,
                                  &OriginalLocalImage);
    });
}

static NSString *YTMACEPreferenceForIconName(NSString *name) {
    NSString *icon = name.lastPathComponent.lowercaseString;
    if (icon.length == 0) return nil;
    NSArray<NSArray<NSString *> *> *rules = @[
        @[@"YTMACE.Preference.ActionBar.DislikeHidden", @"thumb_down", @"dislike"],
        @[@"YTMACE.Preference.ActionBar.LikeHidden", @"thumb_up", @"like"],
        @[@"YTMACE.Preference.ActionBar.ShareHidden", @"share"],
        @[@"YTMACE.Preference.ActionBar.DownloadHidden", @"download", @"offline"],
        @[@"YTMACE.Preference.ActionBar.SaveHidden", @"bookmark", @"playlist_add", @"library_add", @"save"],
        @[@"YTMACE.Preference.ActionBar.ClipHidden", @"scissors", @"clip"],
        @[@"YTMACE.Preference.ActionBar.RemixHidden", @"remix"],
        @[@"YTMACE.Preference.ActionBar.ThanksHidden", @"thanks", @"money_heart"],
        @[@"YTMACE.Preference.ActionBar.HypeHidden", @"hype"],
        @[@"YTMACE.Preference.ActionBar.ReportHidden", @"flag", @"report"],
        @[@"YTMACE.Preference.ActionBar.AskHidden", @"spark", @"gemini"],
        @[@"YTMACE.Preference.ActionBar.OverflowHidden", @"overflow"]
    ];
    for (NSArray<NSString *> *rule in rules) {
        for (NSUInteger index = 1; index < rule.count; index++) {
            if ([icon hasPrefix:rule[index]]) return rule.firstObject;
        }
    }
    return nil;
}

// Icon names of the ELM image nodes inside a view, closest first.
static NSArray<NSString *> *YTMACEIconNamesInView(UIView *view) {
    if (view == nil || OriginalLocalImage == NULL) return @[];
    SEL nodeSelector = NSSelectorFromString(@"asyncdisplaykit_node");
    id root = nil;
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:view];
    for (NSUInteger index = 0; views.count != 0 && index < 8 && root == nil; index++) {
        UIView *candidate = views.firstObject;
        [views removeObjectAtIndex:0];
        if ([candidate respondsToSelector:nodeSelector]) {
            root = ((id (*)(id, SEL))objc_msgSend)(candidate, nodeSelector);
        }
        [views addObjectsFromArray:candidate.subviews];
    }
    if (root == nil) return @[];
    SEL subnodesSelector = NSSelectorFromString(@"subnodes");
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 48) {
        id node = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        NSString *name = objc_getAssociatedObject(node, YTMACEIconNameAssociation);
        if (name.length != 0) [names addObject:name];
        if (![node respondsToSelector:subnodesSelector]) continue;
        NSArray *subnodes = ((id (*)(id, SEL))objc_msgSend)(node, subnodesSelector);
        if ([subnodes isKindOfClass:NSArray.class]) [pending addObjectsFromArray:subnodes];
    }
    return names;
}

static NSString *YTMACEIconPreferenceInView(UIView *view) {
    for (NSString *name in YTMACEIconNamesInView(view)) {
        NSString *preference = YTMACEPreferenceForIconName(name);
        if (preference.length != 0) return preference;
    }
    return nil;
}

static NSString *YTMACEPreferenceForButtonIdentifier(NSString *identifier) {
    NSString *token = [[identifier lowercaseString]
        stringByReplacingOccurrencesOfString:@"." withString:@"_"];
    if (token.length == 0) return nil;
    if ([token containsString:@"dislike"]) {
        return @"YTMACE.Preference.ActionBar.DislikeHidden";
    }
    if ([token containsString:@"like"]) {
        return @"YTMACE.Preference.ActionBar.LikeHidden";
    }
    if ([token containsString:@"share"]) {
        return @"YTMACE.Preference.ActionBar.ShareHidden";
    }
    if ([token containsString:@"offline"] || [token containsString:@"download"]) {
        return @"YTMACE.Preference.ActionBar.DownloadHidden";
    }
    if ([token containsString:@"add_to"] || [token containsString:@"save"]) {
        return @"YTMACE.Preference.ActionBar.SaveHidden";
    }
    if ([token containsString:@"clip"]) {
        return @"YTMACE.Preference.ActionBar.ClipHidden";
    }
    if ([token containsString:@"remix"]) {
        return @"YTMACE.Preference.ActionBar.RemixHidden";
    }
    if ([token containsString:@"thanks"]) {
        return @"YTMACE.Preference.ActionBar.ThanksHidden";
    }
    if ([token containsString:@"hype"]) {
        return @"YTMACE.Preference.ActionBar.HypeHidden";
    }
    return nil;
}

static NSArray<NSString *> *YTMACEControllerButtonIdentifiers(id controller) {
    NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
    for (Class cls = [controller class]; cls != Nil;
         cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        for (unsigned int index = 0; index < count; index++) {
            const char *type = ivar_getTypeEncoding(ivars[index]);
            if (type == NULL || type[0] != '@') continue;
            id value = object_getIvar(controller, ivars[index]);
            if (![value isKindOfClass:UIView.class]) continue;
            [found addObjectsFromArray:
                YTMACEActionButtonIdentifiers((UIView *)value)];
        }
        free(ivars);
    }
    return found.array;
}

static BOOL YTMACEControllerCellCollapsed(id receiver) {
    static NSUInteger logged = 0;
    NSString *preference = YTMACEActionPreferenceForController(receiver);
    NSArray<NSString *> *identifiers = YTMACEControllerButtonIdentifiers(receiver);
    BOOL collapsed = preference.length != 0 && YTMACEFeatureEnabled(preference);
    if (identifiers.count > 1) {
        collapsed = YES;
        for (NSString *identifier in identifiers) {
            NSString *key = YTMACEPreferenceForButtonIdentifier(identifier);
            if (key.length == 0 || !YTMACEFeatureEnabled(key)) {
                collapsed = NO;
                break;
            }
        }
    }
    if (logged < 60) {
        logged++;
    }
    return collapsed;
}

static CGSize YTMACEActionCellSize(id receiver, SEL selector, CGSize size) {
    CGSize result = OriginalActionCellSize == NULL ? size :
        ((CGSize (*)(id, SEL, CGSize))OriginalActionCellSize)(
            receiver, selector, size);
    if (YTMACEControllerCellCollapsed(receiver)) {
        result.width = 0.0;
    }
    return result;
}

static CGSize YTMACEActionCellSizeWithInsets(id receiver, SEL selector,
                                               CGSize size,
                                               UIEdgeInsets insets) {
    CGSize result = OriginalActionCellSizeWithInsets == NULL ? size :
        ((CGSize (*)(id, SEL, CGSize, UIEdgeInsets))
            OriginalActionCellSizeWithInsets)(receiver, selector, size, insets);
    if (YTMACEControllerCellCollapsed(receiver)) {
        result.width = 0.0;
    }
    return result;
}

static BOOL YTMACEEnsureActionCellControllerHooks(void) {
    if (OriginalActionCellSize != NULL ||
        OriginalActionCellSizeWithInsets != NULL) return YES;

    YTMACEInstallInstanceHook(
        @"YTSlimVideoScrollableActionBarCellController",
        @"initWithEntry:parentResponder:",
        (IMP)YTMACEActionCellControllerInit,
        &OriginalActionCellControllerInit);
    YTMACEInstallInstanceHook(
        @"YTSlimVideoScrollableActionBarCellController",
        @"cellSizeWithSize:",
        (IMP)YTMACEActionCellSize,
        &OriginalActionCellSize);
    YTMACEInstallInstanceHook(
        @"YTSlimVideoScrollableActionBarCellController",
        @"cellSizeWithSize:safeAreaInsets:",
        (IMP)YTMACEActionCellSizeWithInsets,
        &OriginalActionCellSizeWithInsets);
    return OriginalActionCellSize != NULL ||
        OriginalActionCellSizeWithInsets != NULL;
}

static NSSet<NSString *> *YTMACEActionPreferencesInCell(UIView *cell) {
    NSMutableSet<NSString *> *preferences = [NSMutableSet set];
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:cell];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 120) {
        UIView *candidate = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        NSString *identifier = candidate.accessibilityIdentifier ?: @"";
        NSString *label = candidate.accessibilityLabel ?: @"";
        if (identifier.length != 0 || label.length != 0) {
            NSString *preference = YTMACEActionPreference(
                [NSString stringWithFormat:@"%@ %@", identifier, label]);
            if (preference.length != 0) [preferences addObject:preference];
        }
        [pending addObjectsFromArray:candidate.subviews];
    }
    for (NSString *name in YTMACEIconNamesInView(cell)) {
        NSString *preference = YTMACEPreferenceForIconName(name);
        if (preference.length != 0) [preferences addObject:preference];
    }
    return preferences;
}

static void YTMACEHiddenActionWidths(UIView *cell,
                                     CGFloat *outTotal,
                                     CGFloat *outLeading,
                                     NSUInteger *outVisible,
                                     CGFloat *outVisibleRight,
                                     CGFloat *outInset) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:cell];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 160) {
        UIView *node = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        if (YTMACEIsActionButtonIdentifier(node.accessibilityIdentifier)) {
            [buttons addObject:node];
        }
        [pending addObjectsFromArray:node.subviews];
    }
    buttons = [[buttons sortedArrayUsingComparator:
        ^NSComparisonResult(UIView *left, UIView *right) {
            CGFloat leftX = [left convertPoint:CGPointZero toView:cell].x;
            CGFloat rightX = [right convertPoint:CGPointZero toView:cell].x;
            if (leftX < rightX) return NSOrderedAscending;
            if (leftX > rightX) return NSOrderedDescending;
            return NSOrderedSame;
        }] mutableCopy];

    CGFloat separators = 0.0;
    UIView *group = buttons.firstObject.superview;
    for (UIView *child in group.subviews) {
        CGFloat width = CGRectGetWidth(child.bounds);
        if (width > 0.0 && width <= 3.0 &&
            CGRectGetHeight(child.bounds) >= 6.0) {
            separators += width;
        }
    }

    CGFloat total = 0.0;
    CGFloat leading = 0.0;
    NSUInteger visible = 0;
    CGFloat visibleRight = 0.0;
    BOOL seenVisible = NO;
    for (UIView *button in buttons) {
        NSString *key = YTMACEPreferenceForButtonIdentifier(
            button.accessibilityIdentifier);
        BOOL hidden = key.length != 0 && YTMACEFeatureEnabled(key);
        CGFloat width = CGRectGetWidth(button.bounds);
        if (!hidden) {
            visible++;
            seenVisible = YES;
            CGRect inCell = [button convertRect:button.bounds toView:cell];
            visibleRight = MAX(visibleRight, CGRectGetMaxX(inCell));
            continue;
        }
        total += width;
        if (!seenVisible) leading += width;
    }
    CGFloat inset = 0.0;
    if (group != nil) {
        inset = MAX(0.0, CGRectGetMinX([group convertRect:group.bounds
                                                  toView:cell]));
    }
    if (outVisibleRight != NULL) *outVisibleRight = visibleRight;
    if (outInset != NULL) *outInset = inset;
    if (total > 0.0) total += separators;
    if (leading > 0.0) leading += separators;
    if (outTotal != NULL) *outTotal = total;
    if (outLeading != NULL) *outLeading = leading;
    if (outVisible != NULL) *outVisible = visible;
}

// The like/dislike pill is one cell holding [like, separator, dislike] in a
// Yoga row. Hiding one half by shrinking the cell's frame left a hole (like)
// or squashed the other half (dislike). Collapse the hidden half and the
// separator inside Yoga instead, so the pill measures itself correctly.
typedef struct { NSInteger unit; CGFloat value; } YTMACEActionDimension;
typedef struct {
    YTMACEActionDimension top, left, bottom, right, start, end, horizontal, vertical, all;
} YTMACEActionEdges;
static const void *YTMACEActionCollapsedKey = &YTMACEActionCollapsedKey;
static const void *YTMACEActionWidthsKey = &YTMACEActionWidthsKey;
static const void *YTMACEActionEdgesKey = &YTMACEActionEdgesKey;

static id YTMACEActionNodeGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return object != nil && [object respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static void YTMACEActionNodeRelayout(id node) {
    for (id current = node; current != nil; current = YTMACEActionNodeGet(current, @"supernode")) {
        SEL invalidate = NSSelectorFromString(@"invalidateCalculatedLayout");
        if ([current respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(current, invalidate);
        SEL needs = NSSelectorFromString(@"setNeedsLayout");
        if ([current respondsToSelector:needs]) ((void (*)(id, SEL))objc_msgSend)(current, needs);
    }
}

static BOOL YTMACEActionNodeCollapse(id node, BOOL collapse) {
    if (node == nil) return NO;
    if ([objc_getAssociatedObject(node, YTMACEActionCollapsedKey) boolValue] == collapse) return NO;
    id style = YTMACEActionNodeGet(node, @"style");
    NSArray<NSString *> *names = @[@"width", @"minWidth", @"maxWidth"];
    if (collapse) {
        NSMutableArray *saved = [NSMutableArray array];
        for (NSString *name in names) {
            SEL getter = NSSelectorFromString(name);
            YTMACEActionDimension value = {0, 0};
            if ([style respondsToSelector:getter]) {
                value = ((YTMACEActionDimension (*)(id, SEL))objc_msgSend)(style, getter);
            }
            [saved addObject:[NSValue valueWithBytes:&value objCType:@encode(YTMACEActionDimension)]];
        }
        objc_setAssociatedObject(node, YTMACEActionWidthsKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<NSValue *> *saved = objc_getAssociatedObject(node, YTMACEActionWidthsKey);
    for (NSUInteger index = 0; index < names.count; index++) {
        NSString *name = names[index];
        SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@%@:",
            [name substringToIndex:1].uppercaseString, [name substringFromIndex:1]]);
        if (![style respondsToSelector:setter]) continue;
        YTMACEActionDimension value = {1, 0};
        if (!collapse) {
            value = (YTMACEActionDimension){0, 0};
            if (index < saved.count) [saved[index] getValue:&value];
        }
        ((void (*)(id, SEL, YTMACEActionDimension))objc_msgSend)(style, setter, value);
    }
    // Padding and margin would keep a zero-width node from shrinking fully.
    NSArray<NSString *> *edgeNames = @[@"padding", @"margin"];
    if (collapse) {
        NSMutableArray *savedEdges = [NSMutableArray array];
        for (NSString *name in edgeNames) {
            SEL getter = NSSelectorFromString(name);
            YTMACEActionEdges value = {};
            if ([style respondsToSelector:getter]) {
                value = ((YTMACEActionEdges (*)(id, SEL))objc_msgSend)(style, getter);
            }
            [savedEdges addObject:[NSValue valueWithBytes:&value objCType:@encode(YTMACEActionEdges)]];
        }
        objc_setAssociatedObject(node, YTMACEActionEdgesKey, savedEdges, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<NSValue *> *savedEdges = objc_getAssociatedObject(node, YTMACEActionEdgesKey);
    for (NSUInteger index = 0; index < edgeNames.count; index++) {
        NSString *name = edgeNames[index];
        SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@%@:",
            [name substringToIndex:1].uppercaseString, [name substringFromIndex:1]]);
        if (![style respondsToSelector:setter]) continue;
        YTMACEActionEdges value = {};
        if (collapse) {
            YTMACEActionDimension zero = {1, 0};
            value = (YTMACEActionEdges){zero, zero, zero, zero, zero, zero, zero, zero, zero};
        } else if (index < savedEdges.count) {
            [savedEdges[index] getValue:&value];
        }
        ((void (*)(id, SEL, YTMACEActionEdges))objc_msgSend)(style, setter, value);
    }
    SEL hidden = NSSelectorFromString(@"setHidden:");
    if ([node respondsToSelector:hidden]) ((void (*)(id, SEL, BOOL))objc_msgSend)(node, hidden, collapse);
    objc_setAssociatedObject(node, YTMACEActionCollapsedKey, @(collapse), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static id YTMACECellRootNode(UIView *cell) {
    SEL nodeSelector = NSSelectorFromString(@"asyncdisplaykit_node");
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:cell];
    for (NSUInteger index = 0; views.count != 0 && index < 12; index++) {
        UIView *candidate = views.firstObject;
        [views removeObjectAtIndex:0];
        if ([candidate respondsToSelector:nodeSelector]) {
            id node = ((id (*)(id, SEL))objc_msgSend)(candidate, nodeSelector);
            if (node != nil) return node;
        }
        [views addObjectsFromArray:candidate.subviews];
    }
    return nil;
}

// Returns YES when the cell is the like/dislike pill. bothHidden says whether
// the whole pill should go (left to the normal cell collapse).
static BOOL YTMACEApplyPillHiding(UIView *cell, BOOL *bothHidden) {
    if (bothHidden != NULL) *bothHidden = NO;
    id root = YTMACECellRootNode(cell);
    if (root == nil) return NO;
    id like = nil, dislike = nil;
    NSMutableArray *pending = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 40 && (like == nil || dislike == nil)) {
        id node = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        id identifier = YTMACEActionNodeGet(node, @"accessibilityIdentifier");
        if ([identifier isEqual:@"id.video.like.button"]) like = node;
        else if ([identifier isEqual:@"id.video.dislike.button"]) dislike = node;
        NSArray *subnodes = YTMACEActionNodeGet(node, @"subnodes");
        if ([subnodes isKindOfClass:NSArray.class]) [pending addObjectsFromArray:subnodes];
    }
    id pill = YTMACEActionNodeGet(like, @"supernode");
    if (like == nil || dislike == nil || pill == nil ||
        YTMACEActionNodeGet(dislike, @"supernode") != pill) return NO;
    BOOL likeHidden = YTMACEFeatureEnabled(@"YTMACE.Preference.ActionBar.LikeHidden");
    BOOL dislikeHidden = YTMACEFeatureEnabled(@"YTMACE.Preference.ActionBar.DislikeHidden");
    BOOL both = likeHidden && dislikeHidden;
    if (bothHidden != NULL) *bothHidden = both;
    // When both go, the cell itself collapses; keep the halves intact so the
    // pill comes back whole if a setting is turned off.
    BOOL hideLike = likeHidden && !both;
    BOOL hideDislike = dislikeHidden && !both;
    BOOL changed = NO;
    changed |= YTMACEActionNodeCollapse(like, hideLike);
    changed |= YTMACEActionNodeCollapse(dislike, hideDislike);
    NSArray *children = YTMACEActionNodeGet(pill, @"subnodes");
    if ([children isKindOfClass:NSArray.class]) {
        for (id child in children) {
            if (child == like || child == dislike) continue;
            changed |= YTMACEActionNodeCollapse(child, hideLike || hideDislike);
        }
    }
    if (changed) YTMACEActionNodeRelayout(pill);
    return YES;
}

// The first cell (the like/dislike pill) carries the row's leading inset
// inside itself. When it collapses, the next visible cell should keep it.
static CGFloat YTMACECellLeadingInset(UIView *cell) {
    id node = YTMACECellRootNode(cell);
    for (NSUInteger depth = 0; node != nil && depth < 2; depth++) {
        NSArray *subnodes = YTMACEActionNodeGet(node, @"subnodes");
        node = [subnodes isKindOfClass:NSArray.class] ? subnodes.firstObject : nil;
    }
    if (node == nil || ![node respondsToSelector:@selector(frame)]) return 0.0;
    CGFloat inset = ((CGRect (*)(id, SEL))objc_msgSend)(node, @selector(frame)).origin.x;
    return inset > 0.5 && inset <= 32.0 ? inset : 0.0;
}

extern "C" void YTMACENoteActionBarButtons(NSArray<NSString *> *names);

// Which action bar this device gets, for the editor's mock: "fixed" (the
// iPhone row of icons) or "chips" (the scrolling row of chips).
static void YTMACENoteActionBarLayout(NSString *kind) {
    static NSString *noted;
    // The fixed row wins if both show up in one launch.
    if ([noted isEqualToString:kind] || [noted isEqualToString:@"fixed"]) return;
    noted = kind;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *key = @"YTMACE.State.ActionBarLayout";
    if (![[defaults stringForKey:key] isEqualToString:kind]) [defaults setObject:kind forKey:key];
}

static void YTMACEASCollectionViewLayout(UICollectionView *receiver,
                                          SEL selector) {
    if (OriginalASCollectionViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalASCollectionViewLayout)(receiver, selector);
    }
    if (receiver.window == nil) return;
    CGFloat height = CGRectGetHeight(receiver.bounds);
    if (height < 36.0 || height > 68.0) return;
    static BOOL notedChips;
    if (!notedChips) {
        for (UICollectionViewCell *cell in receiver.visibleCells) {
            for (NSString *identifier in YTMACEActionButtonIdentifiers(cell)) {
                if ([identifier containsString:@"like.button"]) notedChips = YES;
            }
        }
        if (notedChips) YTMACENoteActionBarLayout(@"chips");
    }
    if (notedChips) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (UICollectionViewCell *cell in receiver.visibleCells) {
            for (NSString *preference in YTMACEActionPreferencesInCell(cell)) {
                NSString *name = [[preference componentsSeparatedByString:@"."].lastObject
                    stringByReplacingOccurrencesOfString:@"Hidden" withString:@""];
                if (name.length != 0) [names addObject:name];
            }
        }
        YTMACENoteActionBarButtons(names);
    }
    if (!YTMACEAnyActionPreferenceEnabled()) return;

    NSArray<UICollectionViewCell *> *visible = [receiver.visibleCells
        sortedArrayUsingComparator:^NSComparisonResult(UICollectionViewCell *left,
                                                       UICollectionViewCell *right) {
            NSIndexPath *leftPath = [receiver indexPathForCell:left];
            NSIndexPath *rightPath = [receiver indexPathForCell:right];
            if (leftPath != nil && rightPath != nil) {
                return [leftPath compare:rightPath];
            }
            CGFloat leftX = CGRectGetMinX(left.frame);
            CGFloat rightX = CGRectGetMinX(right.frame);
            if (leftX < rightX) return NSOrderedAscending;
            if (leftX > rightX) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    if (visible.count == 0) return;

    static NSUInteger layoutLogged = 0;
    CGFloat removedWidth = 0.0;
    NSUInteger matchedCells = 0;
    CGFloat leadingInset = 0.0;
    BOOL seenVisibleCell = NO;
    NSUInteger cellIndex = 0;
    for (UICollectionViewCell *cell in visible) {
        CGRect frame = cell.frame;
        NSArray<NSString *> *cellButtons = YTMACEActionButtonIdentifiers(cell);
        if (layoutLogged < 80 && cellButtons.count != 0) {
            layoutLogged++;
        }
        frame.origin.x -= removedWidth;
        BOOL pillBothHidden = NO;
        BOOL pill = YTMACEApplyPillHiding(cell, &pillBothHidden);
        NSSet<NSString *> *preferences = YTMACEActionPreferencesInCell(cell);
        if (pill && !pillBothHidden) {
            // Yoga already resized the pill; undo any old frame changes.
            preferences = [NSSet set];
            cell.hidden = NO;
            cell.userInteractionEnabled = YES;
            cell.clipsToBounds = NO;
            cell.contentView.clipsToBounds = NO;
        }
        if (preferences.count != 0) {
            matchedCells++;
            NSUInteger hiddenCount = 0;
            for (NSString *preference in preferences) {
                if (YTMACEFeatureEnabled(preference)) hiddenCount++;
            }
            if (hiddenCount != 0) {
                CGFloat oldWidth = CGRectGetWidth(frame);
                CGFloat measuredTotal = 0.0;
                CGFloat measuredLeading = 0.0;
                NSUInteger visibleButtons = 0;
                YTMACEHiddenActionWidths(cell, &measuredTotal,
                                         &measuredLeading, &visibleButtons,
                                         NULL, NULL);
                CGFloat newWidth = oldWidth;
                BOOL collapse = visibleButtons == 0;
                BOOL trailingOnly = measuredLeading <= 0.5 &&
                    measuredTotal > 0.5;
                if (collapse) {
                    newWidth = 0.0;
                } else if (trailingOnly) {
                    newWidth = floor(MAX(0.0, oldWidth - measuredTotal));
                }
                if (layoutLogged < 80) {
                    layoutLogged++;
                }
                removedWidth += oldWidth - newWidth;
                frame.size.width = newWidth;
                cell.hidden = collapse;
                cell.userInteractionEnabled = !collapse;
                cell.clipsToBounds = trailingOnly && !collapse;
                cell.contentView.clipsToBounds = cell.clipsToBounds;
                cell.contentView.transform = CGAffineTransformIdentity;
            } else {
                cell.hidden = NO;
                cell.userInteractionEnabled = YES;
                cell.clipsToBounds = NO;
                cell.contentView.clipsToBounds = NO;
                cell.contentView.transform = CGAffineTransformIdentity;
            }
        }
        if (cellIndex == 0) leadingInset = YTMACECellLeadingInset(cell);
        if (!seenVisibleCell && !cell.hidden && CGRectGetWidth(frame) > 0.5) {
            seenVisibleCell = YES;
            if (cellIndex > 0 && leadingInset > 0.0 && removedWidth >= leadingInset) {
                frame.origin.x += leadingInset;
                removedWidth -= leadingInset;
            }
        }
        cellIndex++;
        cell.frame = frame;
    }

    if (matchedCells == 0 || removedWidth <= 0.0) return;

    CGSize contentSize = receiver.contentSize;
    contentSize.width = MAX(CGRectGetWidth(receiver.bounds),
                            contentSize.width - removedWidth);
    receiver.contentSize = contentSize;
}

static BOOL YTMACEEnsureActionCollectionLayoutHook(void) {
    if (OriginalASCollectionViewLayout != NULL) return YES;
    BOOL installed = YTMACEInstallInstanceHook(
        @"ASCollectionView", @"layoutSubviews",
        (IMP)YTMACEASCollectionViewLayout,
        &OriginalASCollectionViewLayout);
    if (installed && OriginalASCollectionViewLayout != NULL) return YES;
    return NO;
}

static void YTMACEScheduleStructuralActionHook(void) {
    NSArray<NSNumber *> *delays =
        @[@0.0, @0.5, @1.5, @3.0, @6.0, @9.0, @12.0, @18.0];
    for (NSNumber *delay in delays) {
        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW,
                          (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
            dispatch_get_main_queue(),
            ^{
                YTMACEEnsureStructuralActionHook();
                YTMACEEnsureActionCellControllerHooks();
                YTMACEEnsureActionCollectionLayoutHook();
            }
        );
    }
}

static UICollectionView *YTMACEActionCollectionView(UIView *view) {
    for (UIView *candidate = view; candidate != nil; candidate = candidate.superview) {
        if ([candidate isKindOfClass:UICollectionView.class]) {
            return (UICollectionView *)candidate;
        }
    }
    return nil;
}

static void YTMACERefreshActionCollection(UIView *view) {
    if (!YTMACEEnsureActionCellControllerHooks()) return;
    UICollectionView *collectionView = YTMACEActionCollectionView(view);
    if (collectionView == nil || objc_getAssociatedObject(
            collectionView, YTMACEActionLayoutRefreshAssociation) != nil) {
        return;
    }
    objc_setAssociatedObject(collectionView,
                             YTMACEActionLayoutRefreshAssociation,
                             @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    dispatch_async(dispatch_get_main_queue(), ^{
        [collectionView.collectionViewLayout invalidateLayout];
        [collectionView reloadData];
        [collectionView layoutIfNeeded];
    });
}

static BOOL YTMACEIsActionButtonIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *lower = identifier.lowercaseString;
    if (![lower hasPrefix:@"id."]) return NO;
    return [lower containsString:@"button"];
}

static NSArray<NSString *> *YTMACEActionButtonIdentifiers(UIView *view) {
    NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:view];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 160) {
        UIView *node = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        if (YTMACEIsActionButtonIdentifier(node.accessibilityIdentifier)) {
            [found addObject:node.accessibilityIdentifier];
        }
        [pending addObjectsFromArray:node.subviews];
    }
    return found.array;
}

static void YTMACEHostCellCollapse(UIView *cell) {
    CGRect frame = cell.frame;
    if (frame.size.height == 0.0 && cell.hidden) return;
    frame.size.height = 0.0;
    cell.frame = frame;
    cell.hidden = YES;
    cell.userInteractionEnabled = NO;
    for (UIView *ancestor = cell.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:UICollectionView.class]) {
            [((UICollectionView *)ancestor).collectionViewLayout invalidateLayout];
            break;
        }
    }
}

static void YTMACECollapseHostCell(UIView *view) {
    if (view == nil) return;
    UIView *cell = view;
    while (cell != nil &&
           ![cell isKindOfClass:UICollectionViewCell.class] &&
           ![NSStringFromClass([cell class]) hasSuffix:@"CollectionViewCell"]) {
        cell = cell.superview;
    }
    view.hidden = YES;
    if (cell == nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [view removeFromSuperview];
        });
        return;
    }
    BOOL associated = [objc_getAssociatedObject(
        cell, YTMACEHostCellAssociation) boolValue];
    objc_setAssociatedObject(cell, YTMACEHostCellAssociation, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!associated) atomic_fetch_add(&YTMACEHostCellCount, 1);
    YTMACEHostCellCollapse(cell);
}

static void YTMACEHostCellLayout(UIView *receiver, SEL selector) {
    if (OriginalContentHostCellLayout != NULL) {
        ((void (*)(id, SEL))OriginalContentHostCellLayout)(receiver, selector);
    }
    if (atomic_load(&YTMACEHostCellCount) == 0) return;
    if ([objc_getAssociatedObject(receiver, YTMACEHostCellAssociation) boolValue]) {
        YTMACEHostCellCollapse(receiver);
    }
}

static void YTMACERestoreHiddenView(UIView *view) {
    NSNumber *baseline = objc_getAssociatedObject(
        view, YTMACEContentHiddenAssociation);
    if (baseline == nil) return;
    view.hidden = NO;
    view.userInteractionEnabled = YES;
    objc_setAssociatedObject(view,
                             YTMACEContentHiddenAssociation,
                             nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSUInteger YTMACESizableChildCount(UIView *view) {
    NSUInteger count = 0;
    for (UIView *child in view.subviews) {
        if (child.hidden) continue;
        if (CGRectGetWidth(child.bounds) >= 40.0 &&
            CGRectGetHeight(child.bounds) >= 28.0) {
            count++;
        }
    }
    return count;
}

static void YTMACEActionCellPrepareForReuse(UIView *receiver, SEL selector) {
    if ([objc_getAssociatedObject(receiver, YTMACEHostCellAssociation) boolValue]) {
        objc_setAssociatedObject(receiver, YTMACEHostCellAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        atomic_fetch_sub(&YTMACEHostCellCount, 1);
        receiver.hidden = NO;
        receiver.userInteractionEnabled = YES;
    }
    NSNumber *baseline = objc_getAssociatedObject(
        receiver, YTMACEContentHiddenAssociation);
    if (baseline != nil) {
        receiver.hidden = NO;
        receiver.userInteractionEnabled = YES;
        objc_setAssociatedObject(receiver,
                                 YTMACEContentHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (OriginalActionCellPrepareForReuse != NULL) {
        ((void (*)(id, SEL))OriginalActionCellPrepareForReuse)(receiver, selector);
    }
}

static NSString *YTMACEBarSlotPreference(UIView *slot) {
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:slot];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 40) {
        UIView *node = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        NSString *identifier = node.accessibilityIdentifier;
        if (YTMACEIsActionButtonIdentifier(identifier)) {
            NSString *preference =
                YTMACEPreferenceForButtonIdentifier(identifier);
            if (preference.length != 0) return preference;
        }
        if (node.accessibilityLabel.length != 0) {
            [labels addObject:node.accessibilityLabel.lowercaseString];
        }
        [pending addObjectsFromArray:node.subviews];
    }
    NSString *icon = YTMACEIconPreferenceInView(slot);
    if (icon.length != 0) return icon;
    NSString *joined = [labels componentsJoinedByString:@" "];
    if (joined.length == 0) return nil;
    NSArray<NSArray<NSString *> *> *rules = @[
        @[@"YTMACE.Preference.ActionBar.DislikeHidden", @"dislike"],
        @[@"YTMACE.Preference.ActionBar.ShareHidden", @"share"],
        @[@"YTMACE.Preference.ActionBar.DownloadHidden", @"download"],
        @[@"YTMACE.Preference.ActionBar.SaveHidden", @"save"],
        @[@"YTMACE.Preference.ActionBar.ClipHidden", @"clip"],
        @[@"YTMACE.Preference.ActionBar.RemixHidden", @"remix"],
        @[@"YTMACE.Preference.ActionBar.ThanksHidden", @"thanks"],
        @[@"YTMACE.Preference.ActionBar.HypeHidden", @"hype"],
        @[@"YTMACE.Preference.ActionBar.ReportHidden", @"report"],
        @[@"YTMACE.Preference.ActionBar.AskHidden", @"ask"],
        @[@"YTMACE.Preference.ActionBar.OverflowHidden", @"overflow"],
        @[@"YTMACE.Preference.ActionBar.LikeHidden", @"like"]
    ];
    for (NSArray<NSString *> *rule in rules) {
        for (NSUInteger index = 1; index < rule.count; index++) {
            if ([joined containsString:rule[index]]) return rule.firstObject;
        }
    }
    return nil;
}

static void YTMACEFixedBarLayoutSubviews(UIView *receiver, SEL selector) {
    if (OriginalFixedBarLayout != NULL) {
        ((void (*)(id, SEL))OriginalFixedBarLayout)(receiver, selector);
    }
    CGFloat height = CGRectGetHeight(receiver.bounds);
    if (height < 36.0 || height > 68.0) return;
    NSArray<UIView *> *slots = receiver.subviews;
    if (slots.count < 3 || slots.count > 10) return;
    NSString *identifier = receiver.accessibilityIdentifier;
    if (![identifier containsString:@"non_scrollable_action_bar"]) return;
    YTMACENoteActionBarLayout(@"fixed");
    NSArray *order = YTMACEPreferenceObject(@"YTMACE.Preference.ActionBar.Order");
    if (![order isKindOfClass:NSArray.class]) order = nil;
    if (!YTMACEAnyActionPreferenceEnabled() && order.count == 0) return;

    CGFloat barWidth = CGRectGetWidth(receiver.bounds);
    if (barWidth <= 0.0) return;
    // Buttons that didn't fit are zero wide (they're in ⋯); only the
    // laid-out ones count.
    NSMutableArray<UIView *> *laidOut = [NSMutableArray array];
    CGFloat naturalSlot = 0.0;
    for (UIView *slot in slots) {
        if (CGRectGetWidth(slot.frame) < 1.0) continue;
        [laidOut addObject:slot];
        naturalSlot = MAX(naturalSlot, CGRectGetWidth(slot.frame));
    }
    if (laidOut.count == 0) return;
    slots = laidOut;
    // ⋯ items moved into the bar (ActionBarModel.mm) are menu rows with 16pt
    // side padding; a bar button's icon sits about 8.5pt in.
    for (UIView *slot in slots) {
        NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:slot];
        for (NSUInteger visited = 0; pending.count != 0 && visited < 12; visited++) {
            UIView *view = pending.firstObject;
            [pending removeObjectAtIndex:0];
            if ([view.accessibilityIdentifier isEqualToString:@"id.elements.list_item"]) {
                id node = YTMACEActionNodeGet(view, @"asyncdisplaykit_node");
                id style = YTMACEActionNodeGet(node, @"style");
                SEL getter = NSSelectorFromString(@"padding"), setter = NSSelectorFromString(@"setPadding:");
                if ([style respondsToSelector:getter] && [style respondsToSelector:setter]) {
                    YTMACEActionEdges padding = ((YTMACEActionEdges (*)(id, SEL))objc_msgSend)(style, getter);
                    if (padding.horizontal.unit == 1 && padding.horizontal.value > 9.0) {
                        padding.horizontal.value = 8.5;
                        ((void (*)(id, SEL, YTMACEActionEdges))objc_msgSend)(style, setter, padding);
                        YTMACEActionNodeRelayout(node);
                    }
                }
                break;
            }
            [pending addObjectsFromArray:view.subviews];
        }
    }
    NSMutableArray<UIView *> *keep = [NSMutableArray array];
    NSMapTable<UIView *, NSString *> *names = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray<NSString *> *trace = [NSMutableArray array];
    for (UIView *slot in slots) {
        NSString *preference = YTMACEBarSlotPreference(slot);
        BOOL hidden = preference.length != 0 &&
            YTMACEFeatureEnabled(preference);
        [trace addObject:[NSString stringWithFormat:@"%@%@",
            preference.length == 0 ? @"-"
                : [preference componentsSeparatedByString:@"."].lastObject,
            hidden ? @"!" : @""]];
        if (!hidden) [keep addObject:slot];
        // "YTMACE.Preference.ActionBar.LikeHidden" -> "Like"
        NSString *name = [[preference componentsSeparatedByString:@"."].lastObject
            stringByReplacingOccurrencesOfString:@"Hidden" withString:@""];
        if (name.length != 0) [names setObject:name forKey:slot];
        // Hide here too: a button matched by its icon name may only be
        // recognised after the other hiding paths have already run.
        slot.hidden = hidden;
        slot.userInteractionEnabled = !hidden;
    }
    if (keep.count == 0 || (keep.count == slots.count && order.count == 0)) return;

    // Saved order first; buttons the order doesn't name keep YouTube's order
    // after them. Slots we can't name (⋯ items the model already moved into
    // place) stay where they are; only the named ones swap among themselves.
    if (order.count != 0) {
        NSMutableArray<UIView *> *named = [NSMutableArray array];
        NSMutableIndexSet *namedPositions = [NSMutableIndexSet indexSet];
        for (NSUInteger index = 0; index < keep.count; index++) {
            // ⋯ stays where YouTube put it, at the end.
            NSString *name = [names objectForKey:keep[index]];
            if (name == nil || [name isEqualToString:@"Overflow"]) continue;
            [named addObject:keep[index]];
            [namedPositions addIndex:index];
        }
        NSArray<UIView *> *natural = [named copy];
        [named sortUsingComparator:^NSComparisonResult(UIView *left, UIView *right) {
            NSUInteger leftRank = [order indexOfObject:[names objectForKey:left] ?: @""];
            NSUInteger rightRank = [order indexOfObject:[names objectForKey:right] ?: @""];
            if (leftRank == NSNotFound) leftRank = order.count + [natural indexOfObject:left];
            if (rightRank == NSNotFound) rightRank = order.count + [natural indexOfObject:right];
            if (leftRank < rightRank) return NSOrderedAscending;
            if (leftRank > rightRank) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        [keep replaceObjectsAtIndexes:namedPositions withObjects:named];
    }

    // Keep YouTube's slot width and pack the remaining buttons to the right
    // edge, instead of stretching them across the whole bar.
    CGFloat x = barWidth - (CGFloat)keep.count * naturalSlot;
    for (UIView *slot in keep) {
        CGRect frame = slot.frame;
        frame.size.width = naturalSlot;
        frame.origin.x = x;
        x += naturalSlot;
        slot.frame = frame;
    }

    static NSTimeInterval lastLog = 0.0;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    static NSString *lastTrace = nil;
    NSMutableArray<NSString *> *final = [NSMutableArray array];
    for (UIView *slot in keep) [final addObject:[names objectForKey:slot] ?: @"?"];
    NSString *line = [NSString stringWithFormat:@"fixed slots=%@ final=%@ order=%@",
        [trace componentsJoinedByString:@","], [final componentsJoinedByString:@","],
        [order componentsJoinedByString:@","]];
    if (now - lastLog > 2.0 || ![line isEqualToString:lastTrace]) {
        lastLog = now;
        lastTrace = line;
        YTMACEDebugLog(@"actionbar", @"%@", line);
    }
}

static void YTMACEEnsureFixedBarHook(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        YTMACEInstallInstanceHook(
            @"_ASDisplayView",
            @"layoutSubviews",
            (IMP)YTMACEFixedBarLayoutSubviews,
            &OriginalFixedBarLayout
        );
    });
}

static void YTMACEEnsureActionCellReuseHook(void) {
    YTMACEEnsureIconNameHooks();
    YTMACEEnsureFixedBarHook();
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        YTMACEInstallInstanceHook(
            @"_ASCollectionViewCell",
            @"layoutSubviews",
            (IMP)YTMACEHostCellLayout,
            &OriginalContentHostCellLayout
        );
        YTMACEInstallInstanceHook(
            @"_ASCollectionViewCell",
            @"prepareForReuse",
            (IMP)YTMACEActionCellPrepareForReuse,
            &OriginalActionCellPrepareForReuse
        );
    });
}

static UIView *YTMACEActionContainer(UIView *view) {
    if (YTMACEIsActionButtonIdentifier(view.accessibilityIdentifier)) {
        return view;
    }
    UIView *candidate = view;
    UIView *best = view;
    for (NSUInteger index = 0; candidate.superview != nil && index < 7; index++) {
        UIView *parent = candidate.superview;
        NSArray<NSString *> *buttons = YTMACEActionButtonIdentifiers(parent);
        NSUInteger sizable = YTMACESizableChildCount(parent);
        if ([parent isKindOfClass:UIStackView.class]) {
            YTMACERestoreHiddenView(parent);
            best = candidate;
            break;
        }
        CGFloat width = CGRectGetWidth(parent.bounds);
        CGFloat height = CGRectGetHeight(parent.bounds);
        if (width <= 0.0 || height <= 0.0) {
            break;
        }
        if (width > 180.0 || height > 130.0) {
            break;
        }
        if (buttons.count > 1 || sizable > 1) {
            YTMACERestoreHiddenView(parent);
            break;
        }
        best = parent;
        candidate = parent;
    }
    return best;
}

static void YTMACECompactFixedActionGroup(UIView *target) {
    UIView *group = target.superview;
    if (group == nil || CGRectGetHeight(group.bounds) < 40.0 ||
        CGRectGetHeight(group.bounds) > 56.0 ||
        CGRectGetWidth(group.bounds) < 160.0 ||
        CGRectGetWidth(group.bounds) > 260.0) {
        return;
    }
    if (objc_getAssociatedObject(group,
            YTMACEActionGroupCompactAssociation) != nil) {
        return;
    }
    objc_setAssociatedObject(group,
                             YTMACEActionGroupCompactAssociation,
                             @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakGroup = group;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *strongGroup = weakGroup;
        if (strongGroup == nil) return;
        NSArray<UIView *> *slots = [strongGroup.subviews
            filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
                ^BOOL(UIView *view, __unused NSDictionary *bindings) {
                    CGFloat width = CGRectGetWidth(view.frame);
                    CGFloat height = CGRectGetHeight(view.frame);
                    return width >= 32.0 && width <= 56.0 &&
                           height >= 40.0 && height <= 56.0;
                }]];
        slots = [slots sortedArrayUsingComparator:
            ^NSComparisonResult(UIView *left, UIView *right) {
                CGFloat leftX = CGRectGetMinX(left.frame);
                CGFloat rightX = CGRectGetMinX(right.frame);
                if (leftX < rightX) return NSOrderedAscending;
                if (leftX > rightX) return NSOrderedDescending;
                return NSOrderedSame;
            }];
        if (slots.count < 3) {
            objc_setAssociatedObject(strongGroup,
                                     YTMACEActionGroupCompactAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        CGFloat cursor = CGRectGetMinX(slots.firstObject.frame);
        for (UIView *slot in slots) {
            if (slot.hidden || slot.alpha <= 0.01) continue;
            CGRect frame = slot.frame;
            frame.origin.x = cursor;
            slot.frame = frame;
            cursor += CGRectGetWidth(frame);
        }
        objc_setAssociatedObject(strongGroup,
                                 YTMACEActionGroupCompactAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    });
}

static NSArray *YTMACEFilterActionButtons(id receiver, SEL selector,
                                           IMP original) {
    NSArray *items = original == NULL ? nil :
        ((id (*)(id, SEL))original)(receiver, selector);
    if (![items isKindOfClass:NSArray.class] || items.count == 0) return items;
    if (!YTMACEAnyActionPreferenceEnabled()) return items;
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:items.count];
    for (id item in items) {
        NSString *preference = YTMACEActionPreference(item);
        if (preference.length != 0 && YTMACEFeatureEnabled(preference)) continue;
        [filtered addObject:item];
    }
    return filtered.count == items.count ? items : filtered;
}

static void YTMACEActionViewDidMove(UIView *receiver, SEL selector) {
    if (OriginalActionViewDidMove != NULL) {
        ((void (*)(id, SEL))OriginalActionViewDidMove)(receiver, selector);
    }
}

static void YTMACEActionsViewDidMove(UIView *receiver, SEL selector) {
    if (OriginalActionsViewDidMove != NULL) {
        ((void (*)(id, SEL))OriginalActionsViewDidMove)(receiver, selector);
    }
}

static void YTMACEActionCellDidMove(UIView *receiver, SEL selector) {
    if (OriginalActionCellDidMove != NULL) {
        ((void (*)(id, SEL))OriginalActionCellDidMove)(receiver, selector);
    }
}

#define YTMACE_ACTION_WRAPPER(name, storage) \
static NSArray *name(id receiver, SEL selector) { \
    return YTMACEFilterActionButtons(receiver, selector, storage); \
}

YTMACE_ACTION_WRAPPER(YTMACEScrollableActionButtonsArray, OriginalScrollableActionButtonsArray)
YTMACE_ACTION_WRAPPER(YTMACEScrollableActionBarButtonsArray, OriginalScrollableActionBarButtonsArray)
YTMACE_ACTION_WRAPPER(YTMACEScrollableButtonsArray, OriginalScrollableButtonsArray)
YTMACE_ACTION_WRAPPER(YTMACEScrollableActionsArray, OriginalScrollableActionsArray)
YTMACE_ACTION_WRAPPER(YTMACEActionButtonsArray, OriginalActionButtonsArray)
YTMACE_ACTION_WRAPPER(YTMACEActionBarButtonsArray, OriginalActionBarButtonsArray)
YTMACE_ACTION_WRAPPER(YTMACEButtonsArray, OriginalButtonsArray)
YTMACE_ACTION_WRAPPER(YTMACEActionsArray, OriginalActionsArray)

static id YTMACEContentValue(id object, NSString *key) {
    if (object == nil || key.length == 0) {
        return nil;
    }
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

static BOOL YTMACEClassContains(id object, NSArray<NSString *> *needles);


/// Field names on `cls` whose name matches something we filter, paired with the
/// generated -has<Field> selector. Computed once per class.



static const void *YTMACEStructuralTokenAssociation =
    &YTMACEStructuralTokenAssociation;




static const void *YTMACEClassTokenAssociation = &YTMACEClassTokenAssociation;

static NSString *YTMACEClassToken(id object) {
    if (object == nil) return @"";
    NSString *cached = objc_getAssociatedObject(object,
                                                YTMACEClassTokenAssociation);
    if (cached != nil) return cached;
    NSString *value = NSStringFromClass([object class]).lowercaseString;
    if (value == nil) value = @"";
    objc_setAssociatedObject(object, YTMACEClassTokenAssociation, value,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    return value;
}

__attribute__((unused))
static BOOL YTMACEClassLooksLikeContainer(id object) {
    NSString *token = YTMACEClassToken(object);
    return [token containsString:@"shelfrenderer"] ||
           [token containsString:@"richsectionrenderer"] ||
           [token containsString:@"itemsectionrenderer"] ||
           [token containsString:@"richshelfrenderer"] ||
           [token containsString:@"sectionrenderer"] ||
           [token containsString:@"elementrenderer"];
}

static BOOL YTMACEClassContains(id object, NSArray<NSString *> *needles) {
    NSString *token = YTMACEClassToken(object);
    if (token.length == 0) return NO;
    for (NSString *needle in needles) {
        if ([token containsString:needle]) return YES;
    }
    return NO;
}

__attribute__((unused))
static BOOL YTMACEChildClassContains(id section, NSArray<NSString *> *needles) {
    NSArray *entries = YTMACEContentValue(section, @"contentsArray");
    if ([entries isKindOfClass:NSArray.class]) {
        for (id entry in entries) {
            if (YTMACEClassContains(entry, needles)) return YES;
        }
    }
    return NO;
}

static const NSUInteger YTMACEFeedChildScanLimit = 64;

static _Atomic BOOL YTMACEFeedHideShorts = NO;
static _Atomic BOOL YTMACEFeedKeepHomeShorts = NO;
static _Atomic BOOL YTMACEFeedKeepSubsShorts = NO;
static _Atomic BOOL YTMACEFeedKeepSearchShorts = NO;
static _Atomic BOOL YTMACEFeedKeepChannelShorts = NO;
static _Atomic BOOL YTMACEFeedHideProducts = NO;
static _Atomic BOOL YTMACEFeedHideCommunity = NO;
static _Atomic BOOL YTMACEFeedHideHorizontalShelves = NO;
static _Atomic BOOL YTMACEFeedHideMixes = NO;
static _Atomic BOOL YTMACEFeedHideHomeLive = NO;
static _Atomic BOOL YTMACEFeedHidePlayables = NO;
static _Atomic BOOL YTMACEFeedHideAIBlock = NO;
static _Atomic BOOL YTMACEFeedHideAIWarn = NO;
static _Atomic BOOL YTMACEFeedHideAny = NO;
static _Atomic BOOL YTMACEFeedActionHideAny = NO;
static _Atomic BOOL YTMACEContentHideAny = NO;

static void YTMACEFeedRefreshFlags(void) {
    BOOL hideShorts =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.FeedHidden");
    BOOL hideProducts =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden");
    BOOL hideCommunity =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.CommunityPostsHidden");
    BOOL hideHorizontalShelves =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HorizontalShelvesHidden");
    BOOL hideMixes =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.MixesHidden");
    BOOL hideHomeLive =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeLiveHidden");
    BOOL hidePlayables =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.PlayablesHidden");
    BOOL hideAIBlock = YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.AIChannelsHidden");
    BOOL hideAIWarn = YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.SuspectedAIChannelsHidden");
    if (hideAIBlock || hideAIWarn) YTMACEAiSListRefreshIfStale();
    BOOL hideAny = (hideShorts || hideProducts || hideHomeLive ||
        hideCommunity || hideHorizontalShelves || hideMixes || hidePlayables || hideAIBlock || hideAIWarn);
    BOOL actionHideAny = YTMACEAnyActionPreferenceEnabled();
    BOOL contentHideAny = (hideAny ||
        actionHideAny ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentsHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentPreviewsHidden") ||
        YTMACEShortsSuggestionPillHidden() ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentGuidelinesHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.TopicsHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Privacy.SearchHistoryDisabled") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Ads.PremiumPromosHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.App.UpdatePromptHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.SuggestedVideosHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ContinueWatchingDisabled") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.PauseCardHidden") ||
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.StickerAdsHidden"));
    atomic_store(&YTMACEFeedHideShorts, hideShorts);
    atomic_store(&YTMACEFeedKeepHomeShorts,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.HomeKept"));
    atomic_store(&YTMACEFeedKeepSubsShorts,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.SubscriptionsKept"));
    atomic_store(&YTMACEFeedKeepSearchShorts,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.SearchKept"));
    atomic_store(&YTMACEFeedKeepChannelShorts,
        YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.ChannelsKept"));
    atomic_store(&YTMACEFeedHideProducts, hideProducts);
    atomic_store(&YTMACEFeedHideCommunity, hideCommunity);
    atomic_store(&YTMACEFeedHideHorizontalShelves, hideHorizontalShelves);
    atomic_store(&YTMACEFeedHideMixes, hideMixes);
    atomic_store(&YTMACEFeedHideHomeLive, hideHomeLive);
    atomic_store(&YTMACEFeedHidePlayables, hidePlayables);
    atomic_store(&YTMACEFeedHideAIBlock, hideAIBlock);
    atomic_store(&YTMACEFeedHideAIWarn, hideAIWarn);
    atomic_store(&YTMACEFeedHideAny, hideAny);
    atomic_store(&YTMACEFeedActionHideAny, actionHideAny);
    atomic_store(&YTMACEContentHideAny, contentHideAny);
}

static void YTMACEFeedScheduleRefresh(void) {
    static BOOL pending = NO;
    if (pending) return;
    pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        pending = NO;
        YTMACEFeedRefreshFlags();
    });
}

static void YTMACEFeedEnsureFlagObserver(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        YTMACEFeedRefreshFlags();
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:YTMACEPreferencesDidChangeNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *note) {
                            YTMACEFeedScheduleRefresh();
                        }];
        [center addObserverForName:UIApplicationWillEnterForegroundNotification
                            object:nil
                             queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *note) {
                            YTMACEFeedScheduleRefresh();
                        }];
    });
}

static SEL YTMACESelContentsArray;
static SEL YTMACESelItemsArray;
static SEL YTMACESelContent;
static SEL YTMACESelElementRenderer;
static SEL YTMACESelShelfRenderer;
static SEL YTMACESelHorizontalListRenderer;
static SEL YTMACESelItemSectionRenderer;
static SEL YTMACESelExpandedShelfContentsRenderer;
static SEL YTMACESelElementIdentifier;
static SEL YTMACESelSharedElementIdentifier;
static SEL YTMACESelData;
static SEL YTMACESelHasReelItemRenderer;
static SEL YTMACESelHasMerchShelfRenderer;
static SEL YTMACESelHasMerchItemRenderer;
static SEL YTMACESelHasCommunity[5];
static SEL YTMACESelHasGame[2];
static SEL YTMACEFeedContainerSels[8];

static void YTMACEFeedInitSels(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        YTMACESelContentsArray = @selector(contentsArray);
        YTMACESelItemsArray = @selector(itemsArray);
        YTMACESelContent = @selector(content);
        YTMACESelElementRenderer = @selector(elementRenderer);
        YTMACESelShelfRenderer = @selector(shelfRenderer);
        YTMACESelHorizontalListRenderer = @selector(horizontalListRenderer);
        YTMACESelItemSectionRenderer = @selector(itemSectionRenderer);
        YTMACESelExpandedShelfContentsRenderer =
            @selector(expandedShelfContentsRenderer);
        YTMACESelElementIdentifier = @selector(elementIdentifier);
        YTMACESelSharedElementIdentifier = @selector(sharedElementIdentifier);
        YTMACESelData = @selector(data);
        YTMACESelHasReelItemRenderer = @selector(hasReelItemRenderer);
        YTMACESelHasMerchShelfRenderer =
            @selector(hasMerchandiseShelfRenderer);
        YTMACESelHasMerchItemRenderer =
            @selector(hasMerchandiseItemRenderer);
        YTMACESelHasCommunity[0] =
            @selector(hasCommunityPostSectionRenderer);
        YTMACESelHasCommunity[1] = @selector(hasCommunityPost);
        YTMACESelHasCommunity[2] =
            @selector(hasBackstagePostElementRenderer);
        YTMACESelHasCommunity[3] = @selector(hasPostsContainerRenderer);
        YTMACESelHasCommunity[4] =
            @selector(hasChannelPostBulletinRenderer);
        YTMACESelHasGame[0] = @selector(hasGameCardRenderer);
        YTMACESelHasGame[1] = @selector(hasGameDetailsRenderer);
        YTMACEFeedContainerSels[0] = YTMACESelContentsArray;
        YTMACEFeedContainerSels[1] = YTMACESelItemsArray;
        YTMACEFeedContainerSels[2] = YTMACESelContent;
        YTMACEFeedContainerSels[3] = YTMACESelElementRenderer;
        YTMACEFeedContainerSels[4] = YTMACESelShelfRenderer;
        YTMACEFeedContainerSels[5] = YTMACESelHorizontalListRenderer;
        YTMACEFeedContainerSels[6] = YTMACESelItemSectionRenderer;
        YTMACEFeedContainerSels[7] =
            YTMACESelExpandedShelfContentsRenderer;
    });
}

static inline BOOL YTMACEFastHasSel(id object, SEL selector) {
    if (object == nil || selector == NULL) return NO;
    if (![object respondsToSelector:selector]) return NO;
    @try {
        return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static inline BOOL YTMACEFastHasAnySel(id object, SEL *selectors,
                                       NSUInteger count) {
    for (NSUInteger i = 0; i < count; i++) {
        if (YTMACEFastHasSel(object, selectors[i])) return YES;
    }
    return NO;
}

static inline id YTMACEFastChildSel(id object, SEL selector) {
    if (object == nil || selector == NULL) return nil;
    if (![object respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSArray *YTMACEFastContents(id object) {
    if (object == nil) return nil;
    YTMACEFeedInitSels();
    id value = YTMACEFastChildSel(object, YTMACESelContentsArray);
    return [value isKindOfClass:NSArray.class] ? value : nil;
}

static BOOL YTMACEFastEntryMatchesSel(id entry,
                                      SEL *flags, NSUInteger flagCount,
                                      NSArray<NSString *> *classes) {
    if (entry == nil) return NO;
    if (classes != nil && YTMACEClassContains(entry, classes)) return YES;
    if (flags != NULL && flagCount != 0 &&
        YTMACEFastHasAnySel(entry, flags, flagCount)) {
        return YES;
    }
    id nested = YTMACEFastChildSel(entry, YTMACESelElementRenderer);
    if (nested != nil && nested != entry) {
        if (classes != nil && YTMACEClassContains(nested, classes)) return YES;
        if (flags != NULL && flagCount != 0 &&
            YTMACEFastHasAnySel(nested, flags, flagCount)) {
            return YES;
        }
    }
    return NO;
}

static BOOL YTMACEFastIdentifierMatches(id object,
                                         NSArray<NSString *> *markers) {
    if (object == nil || markers == nil || markers.count == 0) return NO;
    YTMACEFeedInitSels();
    SEL keys[2] = { YTMACESelElementIdentifier,
                    YTMACESelSharedElementIdentifier };
    for (NSUInteger k = 0; k < 2; k++) {
        id value = YTMACEFastChildSel(object, keys[k]);
        if (![value isKindOfClass:NSString.class] ||
            ((NSString *)value).length == 0) {
            continue;
        }
        NSString *valueStr = (NSString *)value;
        if ([valueStr rangeOfString:@"."].location == NSNotFound &&
            [valueStr canBeConvertedToEncoding:NSASCIIStringEncoding]) {
            for (NSString *marker in markers) {
                if (marker.length != 0 &&
                    [valueStr rangeOfString:marker
                                    options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
            }
        } else {
            NSString *token = [[valueStr lowercaseString]
                stringByReplacingOccurrencesOfString:@"." withString:@"_"];
            for (NSString *marker in markers) {
                if (marker.length != 0 && [token containsString:marker]) return YES;
            }
        }
    }
    return NO;
}

typedef NS_OPTIONS(NSUInteger, YTMACEFeedKind) {
    YTMACEFeedKindShorts    = 1 << 0,
    YTMACEFeedKindProducts  = 1 << 1,
    YTMACEFeedKindCommunity = 1 << 2,
    YTMACEFeedKindPlayable  = 1 << 3,
    YTMACEFeedKindHorizontalShelves = 1 << 4,
    YTMACEFeedKindLive      = 1 << 5,
};

static NSArray<NSString *> *YTMACEShortsClasses(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"reelitemrenderer"]; });
    return v;
}
static NSArray<NSString *> *YTMACEShortsIdentifiers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"shorts_shelf", @"reel_shelf",
        @"shorts_lockup", @"shortslockup",
        @"shorts_video_cell", @"reelwatchendpoint"]; });
    return v;
}
static NSArray<NSString *> *YTMACEProductsClasses(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"merchandiseshelfrenderer",
        @"merchandiseitemrenderer"]; });
    return v;
}
static NSArray<NSString *> *YTMACEProductsIdentifiers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"merchandise_shelf", @"merchandise_item",
        @"product_shelf", @"products_shelf", @"shopping_shelf",
        @"product_in_video", @"products_in_video",
        @"promoted_sparkles_text_product"]; });
    return v;
}
static NSArray<NSString *> *YTMACECommunityClasses(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"communitypostsectionrenderer",
        @"postscontainerrenderer", @"communitypostrenderer",
        @"backstagepostrenderer", @"backstageimagerenderer",
        @"sharedpostrenderer"]; });
    return v;
}
static NSArray<NSString *> *YTMACECommunityIdentifiers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"community_post", @"communitypost",
        @"backstage"]; });
    return v;
}
static NSArray<NSString *> *YTMACEPlayableClasses(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"playablesshelfrenderer",
        @"playableitemrenderer", @"compactboxgamerenderer",
        @"playablegamerenderer", @"gamecardrenderer",
        @"gamedetailsrenderer"]; });
    return v;
}
static NSArray<NSString *> *YTMACEPlayableIdentifiers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[@"playables_shelf", @"playableshelf",
        @"playable_game", @"playablegame",
        @"horizontal_gaming_shelf", @"mini_game_card"]; });
    return v;
}

static BOOL YTMACEFastShouldDescend(id object) {
    if (object == nil) return NO;
    if ([object isKindOfClass:NSString.class] ||
        [object isKindOfClass:NSNumber.class] ||
        [object isKindOfClass:NSData.class] ||
        [object isKindOfClass:NSDate.class] ||
        [object isKindOfClass:NSValue.class] ||
        [object isKindOfClass:NSURL.class]) {
        return NO;
    }
    return YES;
}

static inline YTMACEFeedKind YTMACEFeedKindForNode(id node,
                                                  YTMACEFeedKind wanted) {
    YTMACEFeedKind found = 0;
    if (wanted & YTMACEFeedKindShorts) {
        if (YTMACEClassContains(node, YTMACEShortsClasses()) ||
            YTMACEFastHasSel(node, YTMACESelHasReelItemRenderer) ||
            YTMACEFastIdentifierMatches(node, YTMACEShortsIdentifiers())) {
            found |= YTMACEFeedKindShorts;
        } else {
            id nested = YTMACEFastChildSel(node, YTMACESelElementRenderer);
            if (nested != nil && nested != node &&
                (YTMACEClassContains(nested, YTMACEShortsClasses()) ||
                 YTMACEFastHasSel(nested, YTMACESelHasReelItemRenderer))) {
                found |= YTMACEFeedKindShorts;
            }
        }
    }
    if ((wanted & YTMACEFeedKindProducts) && !(found & YTMACEFeedKindProducts)) {
        SEL f[2] = { YTMACESelHasMerchShelfRenderer,
                     YTMACESelHasMerchItemRenderer };
        if (YTMACEFastEntryMatchesSel(node, f, 2,
                                      YTMACEProductsClasses()) ||
            YTMACEFastIdentifierMatches(node,
                                        YTMACEProductsIdentifiers())) {
            found |= YTMACEFeedKindProducts;
        }
    }
    if ((wanted & YTMACEFeedKindCommunity) &&
        !(found & YTMACEFeedKindCommunity)) {
        if (YTMACEFastEntryMatchesSel(node, YTMACESelHasCommunity, 5,
                                      YTMACECommunityClasses()) ||
            YTMACEFastIdentifierMatches(node,
                                        YTMACECommunityIdentifiers())) {
            found |= YTMACEFeedKindCommunity;
        }
    }
    if ((wanted & YTMACEFeedKindPlayable) &&
        !(found & YTMACEFeedKindPlayable)) {
        if (YTMACEFastEntryMatchesSel(node, YTMACESelHasGame, 2,
                                      YTMACEPlayableClasses()) ||
            YTMACEFastIdentifierMatches(node,
                                        YTMACEPlayableIdentifiers())) {
            found |= YTMACEFeedKindPlayable;
        }
    }
    return found;
}

static YTMACEFeedKind YTMACEFeedKindStructural(id section,
                                              YTMACEFeedKind wanted,
                                              BOOL *outTruncated) {
    if (outTruncated != NULL) *outTruncated = NO;
    if (section == nil || wanted == 0) return 0;
    YTMACEFeedInitSels();
    NSHashTable *visited = [NSHashTable hashTableWithOptions:
        NSPointerFunctionsObjectPointerPersonality |
        NSPointerFunctionsWeakMemory];
    NSMutableArray *pending = [NSMutableArray arrayWithObject:section];
    NSMutableArray *depths = [NSMutableArray arrayWithObject:@0];
    YTMACEFeedKind found = 0;
    NSUInteger scanned = 0;
    while (pending.count != 0 && pending.count < 4096) {
        if (scanned >= YTMACEFeedChildScanLimit) {
            if (outTruncated != NULL) *outTruncated = YES;
            break;
        }
        id node = pending.lastObject;
        [pending removeLastObject];
        NSNumber *depth = depths.lastObject;
        [depths removeLastObject];
        if (node == nil || [visited containsObject:node]) continue;
        [visited addObject:node];
        scanned++;
        found |= YTMACEFeedKindForNode(node, wanted & ~found);
        if ((found & wanted) == wanted) return found;
        if (depth.unsignedIntegerValue >= 3) continue;
        NSNumber *next = @(depth.unsignedIntegerValue + 1);
        if ([node isKindOfClass:NSArray.class]) {
            for (id child in (NSArray *)node) {
                if (!YTMACEFastShouldDescend(child)) continue;
                if ([visited containsObject:child]) continue;
                [pending addObject:child];
                [depths addObject:next];
            }
            continue;
        }
        if (!YTMACEFastShouldDescend(node)) continue;
        for (NSUInteger i = 0; i < 8; i++) {
            id child = YTMACEFastChildSel(node, YTMACEFeedContainerSels[i]);
            if (child == nil || child == node) continue;
            if ([child isKindOfClass:NSArray.class]) {
                for (id grand in (NSArray *)child) {
                    if (!YTMACEFastShouldDescend(grand)) continue;
                    if ([visited containsObject:grand]) continue;
                    [pending addObject:grand];
                    [depths addObject:next];
                }
            } else {
                if (!YTMACEFastShouldDescend(child)) continue;
                if ([visited containsObject:child]) continue;
                [pending addObject:child];
                [depths addObject:next];
            }
        }
    }
    return found;
}

static BOOL YTMACEFastEntryIsReel(id entry) {
    if (entry == nil) return NO;
    YTMACEFeedInitSels();
    if (YTMACEClassContains(entry, YTMACEShortsClasses())) return YES;
    if (YTMACEFastHasSel(entry, YTMACESelHasReelItemRenderer)) return YES;
    id nested = YTMACEFastChildSel(entry, YTMACESelElementRenderer);
    if (nested != nil && nested != entry) {
        if (YTMACEClassContains(nested, YTMACEShortsClasses())) return YES;
        if (YTMACEFastHasSel(nested, YTMACESelHasReelItemRenderer)) return YES;
    }
    return NO;
}

static BOOL YTMACEFastAllChildrenReel(id section) {
    NSArray *entries = YTMACEFastContents(section);
    if (![entries isKindOfClass:NSArray.class] || entries.count == 0) return NO;
    for (id entry in entries) {
        if (!YTMACEFastEntryIsReel(entry)) return NO;
    }
    return YES;
}



static const void *YTMACENormalizedDescriptionAssociation =
    &YTMACENormalizedDescriptionAssociation;

static NSString *YTMACENormalizedDescription(id object) {
    if (object == nil) return @"";
    NSString *cached = objc_getAssociatedObject(
        object, YTMACENormalizedDescriptionAssociation);
    if (cached != nil) return cached;
    NSString *value = [[[object description] lowercaseString]
        stringByReplacingOccurrencesOfString:@"." withString:@"_"];
    if (value == nil) value = @"";
    objc_setAssociatedObject(object, YTMACENormalizedDescriptionAssociation, value,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return value;
}

static const void *YTMACESectionBytesAssociation =
    &YTMACESectionBytesAssociation;

static NSData *YTMACESectionBytes(id section) {
    if (section == nil) return nil;
    NSData *cached = objc_getAssociatedObject(section,
                                              YTMACESectionBytesAssociation);
    if (cached != nil) {
        return cached.length == 0 ? nil : cached;
    }
    YTMACEFeedInitSels();
    id data = YTMACEFastChildSel(section, YTMACESelData);
    if (![data isKindOfClass:NSData.class]) data = nil;
    objc_setAssociatedObject(section, YTMACESectionBytesAssociation,
                             data ?: [NSData data],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return data;
}

static NSData *YTMACEDescendantBytes(id section) {
    YTMACEFeedInitSels();
    NSMutableData *combined = nil;
    for (NSUInteger i = 0; i < 8; i++) {
        id child = YTMACEFastChildSel(section, YTMACEFeedContainerSels[i]);
        if (child == nil) continue;
        NSArray *entries = [child isKindOfClass:NSArray.class]
            ? (NSArray *)child : @[child];
        NSUInteger taken = 0;
        for (id entry in entries) {
            if (taken >= 12) break;
            taken++;
            NSData *bytes = YTMACESectionBytes(entry);
            if (bytes.length == 0) continue;
            if (combined == nil) combined = [NSMutableData data];
            [combined appendData:bytes];
        }
    }
    return combined;
}


static BOOL YTMACEBytesContain(NSData *haystack, NSArray<NSString *> *needles) {
    if (haystack.length == 0) return NO;
    for (NSString *needle in needles) {
        if ([needle containsString:@"renderer"] &&
            ![needle containsString:@"_"]) {
            continue;  // class-name style marker, never present in the wire form
        }
        NSData *pattern = [needle dataUsingEncoding:NSASCIIStringEncoding];
        if (pattern.length == 0) continue;
        if ([haystack rangeOfData:pattern
                           options:0
                             range:NSMakeRange(0, haystack.length)].location
                != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *YTMACEProductsMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"merchandise_shelf", @"merchandise_item",
        @"product_shelf", @"products_shelf", @"shopping_shelf",
        @"shopping_description_shelf",
        @"promoted_sparkles_text_product_watch",
        @"product_in_video", @"products_in_video"
    ]; });
    return v;
}

static NSArray<NSString *> *YTMACEShortsBytesMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"/frame0.jpg",
        @"/oar1.jpg",
        @"/oar2.jpg",
        @"/oar3.jpg",
        @"/oardefault.jpg",
        @"inline_shorts",
        @"reel_carousel",
        @"reel_item",
        @"reel_shelf",
        @"reelitem",
        @"reelwatchendpoint",
        @"shorts-shelf-item",
        @"shorts_grid",
        @"shorts_lockup",
        @"shorts_lockup_cell",
        @"shorts_pivot_item",
        @"shorts_shelf",
        @"shorts_shelf_carousel",
        @"shorts_video_cell",
        @"shortslockup",
        @"shortslockupviewmodel",
        @"shortsshelfeml"
    ]; });
    return v;
}
static NSArray<NSString *> *YTMACECommunityBytesMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"backstage_post",
        @"community_post",
        @"community_post_section",
        @"id.ui.backstage.original_post",
        @"id.ui.backstage.post",
        @"id.ui.backstage.post_menu_button",
        @"id_ui_backstage_original_post",
        @"image_post_root.eml",
        @"images_post_responsive_root",
        @"images_post_responsive_root.eml",
        @"images_post_root",
        @"images_post_root.eml",
        @"images_post_root_slim",
        @"images_post_root_slim.eml",
        @"images_post_slim",
        @"options_post_responsive_root",
        @"options_post_responsive_root.eml",
        @"options_post_root",
        @"poll_post_responsive_root",
        @"poll_post_responsive_root.eml",
        @"poll_post_root",
        @"post_base_wrapper",
        @"post_base_wrapper.eml",
        @"post_base_wrapper_slim",
        @"post_base_wrapper_slim.eml",
        @"post_shelf",
        @"post_shelf_slim",
        @"post_shelf_slim.eml",
        @"shared_post_responsive_root",
        @"shared_post_responsive_root.eml",
        @"shared_post_root",
        @"shared_post_root.eml",
        @"text_post_responsive_root",
        @"text_post_responsive_root.eml",
        @"text_post_root",
        @"text_post_root.eml",
        @"text_post_root_slim",
        @"videos_post_responsive_root",
        @"videos_post_responsive_root.eml",
        @"videos_post_root",
        @"videos_post_root.eml",
        @"channel_post_bulletin",
        @"FEpost_home",
        @"PostItemIndicatorState",
        @"posts_lockup"
    ]; });
    return v;
}
static NSArray<NSString *> *YTMACEMixBytesMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"&list=RD"
    ]; });
    return v;
}
static NSArray<NSString *> *YTMACEPlayableBytesMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"playables_shelf", @"playableshelf",
        @"playable_game", @"playablegame",
        @"playables.shelf", @"playable.game",
        @".com/playables/", @"playables_shelf.eml",
        @"playable_card.eml",
        @"horizontal_gaming_shelf", @"mini_game_card"
    ]; });
    return v;
}

// Live videos carry the LIVE badge's icon; their view count reads "N
// watching". The Live filter chip carries the icon too, but chip bars are
// never filtered (YTMACEFeedKindForSection).
static NSArray<NSString *> *YTMACELiveBytesMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"youtube_outline_experimental/live_24pt"
    ]; });
    return v;
}

static NSArray<NSString *> *YTMACEHorizontalShelfBytesMarkers(void) {
    static NSArray<NSString *> *v;
    static dispatch_once_t t;
    dispatch_once(&t, ^{ v = @[
        @"horizontal_shelf.eml",
    ]; });
    return v;
}

static const void *YTMACEFeedKindKey = &YTMACEFeedKindKey;
static const void *YTMACEFeedSearchedKey = &YTMACEFeedSearchedKey;


static YTMACEFeedKind YTMACEFeedKindForSection(id section,
                                              YTMACEFeedKind wanted) {
    if (section == nil || wanted == 0) return 0;
    if ([NSStringFromClass([section class])
            isEqualToString:@"YTIFeedFilterChipBarRenderer"]) {
        return 0;
    }
    NSNumber *memo = objc_getAssociatedObject(section, YTMACEFeedKindKey);
    YTMACEFeedKind cached = memo.unsignedIntegerValue;
    YTMACEFeedKind searched = [objc_getAssociatedObject(
        section, YTMACEFeedSearchedKey) unsignedIntegerValue];
    if (memo != nil && ((searched & wanted) == wanted)) {
        return cached & wanted;
    }
    BOOL truncated = NO;
    YTMACEFeedKind structural = YTMACEFeedKindStructural(
        section, wanted & ~(YTMACEFeedKindHorizontalShelves | YTMACEFeedKindLive), &truncated);
    if ((wanted & YTMACEFeedKindShorts) &&
        !(structural & YTMACEFeedKindShorts)) {
        if (YTMACEFastAllChildrenReel(section)) {
            structural |= YTMACEFeedKindShorts;
        }
    }
    YTMACEFeedKind missing = wanted & ~structural;
    if (missing != 0) {
        NSData *bytes = YTMACESectionBytes(section);
        if (bytes.length == 0) bytes = YTMACEDescendantBytes(section);
        if (bytes.length != 0) {
            if ((missing & YTMACEFeedKindShorts) &&
                YTMACEBytesContain(bytes, YTMACEShortsBytesMarkers())) {
                structural |= YTMACEFeedKindShorts;
            }
            if ((missing & YTMACEFeedKindProducts) &&
                YTMACEBytesContain(bytes, YTMACEProductsMarkers())) {
                structural |= YTMACEFeedKindProducts;
            }
            if ((missing & YTMACEFeedKindCommunity) &&
                YTMACEBytesContain(bytes, YTMACECommunityBytesMarkers())) {
                structural |= YTMACEFeedKindCommunity;
            }
            if ((missing & YTMACEFeedKindPlayable) &&
                YTMACEBytesContain(bytes, YTMACEPlayableBytesMarkers())) {
                structural |= YTMACEFeedKindPlayable;
            }
            if ((missing & YTMACEFeedKindLive) &&
                YTMACEBytesContain(bytes, YTMACELiveBytesMarkers())) {
                structural |= YTMACEFeedKindLive;
            }
            if ((missing & YTMACEFeedKindHorizontalShelves) &&
                YTMACEBytesContain(bytes,
                                   YTMACEHorizontalShelfBytesMarkers())) {
                structural |= YTMACEFeedKindHorizontalShelves;
            }
        }
    }
    objc_setAssociatedObject(section, YTMACEFeedKindKey, @(structural),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    const YTMACEFeedKind settled =
        truncated ? (searched | (wanted & structural)) : (searched | wanted);
    objc_setAssociatedObject(section, YTMACEFeedSearchedKey, @(settled),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return structural & wanted;
}

static BOOL YTMACEIsGuidelinesSection(id section);

typedef NS_ENUM(NSUInteger, YTMACEFeedSurface) {
    YTMACEFeedSurfaceUnknown = 0,
    YTMACEFeedSurfaceHome,
    YTMACEFeedSurfaceSubscriptions,
    YTMACEFeedSurfaceSearch,
    YTMACEFeedSurfaceChannel,
};

static NSString *YTMACEBrowseID(id object) {
    if (object == nil) return nil;
    static SEL browseSel;
    if (browseSel == NULL) browseSel = NSSelectorFromString(@"browseID");
    static SEL identifierSel;
    if (identifierSel == NULL) {
        identifierSel = NSSelectorFromString(@"browseIdentifier");
    }
    for (NSUInteger index = 0; index < 2; index++) {
        SEL selector = index == 0 ? browseSel : identifierSel;
        if (selector == NULL || ![object respondsToSelector:selector]) continue;
        id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        if ([value isKindOfClass:NSString.class] && ((NSString *)value).length != 0) {
            return (NSString *)value;
        }
    }
    return nil;
}

static BOOL YTMACEIsChannelBrowseID(NSString *browseID) {
    if ([browseID hasPrefix:@"UC"] || [browseID hasPrefix:@"@"]) return YES;
    // channels opened from a Short report this instead of the channel ID
    if ([browseID isEqualToString:@"CHANNELS"]) return YES;
    NSRange slash = [browseID rangeOfString:@"/" options:NSBackwardsSearch];
    if (slash.location == NSNotFound) return NO;
    static NSSet<NSString *> *tabs;
    if (tabs == nil) {
        tabs = [NSSet setWithArray:@[@"videos", @"shorts", @"streams", @"live",
            @"community", @"playlists", @"featured", @"home"]];
    }
    NSString *tab = [[browseID substringFromIndex:slash.location + 1]
        lowercaseString];
    return [tabs containsObject:tab];
}

static YTMACEFeedSurface YTMACESurfaceForBrowseID(NSString *browseID) {
    if (browseID.length == 0) return YTMACEFeedSurfaceUnknown;
    if ([browseID isEqualToString:@"FEwhat_to_watch"]) {
        return YTMACEFeedSurfaceHome;
    }
    if ([browseID isEqualToString:@"FEsubscriptions"]) {
        return YTMACEFeedSurfaceSubscriptions;
    }
    if (YTMACEIsChannelBrowseID(browseID)) {
        return YTMACEFeedSurfaceChannel;
    }
    return YTMACEFeedSurfaceUnknown;
}

static id YTMACESurfaceAncestor(id receiver, NSString *className) {
    if (receiver == nil || className.length == 0) return nil;
    Class cls = NSClassFromString(className);
    if (cls == Nil) return nil;
    SEL parentSel = NSSelectorFromString(@"parentViewController");
    id walk = receiver;
    for (NSUInteger depth = 0; walk != nil && depth < 12; depth++) {
        if ([walk isKindOfClass:cls]) return walk;
        id parent = [walk respondsToSelector:parentSel]
            ? ((id (*)(id, SEL))objc_msgSend)(walk, parentSel) : nil;
        if (parent == nil && [walk isKindOfClass:UIResponder.class]) {
            parent = ((UIResponder *)walk).nextResponder;
        }
        if (parent == walk) break;
        walk = parent;
    }
    return nil;
}

static const void *YTMACEFeedSurfaceAssociation = &YTMACEFeedSurfaceAssociation;

static YTMACEFeedSurface YTMACEShortsSurface(id receiver) {
    if (receiver == nil) return YTMACEFeedSurfaceUnknown;
    NSNumber *memo = objc_getAssociatedObject(receiver, YTMACEFeedSurfaceAssociation);
    if (memo != nil) return (YTMACEFeedSurface)memo.unsignedIntegerValue;

    YTMACEFeedSurface surface = YTMACESurfaceForBrowseID(YTMACEBrowseID(receiver));
    if (surface == YTMACEFeedSurfaceUnknown) {
        if (YTMACESurfaceAncestor(receiver, @"YTSearchResultsViewController") != nil) {
            surface = YTMACEFeedSurfaceSearch;
        }
    }
    if (surface == YTMACEFeedSurfaceUnknown) {
        surface = YTMACESurfaceForBrowseID(
            YTMACEBrowseID(YTMACESurfaceAncestor(receiver, @"YTBrowseViewController")));
    }
    if (surface != YTMACEFeedSurfaceUnknown) {
        objc_setAssociatedObject(receiver, YTMACEFeedSurfaceAssociation,
                                 @(surface), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return surface;
}

static BOOL YTMACEKeepsShortsInFeed(id receiver) {
    NSString *browseID = YTMACEBrowseID(receiver);
    static NSSet<NSString *> *personal;
    if (personal == nil) {
        personal = [NSSet setWithArray:@[@"FEhistory", @"FElibrary",
            @"FEplaylist_aggregation"]];
    }
    if ([personal containsObject:browseID]) return YES;
    YTMACEFeedSurface surface = YTMACEShortsSurface(receiver);
    BOOL keep = NO;
    switch (surface) {
        case YTMACEFeedSurfaceHome:
            keep = atomic_load(&YTMACEFeedKeepHomeShorts);
            break;
        case YTMACEFeedSurfaceSubscriptions:
            keep = atomic_load(&YTMACEFeedKeepSubsShorts);
            break;
        case YTMACEFeedSurfaceSearch:
            keep = atomic_load(&YTMACEFeedKeepSearchShorts);
            break;
        case YTMACEFeedSurfaceChannel:
            keep = atomic_load(&YTMACEFeedKeepChannelShorts);
            break;
        case YTMACEFeedSurfaceUnknown:
            break;
    }
    static NSString *const names[] = { @"unknown", @"home", @"subscriptions",
        @"search", @"channel" };
    YTMACEDebugLog(@"shorts", @"surface=%@ browse=%@ keep=%@ class=%@",
        names[surface], browseID.length == 0 ? @"-" : browseID,
        keep ? @"yes" : @"no", NSStringFromClass([receiver class]));
    return keep;
}

static BOOL YTMACEKeepsShelvesInFeed(id receiver) {
    static NSSet<NSString *> *personal;
    if (personal == nil) personal = [NSSet setWithArray:@[@"FEhistory", @"FElibrary"]];
    return [personal containsObject:YTMACEBrowseID(receiver)];
}

static const void *YTMACEAIChannelKey = &YTMACEAIChannelKey;

static BOOL YTMACESectionIsAIChannel(id receiver, id section, BOOL blocklist, BOOL warnlist) {
    NSString *mode = blocklist && warnlist ? @"both" : blocklist ? @"block" : @"warn";
    NSString *memo = objc_getAssociatedObject(section, YTMACEAIChannelKey);
    if ([memo hasPrefix:mode]) return memo.length > mode.length;
    if (!YTMACEAiSListReady()) return NO;
    NSData *bytes = YTMACESectionBytes(section);
    if (bytes.length == 0) bytes = YTMACEDescendantBytes(section);
    NSString *matched = nil;
    BOOL hit = YTMACEAiSListMatches(bytes, blocklist, warnlist, &matched);
    objc_setAssociatedObject(section, YTMACEAIChannelKey, hit ? [mode stringByAppendingString:matched] : mode,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!hit) {
        YTMACEFeedInitSels();
        id contents = YTMACEFastChildSel(section, YTMACESelContentsArray);
        if ([contents isKindOfClass:NSMutableArray.class] && [contents count] > 1) {
            NSMutableIndexSet *drop = [NSMutableIndexSet indexSet];
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            [(NSArray *)contents enumerateObjectsUsingBlock:^(id entry, NSUInteger index, __unused BOOL *stop) {
                NSString *entryMatch = nil;
                if (YTMACEAiSListMatches(YTMACESectionBytes(entry), blocklist, warnlist, &entryMatch)) {
                    [drop addIndex:index];
                    [names addObject:entryMatch];
                }
            }];
            if (drop.count != 0 && drop.count < [contents count]) {
                [(NSMutableArray *)contents removeObjectsAtIndexes:drop];
                YTMACEDebugLog(@"aislist", @"hid %lu of %lu items [%@] class=%@", (unsigned long)drop.count,
                                  (unsigned long)([contents count] + drop.count), [names componentsJoinedByString:@","],
                                  NSStringFromClass([section class]));
            } else if (drop.count != 0) {
                hit = YES;
                matched = names.firstObject;
                objc_setAssociatedObject(section, YTMACEAIChannelKey, [mode stringByAppendingString:matched],
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
    if (hit) {
        YTMACEDebugLog(@"aislist", @"hid %@ in %@ (%@) class=%@", matched,
                          YTMACEBrowseID(receiver) ?: @"-",
                          NSStringFromClass([receiver class]), NSStringFromClass([section class]));
    }
    return hit;
}

static BOOL YTMACEEntryIsMix(id entry) {
    NSData *bytes = YTMACESectionBytes(entry);
    if (bytes.length == 0) return NO;
    return YTMACEBytesContain(bytes, YTMACEMixBytesMarkers());
}

static BOOL YTMACEMixFilteredEntries(id section) {
    YTMACEFeedInitSels();
    NSData *bytes = YTMACESectionBytes(section);
    if (bytes.length != 0 &&
        !YTMACEBytesContain(bytes, YTMACEMixBytesMarkers())) {
        return NO;
    }
    id contents = YTMACEFastChildSel(section, YTMACESelContentsArray);
    if (![contents isKindOfClass:NSMutableArray.class]) return NO;
    NSMutableIndexSet *drop = [NSMutableIndexSet indexSet];
    [(NSArray *)contents enumerateObjectsUsingBlock:^(id entry, NSUInteger index,
                                                      __unused BOOL *stop) {
        if (YTMACEEntryIsMix(entry)) [drop addIndex:index];
    }];
    if (drop.count == 0) return NO;
    YTMACEDebugLog(@"feed", @"removed %lu of %lu mixes", (unsigned long)drop.count, (unsigned long)[(NSArray *)contents count]);
    [(NSMutableArray *)contents removeObjectsAtIndexes:drop];
    return [(NSArray *)contents count] == 0;
}

static NSArray *YTMACEMixFilteredFeedSections(NSArray *sections) {
    if (!atomic_load(&YTMACEFeedHideMixes)) return sections;
    if (![sections isKindOfClass:NSArray.class]) return sections;
    NSMutableIndexSet *empty = [NSMutableIndexSet indexSet];
    for (NSUInteger index = 0; index < sections.count; index++) {
        if (YTMACEMixFilteredEntries(sections[index])) {
            [empty addIndex:index];
        }
    }
    if (empty.count == 0) return sections;
    NSMutableArray *kept = [sections mutableCopy];
    [kept removeObjectsAtIndexes:empty];
    return kept;
}

// A section holding many results (search) with a Shorts shelf among them:
// remove just the Shorts entries. Returns NO when the whole section should go.
static BOOL YTMACEDropShortsEntries(id section) {
    id contents = YTMACEFastChildSel(section, YTMACESelContentsArray);
    if (![contents isKindOfClass:NSMutableArray.class] || [contents count] < 2) return NO;
    NSMutableIndexSet *drop = [NSMutableIndexSet indexSet];
    [(NSArray *)contents enumerateObjectsUsingBlock:^(id entry, NSUInteger index, __unused BOOL *stop) {
        if (YTMACEFeedKindForSection(entry, YTMACEFeedKindShorts) & YTMACEFeedKindShorts) [drop addIndex:index];
    }];
    if (drop.count == [contents count]) return NO;
    if (drop.count == 0) return YES;
    [(NSMutableArray *)contents removeObjectsAtIndexes:drop];
    YTMACEDebugLog(@"feed", @"removed %lu shorts of %lu in one section", (unsigned long)drop.count,
                   (unsigned long)([contents count] + drop.count));
    return YES;
}

static NSArray *YTMACEFilteredFeedSections(id receiver, NSArray *sections) {
    YTMACEFeedEnsureFlagObserver();
    NSArray *adFiltered = YTMACEMixFilteredFeedSections(
        YTMACEFilterAdSections(sections));
    if ([adFiltered isKindOfClass:NSArray.class] && adFiltered.count != 0 &&
        YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentGuidelinesHidden")) {
        NSIndexSet *guidelines = [adFiltered indexesOfObjectsPassingTest:
            ^BOOL(id section, __unused NSUInteger index, __unused BOOL *stop) {
            return YTMACEIsGuidelinesSection(section);
        }];
        if (guidelines.count != 0) {
            NSMutableArray *kept = [adFiltered mutableCopy];
            [kept removeObjectsAtIndexes:guidelines];
            adFiltered = kept;
        }
    }
    if (!atomic_load(&YTMACEFeedHideAny) ||
        ![adFiltered isKindOfClass:NSArray.class]) {
        return adFiltered;
    }
    BOOL hideShorts = atomic_load(&YTMACEFeedHideShorts) && !YTMACEKeepsShortsInFeed(receiver);
    BOOL hideProducts = atomic_load(&YTMACEFeedHideProducts);
    BOOL hideCommunity = atomic_load(&YTMACEFeedHideCommunity) &&
        !(YTMACEShortsSurface(receiver) == YTMACEFeedSurfaceChannel &&
          YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.ChannelPostsKept"));
    BOOL hideHorizontalShelves = atomic_load(&YTMACEFeedHideHorizontalShelves) &&
        !YTMACEKeepsShelvesInFeed(receiver);
    BOOL hidePlayables = atomic_load(&YTMACEFeedHidePlayables);
    BOOL hideLive = atomic_load(&YTMACEFeedHideHomeLive) &&
        YTMACEShortsSurface(receiver) == YTMACEFeedSurfaceHome;
    if (hideLive) {
        // Home's "Live" chip loads a page of live streams under Home's browse
        // ID, which the user opened on purpose. Its batches are half live
        // streams (the other sections aren't videos), while regular Home
        // batches have one or two, so a batch that is at least half live is kept.
        NSUInteger live = 0;
        for (id section in adFiltered) {
            if (YTMACEFeedKindForSection(section, YTMACEFeedKindLive) & YTMACEFeedKindLive) live++;
        }
        if (live >= 3 && live * 2 >= adFiltered.count) hideLive = NO;
    }
    YTMACEFeedKind wanted = 0;
    if (hideShorts) wanted |= YTMACEFeedKindShorts;
    if (hideProducts) wanted |= YTMACEFeedKindProducts;
    if (hideCommunity) wanted |= YTMACEFeedKindCommunity;
    if (hidePlayables) wanted |= YTMACEFeedKindPlayable;
    if (hideLive) wanted |= YTMACEFeedKindLive;
    if (hideHorizontalShelves) wanted |= YTMACEFeedKindHorizontalShelves;
    BOOL hideAIBlock = atomic_load(&YTMACEFeedHideAIBlock);
    BOOL hideAIWarn = atomic_load(&YTMACEFeedHideAIWarn);
    if (wanted == 0 && !hideAIBlock && !hideAIWarn) return adFiltered;
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:adFiltered.count];
    for (id section in adFiltered) {
        YTMACEFeedKind kind = wanted != 0 ? YTMACEFeedKindForSection(section, wanted) : 0;
        NSString *cut = nil;
        if ((hideAIBlock || hideAIWarn) && YTMACESectionIsAIChannel(receiver, section, hideAIBlock, hideAIWarn)) {
            continue;
        }
        if (hideShorts && (kind & YTMACEFeedKindShorts) && YTMACEDropShortsEntries(section)) {
            // Search puts every result in one section; only its Shorts were removed.
            [filtered addObject:section];
            continue;
        }
        if (hideShorts && (kind & YTMACEFeedKindShorts)) cut = @"shorts";
        else if (hideProducts && (kind & YTMACEFeedKindProducts)) cut = @"products";
        else if (hideCommunity && (kind & YTMACEFeedKindCommunity)) cut = @"community";
        else if (hidePlayables && (kind & YTMACEFeedKindPlayable)) cut = @"playables";
        else if (hideLive && (kind & YTMACEFeedKindLive)) cut = @"live";
        else if (hideHorizontalShelves &&
            (kind & YTMACEFeedKindHorizontalShelves)) cut = @"shelves";
        if (cut != nil) {
            YTMACEDebugLog(@"feed", @"removed %@ from %@", cut, YTMACEBrowseID(receiver) ?: @"-");
            continue;
        }
        [filtered addObject:section];
    }
    return filtered;
}

static id YTMACESectionControllers(id receiver, SEL selector,
                                   NSArray *sections, id reloadMap) {
    if (OriginalSectionControllers == NULL) return nil;
    YTMACEEnsureStructuralActionHook();
    NSArray *filtered = YTMACEFilteredFeedSections(receiver, sections);
    return ((id (*)(id, SEL, id, id))OriginalSectionControllers)(
        receiver, selector, filtered, reloadMap);
}

static BOOL YTMACEContentContains(NSString *token,
                                  NSArray<NSString *> *needles) {
    for (NSString *needle in needles) {
        if ([token containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

static BOOL YTMACEViewInsideReelOverlay(UIView *view);

// Debug: what each page of the card under the video is (comments, Ask, memberships, offers...).
static NSString *YTMACECarouselPageLine(UIView *page) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:page];
    while (queue.count != 0 && parts.count < 24) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view != page && view.accessibilityIdentifier.length) [parts addObject:view.accessibilityIdentifier];
        NSString *label = view.accessibilityLabel;
        if (label.length) [parts addObject:[NSString stringWithFormat:@"\"%@\"",
            [label stringByReplacingOccurrencesOfString:@"\n" withString:@" "]]];
        [queue addObjectsFromArray:view.subviews];
    }
    return [parts componentsJoinedByString:@" | "];
}

static void YTMACEScanCarouselPages(UIView *carousel) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:carousel];
    static NSMutableSet<NSString *> *seen;
    if (seen == nil || seen.count > 200) seen = [NSMutableSet set];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view != carousel && [view.accessibilityIdentifier hasSuffix:@"carousel_item"]) {
            NSString *line = [NSString stringWithFormat:@"%@: %@", view.accessibilityIdentifier, YTMACECarouselPageLine(view)];
            if (![seen containsObject:line]) {
                [seen addObject:line];
                YTMACEDebugLog(@"carousel", @"page %@", line);
            }
        }
        [queue addObjectsFromArray:view.subviews];
    }
}

static void YTMACELogCarouselPages(UIView *carousel) {
    if (!YTMACEDebugLogsEnabled()) return;
    static const void *scheduled = &scheduled;
    if (objc_getAssociatedObject(carousel, scheduled) != nil) return;
    objc_setAssociatedObject(carousel, scheduled, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UIView *weakCarousel = carousel;
    // Pages load as they're swiped to, so look again every few seconds while the card is up.
    for (NSInteger tick = 1; tick <= 40; tick++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(tick * 3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *strong = weakCarousel;
            if (strong.window != nil) YTMACEScanCarouselPages(strong);
            if (tick == 40) objc_setAssociatedObject(strong, scheduled, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        });
    }
}

static BOOL YTMACEContentShouldHide(UIView *view, BOOL *hideSuperview) {
    NSString *identifier = [view.accessibilityIdentifier.lowercaseString
        stringByReplacingOccurrencesOfString:@"." withString:@"_"];
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
                       identifier ?: @"",
                       view.accessibilityLabel.lowercaseString ?: @"",
                       NSStringFromClass(view.class).lowercaseString];
    if ([identifier isEqualToString:@"id_elements_video_metadata_carousel"]) YTMACELogCarouselPages(view);
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentsHidden")) {
        // The comments box under the video is now a carousel card.
        if ([identifier isEqualToString:@"id_elements_video_metadata_carousel"]) {
            YTMACECollapseHostCell(view);
            return YES;
        }
        if ([identifier isEqualToString:@"id_comment_guidelines_text"]) {
            if (hideSuperview != NULL) {
                *hideSuperview = YES;
            }
            return YES;
        }
        if (YTMACEContentContains(token, @[
            @"id_ui_comments_composite_entry_point_teaser",
            @"id_ui_comments_entry_point_teaser",
            @"id_comment_channel_guidelines_bottom_sheet_container",
            @"id_comment_channel_guidelines_entry_banner_container"
        ])) {
            return YES;
        }
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentPreviewsHidden") &&
        [identifier isEqualToString:@"id_ui_comments_entry_point_teaser"]) {
        return YES;
    }
    if (YTMACEShortsSuggestionPillHidden() &&
        [identifier isEqualToString:
            @"id_elements_components_suggested_action"] &&
        YTMACEViewInsideReelOverlay(view)) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentGuidelinesHidden") &&
        YTMACEContentContains(token, @[
            @"id_comment_guidelines_text",
            @"id_comment_channel_guidelines_bottom_sheet_container",
            @"id_comment_channel_guidelines_entry_banner_container",
            @"channel_guidelines_entry_banner",
            @"community_guidelines",
            @"viewer_engagement_message"
        ])) {
        if ([identifier isEqualToString:@"id_comment_guidelines_text"] &&
            hideSuperview != NULL) {
            *hideSuperview = YES;
        }
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.TopicsHidden") &&
        YTMACEContentContains(token, @[@"topic_chip", @"feed_filter", @"chip_cloud"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Privacy.SearchHistoryDisabled") &&
        YTMACEContentContains(token, @[@"search_history", @"history_suggestion"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") &&
        YTMACEContentContains(token, @[@"paid_promotion", @"paidpromotion"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Ads.PremiumPromosHidden") &&
        YTMACEContentContains(token, @[@"premium_upsell", @"premium_promo"])) {
        return YES;
    }
    if ((YTMACEFeatureEnabled(@"YTMACE.Preference.Ads.PremiumPromosHidden") ||
         YTMACEFeatureEnabled(@"YTMACE.Preference.App.UpdatePromptHidden")) &&
        YTMACEContentContains(token, @[@"update_dialog", @"upgrade_dialog"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.SuggestedVideosHidden") &&
        YTMACEContentContains(token, @[@"suggested_video", @"related_video"])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ContinueWatchingDisabled") &&
        YTMACEContentContains(token, @[
            @"continue_watching", @"continuewatching", @"resume_watching"
        ])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.PauseCardHidden") &&
        YTMACEContentContains(token, @[
            @"shorts_pause", @"reel_pause", @"pause_card", @"pausecard",
            @"paused_state_carousel", @"reelpausedstatecarousel"
        ])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACEContentContains(token, @[
            @"shorts_product", @"product_sticker", @"shopping_carousel",
            @"shopping_destination", @"tagged_product", @"creator_product"
        ])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.StickerAdsHidden") &&
        YTMACEContentContains(token, @[
            @"brand_link_sticker", @"product_sticker", @"promoted_sticker",
            @"sponsored_sticker", @"shorts_ads_shopping"
        ])) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACEContentContains(token, YTMACEProductsMarkers())) {
        return YES;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.MixesHidden") &&
        [identifier isEqualToString:@"feed_nudge_view"]) {
        return YES;
    }
    return NO;
}

static void YTMACEScheduleFixedBarLayout(UIView *view) {
    UIView *bar = nil;
    UIView *walk = view;
    for (NSUInteger depth = 0; walk != nil && depth < 8; depth++) {
        if ([walk.accessibilityIdentifier
                containsString:@"non_scrollable_action_bar"]) {
            bar = walk;
            break;
        }
        walk = walk.superview;
    }
    if (bar == nil) return;
    __weak UIView *weakBar = bar;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *strongBar = weakBar;
        if (strongBar == nil) return;
        [strongBar setNeedsLayout];
        [strongBar layoutIfNeeded];
    });
}

static void YTMACEApplyContentVisibility(UIView *view) {
    YTMACEFeedEnsureFlagObserver();
    if (!atomic_load(&YTMACEContentHideAny) &&
        !atomic_load(&YTMACEFeedActionHideAny)) {
        NSNumber *idleBaseline = objc_getAssociatedObject(
            view, YTMACEContentHiddenAssociation);
        if (idleBaseline == nil) return;
        view.hidden = NO;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view, YTMACEContentHiddenAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    NSString *actionPreference = atomic_load(&YTMACEFeedActionHideAny)
        ? YTMACEActionPreferenceForView(view) : nil;
    if (actionPreference.length != 0) {
        YTMACEEnsureStructuralActionHook();
        UIView *target = YTMACEActionContainer(view);
        BOOL hidden = YTMACEFeatureEnabled(actionPreference);
        NSNumber *baseline = objc_getAssociatedObject(
            target,
            YTMACEContentHiddenAssociation
        );
        if (hidden) {
            if (baseline == nil) {
                objc_setAssociatedObject(target,
                                         YTMACEContentHiddenAssociation, @YES,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            target.hidden = YES;
            target.userInteractionEnabled = NO;
            YTMACERefreshActionCollection(view);
        } else if (baseline != nil) {
            target.hidden = NO;
            target.userInteractionEnabled = YES;
            objc_setAssociatedObject(target,
                                     YTMACEContentHiddenAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        YTMACECompactFixedActionGroup(target);
        YTMACEScheduleFixedBarLayout(view);
        return;
    }

    BOOL hideSuperview = NO;
    BOOL hidden = YTMACEContentShouldHide(view, &hideSuperview);

    UIView *target = hideSuperview ? view.superview : view;
    if (target == nil) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        target,
        YTMACEContentHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(target,
                                     YTMACEContentHiddenAssociation, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        target.hidden = YES;
        target.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        target.hidden = NO;
        target.userInteractionEnabled = YES;
        objc_setAssociatedObject(target,
                                 YTMACEContentHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTMACEConsiderProductDisplayView(UIView *view, NSString *identifier) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        YTMACEProductIdentifierMatches(identifier)) {
        YTMACEHideProductSubtree(view);
    }
}




static void YTMACEDisplayViewDidMove(UIView *receiver, SEL selector) {
    if (OriginalDisplayViewDidMove != NULL) {
        ((void (*)(id, SEL))OriginalDisplayViewDidMove)(receiver, selector);
    }
    YTMACEApplyContentVisibility(receiver);
    YTMACEConsiderProductDisplayView(receiver, receiver.accessibilityIdentifier);
    YTMACEReturnDislikeConsiderView(receiver);
    if (receiver.window != nil) YTMACEShortsTopBarChildMoved(receiver);
}




static BOOL YTMACEViewInsideReelOverlay(UIView *view) {
    UIView *walker = view;
    for (NSUInteger depth = 0; depth < 12 && walker != nil; depth++) {
        if ([walker.accessibilityIdentifier isEqualToString:@"id.reel_overlay"]) {
            return YES;
        }
        walker = walker.superview;
    }
    return NO;
}




static void YTMACEDisplayViewSetIdentifier(UIView *receiver,
                                           SEL selector,
                                           NSString *identifier) {
    if (OriginalDisplayViewSetIdentifier != NULL) {
        ((void (*)(id, SEL, id))OriginalDisplayViewSetIdentifier)(
            receiver,
            selector,
            identifier
        );
    }
    YTMACEApplyContentVisibility(receiver);
    YTMACEConsiderProductDisplayView(receiver, identifier);
}

BOOL YTMACEHomeTabsLayoutActive(void);

static BOOL YTMACEHideTopics(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.TopicsHidden");
}

// The header hooks fold away the bar under the top bar. With the Home and
// Subscriptions tabs layout that bar holds the tabs, and folding it hangs or
// crashes YouTube at launch.
static BOOL YTMACEHideTopicsHeader(void) {
    if (!YTMACEHideTopics()) return NO;
    if (YTMACEHomeTabsLayoutActive()) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ YTMACEDebugLog(@"topics", @"tabs layout, header left alone"); });
        return NO;
    }
    return YES;
}

static char YTMACETabsHeaderKey;

static BOOL YTMACEIsTabTitlesView(id view) {
    if (![view isKindOfClass:UIView.class]) return NO;
    if ([NSStringFromClass([view class]) containsString:@"TabTitles"]) return YES;
    for (UIResponder *r = view; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) {
            return [NSStringFromClass(r.class) containsString:@"TabTitles"];
        }
    }
    return NO;
}

// Same as above for one header: also leaves it alone when its bar holds the
// Home and Subscriptions tabs, which YouTube can turn on from the server.
static BOOL YTMACEHideTopicsHeaderFor(id header) {
    if (!YTMACEHideTopicsHeader()) return NO;
    if (header == nil) return YES;
    if (objc_getAssociatedObject(header, &YTMACETabsHeaderKey) != nil) return NO;
    SEL subheader = NSSelectorFromString(@"subheaderView");
    if ([header respondsToSelector:subheader] &&
        YTMACEIsTabTitlesView(((id (*)(id, SEL))objc_msgSend)(header, subheader))) {
        return NO;
    }
    return YES;
}

static void YTMACECollapseSubheader(id receiver) {
    SEL height = NSSelectorFromString(@"setMaximumSubheaderHeight:");
    if ([receiver respondsToSelector:height]) {
        ((void (*)(id, SEL, double))objc_msgSend)(receiver, height, 0.0);
    }
    for (NSString *name in @[@"hideSubheaderBar", @"disableSubheaderBar",
                             @"setSubheaderHeightToZero",
                             @"resetScrollViewInsetOffset"]) {
        SEL selector = NSSelectorFromString(name);
        if ([receiver respondsToSelector:selector]) {
            ((void (*)(id, SEL))objc_msgSend)(receiver, selector);
        }
    }
    SEL enabled = NSSelectorFromString(@"setSubheaderBarEnabled:");
    if ([receiver respondsToSelector:enabled]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(receiver, enabled, NO);
    }
}

static double YTMACEMaximumSubheaderHeightGetter(id receiver, SEL selector) {
    if (YTMACEHideTopicsHeaderFor(receiver)) return 0.0;
    return OriginalMaximumSubheaderHeightGetter == NULL
        ? 0.0
        : ((double (*)(id, SEL))OriginalMaximumSubheaderHeightGetter)(
            receiver, selector);
}

static double YTMACESubheaderDefaultHeight(id receiver, SEL selector) {
    if (YTMACEHideTopicsHeaderFor(receiver)) return 0.0;
    return OriginalSubheaderDefaultHeight == NULL
        ? 0.0
        : ((double (*)(id, SEL))OriginalSubheaderDefaultHeight)(
            receiver, selector);
}

static void YTMACEPaidContentLayout(UIView *receiver, SEL selector) {
    if (OriginalPaidContentLayout != NULL) {
        ((void (*)(id, SEL))OriginalPaidContentLayout)(receiver, selector);
    }
    BOOL hide = YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden");
    NSNumber *baseline = objc_getAssociatedObject(
        receiver, YTMACEContentHiddenAssociation);
    if (hide) {
        if (baseline == nil) {
            objc_setAssociatedObject(receiver,
                                     YTMACEContentHiddenAssociation, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        receiver.hidden = YES;
        receiver.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        receiver.hidden = NO;
        receiver.userInteractionEnabled = YES;
        objc_setAssociatedObject(receiver,
                                 YTMACEContentHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTMACEPaidContentDidAppear(UIViewController *receiver,
                                       SEL selector,
                                       BOOL animated) {
    if (OriginalPaidContentDidAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalPaidContentDidAppear)(
            receiver, selector, animated);
    }
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden")) return;
    receiver.view.hidden = YES;
    receiver.view.userInteractionEnabled = NO;
    for (NSString *name in @[@"hidePaidContent",
                             @"removePaidContentViewController"]) {
        SEL action = NSSelectorFromString(name);
        if ([receiver respondsToSelector:action]) {
            ((void (*)(id, SEL))objc_msgSend)(receiver, action);
        }
    }
}

static void YTMACEPaidContentPlaybackStarted(id receiver, SEL selector) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") &&
        OriginalPaidContentPlaybackStarted != NULL) {
        ((void (*)(id, SEL))OriginalPaidContentPlaybackStarted)(receiver, selector);
    }
}

static void YTMACESetPaidContentPlayerData(id receiver, SEL selector, id data) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") &&
        OriginalSetPaidContentPlayerData != NULL) {
        ((void (*)(id, SEL, id))OriginalSetPaidContentPlayerData)(
            receiver, selector, data);
    }
}

static void YTMACESetPaidContentRenderer(id receiver, SEL selector, id renderer) {
    if (OriginalSetPaidContentRenderer != NULL) {
        ((void (*)(id, SEL, id))OriginalSetPaidContentRenderer)(
            receiver, selector,
            YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") ? nil : renderer);
    }
}

static BOOL YTMACEHasPaidContentOverlay(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden")) return NO;
    return OriginalHasPaidContentOverlay != NULL &&
        ((BOOL (*)(id, SEL))OriginalHasPaidContentOverlay)(receiver, selector);
}

static id YTMACEPaidContentOverlay(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden")) return nil;
    return OriginalPaidContentOverlay == NULL ? nil :
        ((id (*)(id, SEL))OriginalPaidContentOverlay)(receiver, selector);
}

static void YTMACEOverlayPaidContentPlayerData(id receiver, SEL selector, id data) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") &&
        OriginalOverlayPaidContentPlayerData != NULL) {
        ((void (*)(id, SEL, id))OriginalOverlayPaidContentPlayerData)(
            receiver, selector, data);
    }
}

static void YTMACEInlinePaidContentPlayerData(id receiver, SEL selector, id data) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") &&
        OriginalInlinePaidContentPlayerData != NULL) {
        ((void (*)(id, SEL, id))OriginalInlinePaidContentPlayerData)(
            receiver, selector, data);
    }
}

static void YTMACEDidInsertPlayerOverlay(id receiver, SEL selector,
                                         id provider, id overlay) {
    NSString *identifier = YTMACEContentValue(overlay, @"overlayIdentifier");
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.PaidPromotionHidden") &&
        [identifier isEqualToString:@"player_overlay_paid_content"]) {
        return;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.ProductsHidden") &&
        [identifier isEqualToString:@"player_overlay_product_in_video"]) {
        return;
    }
    if (OriginalDidInsertPlayerOverlay != NULL) {
        ((void (*)(id, SEL, id, id))OriginalDidInsertPlayerOverlay)(
            receiver, selector, provider, overlay);
    }
}

static NSString *YTMACEOwnerName(id view) {
    for (UIResponder *r = [view isKindOfClass:UIResponder.class] ? view : nil; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class]) return NSStringFromClass(r.class);
    }
    return @"-";
}

// With the Home tabs layout the tabs row is the page's subheader. Handing
// YouTube no subheader takes its normal path for pages without one, so the
// row and its space are gone without folding the header, which hangs launch.
static IMP OriginalActiveSubheaderView;

static id YTMACEActiveSubheaderView(id receiver, SEL selector) {
    id view = OriginalActiveSubheaderView == NULL ? nil
        : ((id (*)(id, SEL))OriginalActiveSubheaderView)(receiver, selector);
    if (view != nil && YTMACEHideTopics() &&
        [NSStringFromClass([view class]) containsString:@"TabTitles"]) {
        return nil;
    }
    return view;
}

// The page under it still counts the row's height in its header; leave it out.
static IMP OriginalTotalHeaderHeight;

static double YTMACETotalHeaderHeight(id receiver, SEL selector, double parent, double header,
                                      double subheader) {
    if (subheader > 0.0 && YTMACEHideTopics()) {
        SEL getter = NSSelectorFromString(@"subheaderViewController");
        id controller = [receiver respondsToSelector:getter]
            ? ((id (*)(id, SEL))objc_msgSend)(receiver, getter) : nil;
        if (controller != nil && [NSStringFromClass([controller class]) containsString:@"TabTitles"]) {
            subheader = 0.0;
        }
    }
    return OriginalTotalHeaderHeight == NULL ? parent + header + subheader
        : ((double (*)(id, SEL, double, double, double))OriginalTotalHeaderHeight)(
              receiver, selector, parent, header, subheader);
}

static void YTMACEEnableSubheaderBar(__unsafe_unretained id receiver, SEL selector,
                                     __unsafe_unretained id view) {
    YTMACEDebugLog(@"topics", @"enable subheader view=%@ owner=%@ sub0=%@ tabsActive=%d",
                   NSStringFromClass([view class]), YTMACEOwnerName(view),
                   [view isKindOfClass:UIView.class] && [(UIView *)view subviews].count
                       ? NSStringFromClass([(UIView *)view subviews].firstObject.class) : @"-",
                   YTMACEHomeTabsLayoutActive());
    if (YTMACEIsTabTitlesView(view)) {
        objc_setAssociatedObject(receiver, &YTMACETabsHeaderKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL hide = YTMACEHideTopicsHeaderFor(receiver);
    if (hide) {
        YTMACECollapseSubheader(receiver);
        return;
    }
    if (OriginalEnableSubheaderBar != NULL) {
        ((void (*)(id, SEL, id))OriginalEnableSubheaderBar)(receiver, selector, view);
    }
}

static IMP OriginalChipBarImplUpdate;

static void YTMACEChipBarForward(IMP original, id receiver, SEL selector, id collectionViewController,
                                 id host, id renderer, id browseIdentifier, id sectionList) {
    if (YTMACEHideTopicsHeader()) return;
    if (original != NULL) {
        ((void (*)(id, SEL, id, id, id, id, id))original)(
            receiver, selector, collectionViewController, host, renderer,
            browseIdentifier, sectionList);
    }
}

static void YTMACEChipBarUpdate(__unsafe_unretained id receiver, SEL selector,
                                __unsafe_unretained id collectionViewController,
                                __unsafe_unretained id host,
                                __unsafe_unretained id renderer,
                                __unsafe_unretained id browseIdentifier,
                                __unsafe_unretained id sectionList) {
    YTMACEChipBarForward(OriginalChipBarUpdate, receiver, selector, collectionViewController,
                         host, renderer, browseIdentifier, sectionList);
}

// Newer YouTube renamed the chip bar controller. Loading it reserves the chip
// row above the feed even when the chips are hidden.
static void YTMACEChipBarImplUpdate(__unsafe_unretained id receiver, SEL selector,
                                    __unsafe_unretained id collectionViewController,
                                    __unsafe_unretained id host,
                                    __unsafe_unretained id renderer,
                                    __unsafe_unretained id browseIdentifier,
                                    __unsafe_unretained id sectionList) {
    YTMACEChipBarForward(OriginalChipBarImplUpdate, receiver, selector, collectionViewController,
                         host, renderer, browseIdentifier, sectionList);
}

static void YTMACEChipCloudSetEntry(__unsafe_unretained id receiver, SEL selector,
                                    __unsafe_unretained id entry) {
    if (OriginalChipCloudSetEntry != NULL) {
        ((void (*)(id, SEL, id))OriginalChipCloudSetEntry)(receiver, selector, entry);
    }
    BOOL hide = YTMACEHideTopics();
    if (!hide) return;
    if ([receiver isKindOfClass:UIView.class]) {
        UIView *cell = (UIView *)receiver;
        cell.hidden = YES;
        cell.userInteractionEnabled = NO;
    }
}

static void YTMACEChipCloudLayout(__unsafe_unretained id receiver, SEL selector) {
    if (OriginalChipCloudLayout != NULL) {
        ((void (*)(id, SEL))OriginalChipCloudLayout)(receiver, selector);
    }
    BOOL hide = YTMACEHideTopics();
    if (!hide) return;
    if (![receiver isKindOfClass:UIView.class]) return;
    UIView *cell = (UIView *)receiver;
    cell.hidden = YES;
    cell.userInteractionEnabled = NO;
    CGRect frame = cell.frame;
    if (frame.size.height != 0.0) {
        frame.size.height = 0.0;
        cell.frame = frame;
    }
    for (UIView *subview in cell.subviews) {
        subview.hidden = YES;
    }
}

static IMP OriginalChipViewFrames;

static id YTMACEChipViewFrames(__unsafe_unretained id receiver, SEL selector, double width) {
    if (YTMACEHideTopics()) return nil;
    return OriginalChipViewFrames == NULL ? nil
        : ((id (*)(id, SEL, double))OriginalChipViewFrames)(receiver, selector, width);
}

// Newer Subscriptions headers draw the chips as an element row under the
// channel avatars. Mark that row when it's built, then hide it and leave its
// height out of the header.
static char YTMACESubsChipRowKey;
static IMP OriginalSubsLoadElement;
static IMP OriginalSubsHeaderSize;
static IMP OriginalSubsHeaderLayout;

static NSArray *YTMACESubsElementViews(id header) {
    Ivar ivar = header != nil ? class_getInstanceVariable(object_getClass(header), "_elementViews") : NULL;
    id views = ivar != NULL ? object_getIvar(header, ivar) : nil;
    return [views isKindOfClass:NSArray.class] ? [views copy] : @[];
}

static void YTMACESubsLoadElement(id receiver, SEL selector, id renderer) {
    UIView *header = [receiver isKindOfClass:UIViewController.class] && [(UIViewController *)receiver isViewLoaded]
        ? [(UIViewController *)receiver view] : nil;
    NSArray *before = YTMACESubsElementViews(header);
    if (OriginalSubsLoadElement != NULL) {
        ((void (*)(id, SEL, id))OriginalSubsLoadElement)(receiver, selector, renderer);
    }
    NSData *bytes = YTMACESectionBytes(renderer);
    static const char marker[] = "subscriptions_chip_bar";
    if (bytes.length == 0 || memmem(bytes.bytes, bytes.length, marker, sizeof(marker) - 1) == NULL) return;
    for (id view in YTMACESubsElementViews(header)) {
        if (![before containsObject:view]) {
            objc_setAssociatedObject(view, &YTMACESubsChipRowKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    [header setNeedsLayout];
}

static BOOL YTMACEIsSubsChipRow(UIView *view) {
    return YTMACEHideTopics() && objc_getAssociatedObject(view, &YTMACESubsChipRowKey) != nil;
}

static CGSize YTMACESubsHeaderSize(id receiver, SEL selector, CGSize size) {
    CGSize result = OriginalSubsHeaderSize == NULL ? CGSizeZero
        : ((CGSize (*)(id, SEL, CGSize))OriginalSubsHeaderSize)(receiver, selector, size);
    for (UIView *view in YTMACESubsElementViews(receiver)) {
        if (!YTMACEIsSubsChipRow(view)) continue;
        CGFloat height = CGRectGetHeight(view.frame);
        if (height <= 0.0) height = [view sizeThatFits:size].height;
        result.height = MAX(0.0, result.height - height);
    }
    return result;
}

static void YTMACESubsHeaderLayout(id receiver, SEL selector) {
    if (OriginalSubsHeaderLayout != NULL) {
        ((void (*)(id, SEL))OriginalSubsHeaderLayout)(receiver, selector);
    }
    if (!YTMACEHideTopics()) return;
    BOOL found = NO;
    for (UIView *view in YTMACESubsElementViews(receiver)) {
        if (objc_getAssociatedObject(view, &YTMACESubsChipRowKey) == nil) {
            for (UIView *child in view.subviews) {
                if ([child.accessibilityIdentifier containsString:@"subscriptions_chip_bar"]) {
                    objc_setAssociatedObject(view, &YTMACESubsChipRowKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    found = YES;
                }
            }
        }
        if (YTMACEIsSubsChipRow(view)) view.hidden = YES;
    }
    // The rows are laid out from the bottom up; with the chips gone, stack
    // the rest from the top so the avatars don't end up above the header.
    BOOL hiding = NO;
    for (UIView *view in YTMACESubsElementViews(receiver)) hiding = hiding || YTMACEIsSubsChipRow(view);
    if (hiding) {
        CGFloat y = 0.0;
        for (UIView *view in YTMACESubsElementViews(receiver)) {
            if (view.hidden) continue;
            CGRect frame = view.frame;
            frame.origin.y = y;
            view.frame = frame;
            y += CGRectGetHeight(frame);
        }
    }
    if (!found) return;
    // The header's height was measured with the chips; measure it again.
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIResponder *r = receiver; r != nil; r = r.nextResponder) {
            SEL refresh = NSSelectorFromString(@"refreshHeaderHeight");
            if ([r respondsToSelector:refresh]) {
                ((void (*)(id, SEL))objc_msgSend)(r, refresh);
                break;
            }
        }
    });
}

// Voice search: the mic next to search in the top bar and in the search bar.
static IMP OriginalRightButtonsLayout;
static IMP OriginalSearchBarLayout;

static BOOL YTMACEVoiceSearchHidden(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Search.VoiceButtonHidden");
}

static BOOL YTMACEIsVoiceButton(UIView *view) {
    if (![view isKindOfClass:UIControl.class]) return NO;
    UIControl *control = (UIControl *)view;
    for (id target in control.allTargets) {
        for (NSString *action in [control actionsForTarget:target forControlEvent:UIControlEventTouchUpInside]) {
            if ([action.lowercaseString containsString:@"voice"]) return YES;
        }
    }
    return NO;
}

static void YTMACERightButtonsLayout(id receiver, SEL selector) {
    if (YTMACEVoiceSearchHidden() && [receiver isKindOfClass:UIView.class]) {
        for (UIView *button in ((UIView *)receiver).subviews) {
            if (YTMACEIsVoiceButton(button)) button.hidden = YES;
        }
    }
    if (OriginalRightButtonsLayout != NULL) ((void (*)(id, SEL))OriginalRightButtonsLayout)(receiver, selector);
}

static IMP OriginalSearchViewLayout;

// The search screen's round mic sits right of the search bar; hide it and
// let the bar take its space.
static void YTMACESearchViewLayout(id receiver, SEL selector) {
    if (OriginalSearchViewLayout != NULL) ((void (*)(id, SEL))OriginalSearchViewLayout)(receiver, selector);
    if (!YTMACEVoiceSearchHidden() || ![receiver isKindOfClass:UIView.class]) return;
    for (UIView *row in ((UIView *)receiver).subviews) {
        UIView *mic = nil;
        for (UIView *child in row.subviews) {
            if (YTMACEIsVoiceButton(child)) mic = child;
        }
        if (mic == nil) continue;
        mic.hidden = YES;
        for (UIView *child in row.subviews) {
            if (child == mic || child.hidden) continue;
            CGRect frame = child.frame;
            if (CGRectGetMaxX(frame) <= CGRectGetMinX(mic.frame) && CGRectGetWidth(frame) > 100.0) {
                frame.size.width = CGRectGetMaxX(mic.frame) - CGRectGetMinX(frame);
                child.frame = frame;
            }
        }
    }
}

static void YTMACESearchBarLayout(id receiver, SEL selector) {
    if (OriginalSearchBarLayout != NULL) ((void (*)(id, SEL))OriginalSearchBarLayout)(receiver, selector);
    if (!YTMACEVoiceSearchHidden()) return;
    SEL getter = NSSelectorFromString(@"voiceButton");
    id button = [receiver respondsToSelector:getter] ? ((id (*)(id, SEL))objc_msgSend)(receiver, getter) : nil;
    if ([button isKindOfClass:UIView.class]) ((UIView *)button).hidden = YES;
}

static void YTMACESubsSetChipFilterView(__unsafe_unretained id receiver, SEL selector,
                                        __unsafe_unretained id view) {
    BOOL hide = YTMACEHideTopics();
    if (hide) return;
    if (OriginalSubsSetChipFilterView != NULL) {
        ((void (*)(id, SEL, id))OriginalSubsSetChipFilterView)(receiver, selector, view);
    }
}

static void YTMACESubsChipFilter(__unsafe_unretained id receiver, SEL selector,
                                 __unsafe_unretained id model) {
    BOOL hide = YTMACEHideTopics();
    if (hide) return;
    if (OriginalSubsChipFilter != NULL) {
        ((void (*)(id, SEL, id))OriginalSubsChipFilter)(receiver, selector, model);
    }
}

static void YTMACEMaximumSubheaderHeight(__unsafe_unretained id receiver,
                                        SEL selector, double height) {
    BOOL hide = YTMACEHideTopicsHeaderFor(receiver);
    if (hide) height = 0.0;
    if (OriginalMaximumSubheaderHeight != NULL) {
        ((void (*)(id, SEL, double))OriginalMaximumSubheaderHeight)(
            receiver, selector, height);
    }
}

static void YTMACESetHeaderHeights(id receiver, SEL selector,
                                    double headerHeight,
                                    double subheaderHeight,
                                    double topOffset,
                                    BOOL animated) {
    if (YTMACEHideTopicsHeaderFor(receiver)) {
        subheaderHeight = 0.0;
    }
    if (OriginalSetHeaderHeights != NULL) {
        ((void (*)(id, SEL, double, double, double, BOOL))OriginalSetHeaderHeights)(
            receiver, selector, headerHeight, subheaderHeight, topOffset, animated);
    }
}

static BOOL YTMACEShouldHideSubheader(id receiver, SEL selector) {
    if (YTMACEHideTopicsHeaderFor(receiver)) return YES;
    return OriginalShouldHideSubheader != NULL &&
        ((BOOL (*)(id, SEL))OriginalShouldHideSubheader)(receiver, selector);
}

static void YTMACEAddSections(id receiver, SEL selector, NSArray *sections) {
    if (OriginalAddSections != NULL) {
        YTMACEEnsureStructuralActionHook();
        NSArray *filtered = YTMACEFilteredFeedSections(receiver, sections);
        ((void (*)(id, SEL, id))OriginalAddSections)(
            receiver, selector, filtered);
    }
}

static IMP OriginalSetupSectionList;

static BOOL YTMACEIsGuidelinesSection(id section) {
    NSData *pattern = [@"community_guidelines.eml" dataUsingEncoding:NSASCIIStringEncoding];
    NSData *bytes = YTMACESectionBytes(section) ?: YTMACEDescendantBytes(section);
    if (bytes.length == 0 ||
        [bytes rangeOfData:pattern options:0
                     range:NSMakeRange(0, bytes.length)].location == NSNotFound) {
        return NO;
    }
    id itemSection = YTMACEFastChildSel(section, YTMACESelItemSectionRenderer) ?: section;
    return YTMACEFastContents(itemSection).count <= 1;
}

static void YTMACEStripGuidelinesSections(id model) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentGuidelinesHidden")) {
        return;
    }
    NSArray *sections = YTMACEFastContents(model);
    if (![sections isKindOfClass:NSMutableArray.class] || sections.count == 0) return;
    NSIndexSet *drop = [sections indexesOfObjectsPassingTest:
        ^BOOL(id section, __unused NSUInteger index, __unused BOOL *stop) {
        return YTMACEIsGuidelinesSection(section);
    }];
    if (drop.count == 0) return;
    [(NSMutableArray *)sections removeObjectsAtIndexes:drop];
}

static void YTMACESetupSectionList(id receiver, SEL selector, id model, BOOL loadingMore,
                                   BOOL refreshing, BOOL preserveHeader) {
    YTMACEStripGuidelinesSections(model);
    if (OriginalSetupSectionList != NULL) {
        ((void (*)(id, SEL, id, BOOL, BOOL, BOOL))OriginalSetupSectionList)(
            receiver, selector, model, loadingMore, refreshing, preserveHeader);
    }
}

// Suggested videos and comments under the player are sections of the watch
// next list. Depending on the layout YouTube serves, that list also holds the
// title and buttons, so drop just those sections instead of hiding the view.
static IMP OriginalWatchNextFilteredSections;

static BOOL YTMACEWatchNextSectionIs(id controller, NSString *check, id section) {
    SEL selector = NSSelectorFromString(check);
    return [controller respondsToSelector:selector] &&
        ((BOOL (*)(id, SEL, id))objc_msgSend)(controller, selector, section);
}

// With suggestions hidden, keep only the video's own sections (title and
// buttons, comments, guidelines); posts, shelves and more videos all go.
static BOOL YTMACEWatchNextKeepSection(id controller, id section, BOOL hideSuggested, BOOL hideComments) {
    if (YTMACEWatchNextSectionIs(controller, @"isCommentItemSectionRenderer:", section) ||
        YTMACEWatchNextSectionIs(controller, @"isCommentGhostCardItemSectionRenderer:", section)) {
        return !hideComments;
    }
    if (!hideSuggested) return YES;
    return YTMACEWatchNextSectionIs(controller, @"containsMetadataRenderer:", section) ||
        YTMACEWatchNextSectionIs(controller, @"isVideoMetadataGhostCardItemSectionRenderer:", section) ||
        YTMACEWatchNextSectionIs(controller, @"isCommunityGuidelinesItemSectionRenderer:", section) ||
        YTMACEWatchNextSectionIs(controller, @"containsClarificationRenderer:", section);
}

static id YTMACEWatchNextFilter(id controller, id sections) {
    const BOOL hideSuggested = YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.SuggestedVideosHidden");
    const BOOL hideComments = YTMACEFeatureEnabled(@"YTMACE.Preference.Overlay.CommentsHidden");
    if ((!hideSuggested && !hideComments) || ![sections isKindOfClass:NSArray.class]) return sections;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[sections count]];
    for (id section in (NSArray *)sections) {
        if (YTMACEWatchNextKeepSection(controller, section, hideSuggested, hideComments)) [kept addObject:section];
    }
    if (kept.count != [sections count]) {
        YTMACEDebugLog(@"watchnext", @"removed %lu of %lu sections", (unsigned long)([sections count] - kept.count),
                       (unsigned long)[sections count]);
    }
    return kept;
}

static id YTMACEWatchNextFilteredSections(id receiver, SEL selector, id sections) {
    id filtered = ((id (*)(id, SEL, id))OriginalWatchNextFilteredSections)(receiver, selector, sections);
    return YTMACEWatchNextFilter(receiver, filtered);
}

// More sections arrive here as the list scrolls.
static IMP OriginalWatchNextAddSections;

static void YTMACEWatchNextAddSections(id receiver, SEL selector, id sections) {
    ((void (*)(id, SEL, id))OriginalWatchNextAddSections)(receiver, selector, YTMACEWatchNextFilter(receiver, sections));
}

// Normal Home Layout: YouTube's Home header recomputes the feed's top inset in
// updateCollectionViewInsetsIfNeeded, and when the inset changes it scrolls the
// feed back to the top. While that runs, drop a snap to the top of a feed that
// is scrolled down.
static IMP OriginalComboInsets;
static NSInteger YTMACEComboInsetsDepth;

static void YTMACEComboInsets(UIViewController *receiver, SEL selector) {
    YTMACEComboInsetsDepth++;
    ((void (*)(id, SEL))OriginalComboInsets)(receiver, selector);
    YTMACEComboInsetsDepth--;
}

static IMP OriginalFeedJumpSetOffset;

static void YTMACEFeedJumpSetOffset(UIScrollView *receiver, SEL selector, CGPoint offset) {
    const CGFloat before = receiver.contentOffset.y;
    const BOOL toTop = fabs(offset.y + receiver.adjustedContentInset.top) < 1.5 ||
        fabs(offset.y + receiver.contentInset.top) < 1.5;
    if (YTMACEComboInsetsDepth > 0 && before > 0.0 && toTop &&
        YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeTabsHidden")) {
        YTMACEDebugLog(@"feedreload", @"kept feed at %.0f (skipped snap to %.0f)", before, offset.y);
        return;
    }
    ((void (*)(id, SEL, CGPoint))OriginalFeedJumpSetOffset)(receiver, selector, offset);
}

// Normal Home Layout puts a filter chip row under Home's header. The header
// view counts that row at YouTube's default 60pt while its controller counts
// the real height (48pt), so the two keep swapping the feed's top inset and
// the controller sends the feed back to the top each time.
static IMP OriginalComboViewContentInset;

static void YTMACEComboViewContentInset(UIView *receiver, SEL selector) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeTabsHidden")) {
        ((void (*)(id, SEL))OriginalComboViewContentInset)(receiver, selector);
        return;
    }
    static Class containerClass;
    if (containerClass == Nil) containerClass = NSClassFromString(@"YTSubheaderContainerView");
    UIView *container = nil;
    for (UIView *child in receiver.subviews) {
        if (containerClass != Nil && [child isKindOfClass:containerClass]) container = child;
    }
    // The feed is further down, under the header's wrapper view.
    UICollectionView *list = nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:receiver.subviews];
    for (NSUInteger visited = 0; queue.count != 0 && visited < 60; visited++) {
        UIView *next = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (next == container) continue;
        if ([next isKindOfClass:UICollectionView.class] && CGRectGetHeight(next.bounds) > 300.0) {
            list = (UICollectionView *)next;
            break;
        }
        [queue addObjectsFromArray:next.subviews];
    }
    const CGFloat before = list.contentInset.top;
    ((void (*)(id, SEL))OriginalComboViewContentInset)(receiver, selector);
    UIView *bar = container.subviews.firstObject;
    if (list == nil || bar == nil || container.hidden) return;
    if (![NSStringFromClass([bar.nextResponder class]) containsString:@"FeedFilterChipBar"]) return;
    // This adds room for a 60pt chip row, but the row is 48pt. Undo the extra
    // 12pt so it matches the header controller's inset and the two don't swap.
    UIEdgeInsets insets = list.contentInset;
    const CGFloat added = insets.top - before;
    if (added < 10.5 || added > 13.5) return;
    const CGPoint offset = list.contentOffset;
    const BOOL atTop = offset.y <= -insets.top + 1.0;
    insets.top = before;
    list.contentInset = insets;
    if (atTop) list.contentOffset = CGPointMake(offset.x, -before);
    YTMACEDebugLog(@"feedreload", @"chip row inset %.0f->%.0f offset %.0f->%.0f", before + added, before, offset.y,
                   list.contentOffset.y);
}

void YTMACEInstallContentVisibilityHooks(void) {
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView", @"updateCollectionViewContentInset",
                              (IMP)YTMACEComboViewContentInset, &OriginalComboViewContentInset);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboViewController", @"updateCollectionViewInsetsIfNeeded",
                              (IMP)YTMACEComboInsets, &OriginalComboInsets);
    YTMACEInstallInstanceHook(@"UICollectionView", @"setContentOffset:",
                              (IMP)YTMACEFeedJumpSetOffset, &OriginalFeedJumpSetOffset);
    YTMACEInstallInstanceHook(@"YTWatchNextResultsViewController", @"filteredSectionsFromArray:",
                              (IMP)YTMACEWatchNextFilteredSections, &OriginalWatchNextFilteredSections);
    YTMACEInstallInstanceHook(@"YTWatchNextResultsViewController", @"addSectionsFromArray:",
                              (IMP)YTMACEWatchNextAddSections, &OriginalWatchNextAddSections);
    YTMACEInstallInstanceHook(
        @"YTAppCollectionViewController",
        @"setupSectionListWithModel:isLoadingMore:isRefreshingFromContinuation:"
         "shouldPreserveHeaderOnRefresh:",
        (IMP)YTMACESetupSectionList, &OriginalSetupSectionList);
    __unused NSArray<NSNumber *> *actionHooks = @[
        @(YTMACEInstallInstanceHook(@"YTISlimVideoScrollableActionBarRenderer",
                                    @"actionButtonsArray",
                                    (IMP)YTMACEScrollableActionButtonsArray,
                                    &OriginalScrollableActionButtonsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoScrollableActionBarRenderer",
                                    @"actionBarButtonsArray",
                                    (IMP)YTMACEScrollableActionBarButtonsArray,
                                    &OriginalScrollableActionBarButtonsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoScrollableActionBarRenderer",
                                    @"buttonsArray",
                                    (IMP)YTMACEScrollableButtonsArray,
                                    &OriginalScrollableButtonsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoScrollableActionBarRenderer",
                                    @"actionsArray",
                                    (IMP)YTMACEScrollableActionsArray,
                                    &OriginalScrollableActionsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoActionBarRenderer",
                                    @"actionButtonsArray",
                                    (IMP)YTMACEActionButtonsArray,
                                    &OriginalActionButtonsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoActionBarRenderer",
                                    @"actionBarButtonsArray",
                                    (IMP)YTMACEActionBarButtonsArray,
                                    &OriginalActionBarButtonsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoActionBarRenderer",
                                    @"buttonsArray",
                                    (IMP)YTMACEButtonsArray,
                                    &OriginalButtonsArray)),
        @(YTMACEInstallInstanceHook(@"YTISlimVideoActionBarRenderer",
                                    @"actionsArray",
                                    (IMP)YTMACEActionsArray,
                                    &OriginalActionsArray))
    ];
    YTMACEInstallInstanceHook(@"YTSlimVideoDetailsActionView",
                              @"didMoveToWindow",
                              (IMP)YTMACEActionViewDidMove,
                              &OriginalActionViewDidMove);
    YTMACEEnsureStructuralActionHook();
    YTMACEEnsureActionCellControllerHooks();
    YTMACEEnsureActionCollectionLayoutHook();
    YTMACEScheduleStructuralActionHook();
    YTMACEInstallInstanceHook(@"YTSlimVideoScrollableDetailsActionsView",
                              @"didMoveToWindow",
                              (IMP)YTMACEActionsViewDidMove,
                              &OriginalActionsViewDidMove);
    YTMACEInstallInstanceHook(@"YTSlimVideoScrollableActionBarCell",
                              @"didMoveToWindow",
                              (IMP)YTMACEActionCellDidMove,
                              &OriginalActionCellDidMove);
    YTMACEInstallInstanceHook(@"_ASDisplayView",
                              @"didMoveToWindow",
                              (IMP)YTMACEDisplayViewDidMove,
                              &OriginalDisplayViewDidMove);
    YTMACEInstallInstanceHook(@"_ASDisplayView",
                              @"setAccessibilityIdentifier:",
                              (IMP)YTMACEDisplayViewSetIdentifier,
                              &OriginalDisplayViewSetIdentifier);
    YTMACEInstallInstanceHook(@"YTInnerTubeCollectionViewController",
                              @"addSectionsFromArray:",
                              (IMP)YTMACEAddSections,
                              &OriginalAddSections);
    YTMACEInstallInstanceHook(@"YTInnerTubeCollectionViewController",
                              @"sectionControllersForSectionRenderers:reloadingSectionControllerByRenderer:",
                              (IMP)YTMACESectionControllers,
                              &OriginalSectionControllers);
    YTMACEInstallInstanceHook(@"YTVariableHeightHeaderViewController",
                              @"totalHeaderHeightWithParentHeight:headerHeight:subheaderHeight:",
                              (IMP)YTMACETotalHeaderHeight, &OriginalTotalHeaderHeight);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboViewController", @"activeSubheaderViewFromProvider",
                              (IMP)YTMACEActiveSubheaderView, &OriginalActiveSubheaderView);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView",
                              @"enableSubheaderBarWithView:",
                              (IMP)YTMACEEnableSubheaderBar,
                              &OriginalEnableSubheaderBar);
    YTMACEInstallInstanceHook(@"YTFeedFilterChipBarController",
                              @"updateWithCollectionViewController:feedFilterChipBarHost:feedFilterChipBarRenderer:browseIdentifier:sectionList:",
                              (IMP)YTMACEChipBarUpdate,
                              &OriginalChipBarUpdate);
    YTMACEInstallInstanceHook(@"YTFeedFilterChipBarControllerImpl",
                              @"updateWithCollectionViewController:feedFilterChipBarHost:feedFilterChipBarRenderer:browseIdentifier:sectionList:",
                              (IMP)YTMACEChipBarImplUpdate,
                              &OriginalChipBarImplUpdate);
    YTMACEInstallInstanceHook(@"YTChipCloudCell",
                              @"setEntry:",
                              (IMP)YTMACEChipCloudSetEntry,
                              &OriginalChipCloudSetEntry);
    YTMACEInstallInstanceHook(@"YTMySubsFilterHeaderViewController",
                              @"loadChipFilterFromModel:",
                              (IMP)YTMACESubsChipFilter,
                              &OriginalSubsChipFilter);
    YTMACEInstallInstanceHook(@"YTChipCloudCell",
                              @"layoutSubviews",
                              (IMP)YTMACEChipCloudLayout,
                              &OriginalChipCloudLayout);
    YTMACEInstallInstanceHook(@"YTChipCloudCell",
                              @"framesForChipViewsWithWidth:",
                              (IMP)YTMACEChipViewFrames,
                              &OriginalChipViewFrames);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView",
                              @"setMaximumSubheaderHeight:",
                              (IMP)YTMACEMaximumSubheaderHeight,
                              &OriginalMaximumSubheaderHeight);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView",
                              @"maximumSubheaderHeight",
                              (IMP)YTMACEMaximumSubheaderHeightGetter,
                              &OriginalMaximumSubheaderHeightGetter);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView",
                              @"subheaderDefaultHeight",
                              (IMP)YTMACESubheaderDefaultHeight,
                              &OriginalSubheaderDefaultHeight);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView",
                              @"setHeaderHeight:subheaderHeight:topOffset:animated:",
                              (IMP)YTMACESetHeaderHeights,
                              &OriginalSetHeaderHeights);
    YTMACEInstallInstanceHook(@"YTHeaderContentComboView",
                              @"shouldHideSubHeader",
                              (IMP)YTMACEShouldHideSubheader,
                              &OriginalShouldHideSubheader);
    YTMACEInstallInstanceHook(@"YTRightNavigationButtons", @"layoutSubviews",
                              (IMP)YTMACERightButtonsLayout, &OriginalRightButtonsLayout);
    YTMACEInstallInstanceHook(@"YTSearchView", @"layoutSubviews",
                              (IMP)YTMACESearchViewLayout, &OriginalSearchViewLayout);
    YTMACEInstallInstanceHook(@"YTSearchBarView", @"layoutSubviews",
                              (IMP)YTMACESearchBarLayout, &OriginalSearchBarLayout);
    YTMACEInstallInstanceHook(@"YTMySubsFilterHeaderViewController", @"loadElementRenderer:",
                              (IMP)YTMACESubsLoadElement, &OriginalSubsLoadElement);
    YTMACEInstallInstanceHook(@"YTMySubsFilterHeaderView", @"sizeThatFits:",
                              (IMP)YTMACESubsHeaderSize, &OriginalSubsHeaderSize);
    YTMACEInstallInstanceHook(@"YTMySubsFilterHeaderView", @"layoutSubviews",
                              (IMP)YTMACESubsHeaderLayout, &OriginalSubsHeaderLayout);
    YTMACEInstallInstanceHook(@"YTMySubsFilterHeaderView",
                              @"setChipFilterView:",
                              (IMP)YTMACESubsSetChipFilterView,
                              &OriginalSubsSetChipFilterView);
    YTMACEInstallInstanceHook(@"YTPaidContentOverlayView",
                              @"layoutSubviews",
                              (IMP)YTMACEPaidContentLayout,
                              &OriginalPaidContentLayout);
    YTMACEInstallInstanceHook(@"YTPaidContentViewController",
                              @"viewDidAppear:",
                              (IMP)YTMACEPaidContentDidAppear,
                              &OriginalPaidContentDidAppear);
    YTMACEInstallInstanceHook(@"YTPaidContentController",
                              @"playbackDidStart",
                              (IMP)YTMACEPaidContentPlaybackStarted,
                              &OriginalPaidContentPlaybackStarted);
    YTMACEInstallInstanceHook(@"YTPaidContentController",
                              @"setPaidContentWithPlayerData:",
                              (IMP)YTMACESetPaidContentPlayerData,
                              &OriginalSetPaidContentPlayerData);
    YTMACEInstallInstanceHook(@"YTPaidContentViewController",
                              @"setPaidContentRenderer:",
                              (IMP)YTMACESetPaidContentRenderer,
                              &OriginalSetPaidContentRenderer);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"hasPaidContentOverlay",
                              (IMP)YTMACEHasPaidContentOverlay,
                              &OriginalHasPaidContentOverlay);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"paidContentOverlay",
                              (IMP)YTMACEPaidContentOverlay,
                              &OriginalPaidContentOverlay);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"setPaidContentWithPlayerData:",
                              (IMP)YTMACEOverlayPaidContentPlayerData,
                              &OriginalOverlayPaidContentPlayerData);
    YTMACEInstallInstanceHook(@"YTInlineMutedPlaybackPlayerOverlayViewController",
                              @"setPaidContentWithPlayerData:",
                              (IMP)YTMACEInlinePaidContentPlayerData,
                              &OriginalInlinePaidContentPlayerData);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerOverlayProvider:didInsertPlayerOverlay:",
                              (IMP)YTMACEDidInsertPlayerOverlay,
                              &OriginalDidInsertPlayerOverlay);
}
