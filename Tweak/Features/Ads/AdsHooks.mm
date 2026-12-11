#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdint.h>
#import <string.h>

static IMP OriginalShouldBlockUpgradeDialog;
static IMP OriginalAdShieldSignals;
static IMP OriginalAdShieldSignalsWithoutIDFA;
static IMP OriginalAdsDecorateContext;
static IMP OriginalAccountAdsDecorateContext;
static IMP OriginalPlayerAdsArray;
static IMP OriginalAdSlotsArray;
static IMP OriginalAdPlacementsArray;
static IMP OriginalAdBreakParams;
static IMP OriginalAdNextParams;
static IMP OriginalAdParams;
static IMP OriginalEnableSkippableAd;
static IMP OriginalMDXSessionImplAdPlaying;
static IMP OriginalIsPlayingAd;
static IMP OriginalIsPlayingAdSurvey;
static IMP OriginalIsPlayingAdIntro;
static IMP OriginalCreateAdsPlaybackCoordinator;
static IMP OriginalReelContentModel;
static IMP OriginalReelShouldDisplay;
static IMP OriginalCompanionAd;
static IMP OriginalHasCompanionAdRenderer;
static IMP OriginalHasAppPromoCompanionAdRenderer;
static IMP OriginalHasShoppingCompanionAdRenderer;
static const void *YTMACEAdObjectAssociation = &YTMACEAdObjectAssociation;
static const void *YTMACESectionContentsAssociation =
    &YTMACESectionContentsAssociation;
static const void *YTMACESectionContentCountAssociation =
    &YTMACESectionContentCountAssociation;
static IMP OriginalURLSessionTaskResume;

static const char * const YTMACEAdMarkers[] = {
    "eml.ad",
    "eml_ad",
    "pagead/",
    "yt-ads-web-view-id",
    "compact_promoted",
    "grid_promoted",
    "promoted_sparkles",
    "promoted_discovery",
    "promoted_15_click",
    "promoted_native_text",
    ".promoted_video",
    "_promoted_video",
    "promoted_app_install",
    "promoted_text_banner",
    "shopping_ad_info_card",
    ".display_ad",
    "_display_ad",
    ".infeed_ad",
    "_infeed_ad",
    ".ad_slot",
    "_ad_slot",
    ".ad_badge",
    "_ad_badge",
    ".native_ad_badge",
    "_native_ad_badge",
    ".simple_ad_badge",
    "_simple_ad_badge",
    "YTIReelNonVideoAdsCustomData",
    "reelNonVideoAdsCustomData",
    "YTIReelNonVideoAdsCustomData_reelNonVideoAdsCustomData",
    "adsVideoWithContext",
    "ads_video_with_context",
    "shorts_ad",
    "shortsAd",
    "reel_ad",
    "reelAd"
};

typedef struct {
    int16_t next[128];
    int16_t fail;
    BOOL terminal;
} YTMACEAdTrieNode;

static YTMACEAdTrieNode YTMACEAdTrie[512];
static int32_t YTMACEAdTrieCount;

static void YTMACEAdTrieReset(int32_t node) {
    for (NSUInteger byte = 0; byte < 128; byte++) {
        YTMACEAdTrie[node].next[byte] = -1;
    }
    YTMACEAdTrie[node].fail = 0;
    YTMACEAdTrie[node].terminal = NO;
}

static void YTMACEAdTrieInsert(const char *marker) {
    int32_t state = 0;
    for (const unsigned char *byte = (const unsigned char *)marker;
         *byte != '\0'; byte++) {
        if (*byte >= 128) return;
        if (YTMACEAdTrie[state].next[*byte] < 0) {
            const int32_t capacity =
                (int32_t)(sizeof(YTMACEAdTrie) / sizeof(YTMACEAdTrie[0]));
            // Out of room: skip the rest of this marker instead of writing
            // past the table.
            if (YTMACEAdTrieCount + 1 >= capacity) return;
            int32_t node = ++YTMACEAdTrieCount;
            YTMACEAdTrieReset(node);
            YTMACEAdTrie[state].next[*byte] = (int16_t)node;
        }
        state = YTMACEAdTrie[state].next[*byte];
    }
    YTMACEAdTrie[state].terminal = YES;
}

static void YTMACEAdTrieBuild(void) {
    YTMACEAdTrieCount = 0;
    YTMACEAdTrieReset(0);
    NSUInteger markerCount = sizeof(YTMACEAdMarkers) / sizeof(YTMACEAdMarkers[0]);
    for (NSUInteger marker = 0; marker < markerCount; marker++) {
        YTMACEAdTrieInsert(YTMACEAdMarkers[marker]);
    }

    int16_t queue[512];
    int32_t head = 0;
    int32_t tail = 0;
    for (NSUInteger byte = 0; byte < 128; byte++) {
        int16_t next = YTMACEAdTrie[0].next[byte];
        if (next < 0) {
            YTMACEAdTrie[0].next[byte] = 0;
        } else {
            queue[tail++] = next;
        }
    }
    while (head < tail) {
        int16_t state = queue[head++];
        int16_t failure = YTMACEAdTrie[state].fail;
        YTMACEAdTrie[state].terminal =
            YTMACEAdTrie[state].terminal || YTMACEAdTrie[failure].terminal;
        for (NSUInteger byte = 0; byte < 128; byte++) {
            int16_t next = YTMACEAdTrie[state].next[byte];
            if (next < 0) {
                YTMACEAdTrie[state].next[byte] =
                    YTMACEAdTrie[failure].next[byte];
            } else {
                YTMACEAdTrie[next].fail =
                    YTMACEAdTrie[failure].next[byte];
                queue[tail++] = next;
            }
        }
    }
}

static BOOL YTMACEAdBytes(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    int32_t state = 0;
    for (NSUInteger index = 0; index < length; index++) {
        uint8_t byte = bytes[index];
        if (byte >= 128) {
            state = 0;
            continue;
        }
        state = YTMACEAdTrie[state].next[byte];
        if (YTMACEAdTrie[state].terminal) return YES;
    }
    return NO;
}

static BOOL YTMACEAdsHostMatches(NSString *host, NSString *suffix) {
    NSUInteger hostLength = host.length;
    NSUInteger suffixLength = suffix.length;
    if (hostLength < suffixLength) return NO;
    if (![host hasSuffix:suffix]) return NO;
    if (hostLength == suffixLength) return YES;
    return [host characterAtIndex:hostLength - suffixLength - 1] == '.';
}

static BOOL YTMACEAdsHostIsBlocked(NSString *host) {
    if (host.length == 0) return NO;
    return YTMACEAdsHostMatches(host, @"doubleclick.net") ||
        YTMACEAdsHostMatches(host, @"googleadservices.com") ||
        YTMACEAdsHostMatches(host, @"googlesyndication.com");
}

static BOOL YTMACEAdsURLIsBlocked(NSURL *URL) {
    NSString *host = URL.host.lowercaseString;
    if (YTMACEAdsHostIsBlocked(host)) return YES;
    if (YTMACEAdsHostMatches(host, @"youtube.com") ||
        YTMACEAdsHostMatches(host, @"google.com")) {
        NSString *path = URL.path.lowercaseString;
        return [path hasPrefix:@"/pagead/"] ||
            [path hasPrefix:@"/ads/"] ||
            [path hasPrefix:@"/api/stats/ads"];
    }
    return NO;
}

// AVFoundation download tasks (YouTube's offline downloads) throw on
// currentRequest, which crashed every launch while one was queued.
static NSURLRequest *YTMACETaskRequest(NSURLSessionTask *task) {
    static Class assetTask, aggregateTask;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        assetTask = NSClassFromString(@"AVAssetDownloadTask");
        aggregateTask = NSClassFromString(@"AVAggregateAssetDownloadTask");
    });
    if ((assetTask != Nil && [task isKindOfClass:assetTask]) ||
        (aggregateTask != Nil && [task isKindOfClass:aggregateTask])) return nil;
    @try {
        return task.currentRequest ?: task.originalRequest;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void YTMACEURLSessionTaskResume(NSURLSessionTask *task, SEL selector) {
    NSURLRequest *request = YTMACETaskRequest(task);
    if (YTMACEShouldBlockPlaybackHeartbeat(request.URL) ||
        (YTMACEFeatureEnabled(YTMACENoAdsKey) && YTMACEAdsURLIsBlocked(request.URL))) {
        [task cancel];
        return;
    }
    if (OriginalURLSessionTaskResume != NULL) {
        ((void (*)(id, SEL))OriginalURLSessionTaskResume)(task, selector);
    }
}

static id YTMACECallObjectGetter(IMP implementation, id receiver, SEL selector) {
    return implementation == NULL
        ? nil
        : ((id (*)(id, SEL))implementation)(receiver, selector);
}

static BOOL YTMACECallBooleanGetter(IMP implementation, id receiver, SEL selector) {
    return implementation != NULL &&
        ((BOOL (*)(id, SEL))implementation)(receiver, selector);
}

static BOOL YTMACEShouldBlockUpgradeDialog(id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? YES
        : YTMACECallBooleanGetter(OriginalShouldBlockUpgradeDialog, receiver, selector);
}

static id YTMACEEmptyDictionary(IMP original, id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? @{}
        : YTMACECallObjectGetter(original, receiver, selector);
}

static id YTMACEAdShieldSignals(id receiver, SEL selector) {
    return YTMACEEmptyDictionary(OriginalAdShieldSignals, receiver, selector);
}

static id YTMACEAdShieldSignalsWithoutIDFA(id receiver, SEL selector) {
    return YTMACEEmptyDictionary(OriginalAdShieldSignalsWithoutIDFA, receiver, selector);
}

static void YTMACEAdsDecorateContext(id receiver, SEL selector, id context) {
    if (!YTMACEFeatureEnabled(YTMACENoAdsKey) && OriginalAdsDecorateContext != NULL) {
        ((void (*)(id, SEL, id))OriginalAdsDecorateContext)(receiver, selector, context);
    }
}

static void YTMACEAccountAdsDecorateContext(id receiver, SEL selector, id context) {
    if (!YTMACEFeatureEnabled(YTMACENoAdsKey) &&
        OriginalAccountAdsDecorateContext != NULL) {
        ((void (*)(id, SEL, id))OriginalAccountAdsDecorateContext)(
            receiver,
            selector,
            context
        );
    }
}

static IMP OriginalAccountAdsDecorateService;
static IMP OriginalAdsDecorateService;

static void YTMACECallAdsDecorateService(IMP original,
                                         id receiver,
                                         SEL selector,
                                         id context,
                                         long long type) {
    if (!YTMACEFeatureEnabled(YTMACENoAdsKey) && original != NULL) {
        ((void (*)(id, SEL, id, long long))original)(
            receiver,
            selector,
            context,
            type
        );
    }
}

static void YTMACEAccountAdsDecorateService(id receiver,
                                            SEL selector,
                                            id context,
                                            long long type) {
    YTMACECallAdsDecorateService(OriginalAccountAdsDecorateService,
                                 receiver,
                                 selector,
                                 context,
                                 type);
}

static void YTMACEAdsDecorateService(id receiver,
                                     SEL selector,
                                     id context,
                                     long long type) {
    YTMACECallAdsDecorateService(OriginalAdsDecorateService,
                                 receiver,
                                 selector,
                                 context,
                                 type);
}

static id YTMACEPlayerAdsArray(id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? [NSMutableArray array]
        : YTMACECallObjectGetter(OriginalPlayerAdsArray, receiver, selector);
}

static id YTMACEAdSlotsArray(id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? [NSMutableArray array]
        : YTMACECallObjectGetter(OriginalAdSlotsArray, receiver, selector);
}

static id YTMACEAdPlacementsArray(id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? [NSMutableArray array]
        : YTMACECallObjectGetter(OriginalAdPlacementsArray, receiver, selector);
}

static id YTMACENilParameter(IMP original, id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? nil
        : YTMACECallObjectGetter(original, receiver, selector);
}

static id YTMACEAdBreakParams(id receiver, SEL selector) {
    return YTMACENilParameter(OriginalAdBreakParams, receiver, selector);
}

static id YTMACEAdNextParams(id receiver, SEL selector) {
    return YTMACENilParameter(OriginalAdNextParams, receiver, selector);
}

static id YTMACEAdParams(id receiver, SEL selector) {
    return YTMACENilParameter(OriginalAdParams, receiver, selector);
}

static BOOL YTMACEEnableSkippableAd(id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? YES
        : YTMACECallBooleanGetter(OriginalEnableSkippableAd, receiver, selector);
}

static void YTMACEMDXSessionImplAdPlaying(id receiver,
                                          SEL selector,
                                          uintptr_t value) {
    if (!YTMACEFeatureEnabled(YTMACENoAdsKey) &&
        OriginalMDXSessionImplAdPlaying != NULL) {
        ((void (*)(id, SEL, uintptr_t))OriginalMDXSessionImplAdPlaying)(
            receiver,
            selector,
            value
        );
    }
}

static BOOL YTMACENotPlayingAd(IMP original, id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? NO
        : YTMACECallBooleanGetter(original, receiver, selector);
}

static BOOL YTMACEIsPlayingAd(id receiver, SEL selector) {
    return YTMACENotPlayingAd(OriginalIsPlayingAd, receiver, selector);
}

static BOOL YTMACEIsPlayingAdSurvey(id receiver, SEL selector) {
    return YTMACENotPlayingAd(OriginalIsPlayingAdSurvey, receiver, selector);
}

static BOOL YTMACEIsPlayingAdIntro(id receiver, SEL selector) {
    return YTMACENotPlayingAd(OriginalIsPlayingAdIntro, receiver, selector);
}

static id YTMACENoAdsPlaybackCoordinator(id receiver, SEL selector) {
    id coordinator = YTMACECallObjectGetter(
        OriginalCreateAdsPlaybackCoordinator,
        receiver,
        selector
    );
    return YTMACEFeatureEnabled(YTMACENoAdsKey) ? nil : coordinator;
}

static id YTMACEObjectValue(id object, NSString *selectorName) {
    if (object == nil) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL YTMACEObjectHasAd(id object) {
    if (object == nil) return NO;
    NSNumber *cached = objc_getAssociatedObject(object, YTMACEAdObjectAssociation);
    if (cached != nil) return cached.boolValue;
    SEL dataSelector = @selector(data);
    if (![object respondsToSelector:dataSelector]) return NO;
    id value = ((id (*)(id, SEL))objc_msgSend)(object, dataSelector);
    if (![value isKindOfClass:NSData.class]) return NO;
    BOOL ad = YTMACEAdBytes(value);
    objc_setAssociatedObject(object, YTMACEAdObjectAssociation, @(ad),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return ad;
}

static BOOL YTMACEObjectBool(id object, NSString *selectorName) {
    if (object == nil) return NO;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return NO;
    @try {
        return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL YTMACEReelObjectLooksLikeAd(id object, NSUInteger depth) {
    if (object == nil || depth > 3) return NO;

    NSString *className = NSStringFromClass([object class]).lowercaseString;
    if ([className containsString:@"nonvideoad"] ||
        [className containsString:@"reelad"] ||
        [className containsString:@"adselection"] ||
        [className containsString:@"miniappad"]) {
        return YES;
    }

    for (NSString *selectorName in @[
        @"isAd", @"isAdVideo", @"isVideoAd", @"hasAdLoggingData"
    ]) {
        if (YTMACEObjectBool(object, selectorName)) return YES;
    }

    SEL videoTypeSelector = NSSelectorFromString(@"videoType");
    if ([object respondsToSelector:videoTypeSelector]) {
        NSInteger videoType = ((NSInteger (*)(id, SEL))objc_msgSend)(
            object,
            videoTypeSelector
        );
        if (videoType == 3) return YES;
    }

    for (NSString *selectorName in @[
        @"adLoggingData",
        @"adSlotRenderer",
        @"reelNonVideoAdRenderer",
        @"nonVideoAdRenderer",
        @"sequenceItemAdSelectionRenderer"
    ]) {
        if (YTMACEObjectValue(object, selectorName) != nil) return YES;
    }

    for (NSString *selectorName in @[
        @"reelModel", @"command", @"watchModel", @"parentWatchModel"
    ]) {
        id child = YTMACEObjectValue(object, selectorName);
        if (child != object && YTMACEReelObjectLooksLikeAd(child, depth + 1)) {
            return YES;
        }
    }
    return NO;
}

static BOOL YTMACEReelShouldDisplay(id receiver, SEL selector) {
    BOOL shouldDisplay = OriginalReelShouldDisplay == NULL ||
        ((BOOL (*)(id, SEL))OriginalReelShouldDisplay)(receiver, selector);
    if (!shouldDisplay || !YTMACEFeatureEnabled(YTMACENoAdsKey)) {
        return shouldDisplay;
    }
    if (YTMACEObjectValue(receiver, @"nonVideoContentModel") != nil) {
        return NO;
    }
    return !YTMACEReelObjectLooksLikeAd(receiver, 0);
}

static BOOL YTMACEShortsAdBytes(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    for (NSUInteger index = 0; index + 3 < length; index++) {
        if (bytes[index] != 0x82 || bytes[index + 1] != 0x01) continue;
        NSUInteger cursor = index + 2;
        NSUInteger size = 0;
        NSUInteger shift = 0;
        while (cursor < length && shift < 28) {
            uint8_t byte = bytes[cursor++];
            size |= (NSUInteger)(byte & 0x7f) << shift;
            if ((byte & 0x80) == 0) break;
            shift += 7;
        }
        if (size < 2 || cursor + size > length) continue;
        for (NSUInteger end = cursor + size; cursor + 1 < end; cursor++) {
            if (bytes[cursor] == 0x08 && bytes[cursor + 1] == 0x01) {
                return YES;
            }
        }
    }
    return NO;
}

static id YTMACEReelContentModel(id receiver, SEL selector, id entry) {
    if (YTMACEFeatureEnabled(YTMACENoAdsKey)) {
        NSData *data = ((id (*)(id, SEL))objc_msgSend)(entry, @selector(data));
        if (YTMACEAdBytes(data) || YTMACEShortsAdBytes(data)) {
            return nil;
        }
    }
    return ((id (*)(id, SEL, id))OriginalReelContentModel)(
        receiver,
        selector,
        entry
    );
}

NSArray *YTMACEFilterAdSections(NSArray *sections) {
    if (!YTMACEFeatureEnabled(YTMACENoAdsKey) ||
        ![sections isKindOfClass:NSArray.class] || sections.count == 0) {
        return sections;
    }
    NSMutableIndexSet *drop = [NSMutableIndexSet indexSet];
    for (NSUInteger index = 0; index < sections.count; index++) {
        id section = sections[index];
        SEL contentsSelector = @selector(contentsArray);
        NSArray *contents = [section respondsToSelector:contentsSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(section, contentsSelector)
            : nil;
        if (![contents isKindOfClass:NSArray.class]) contents = nil;
        if (contents.count == 0) {
            if (YTMACEObjectHasAd(section)) {
                [drop addIndex:index];
            }
            continue;
        }
        NSArray *processedContents = objc_getAssociatedObject(
            section, YTMACESectionContentsAssociation);
        NSNumber *processedCount = objc_getAssociatedObject(
            section, YTMACESectionContentCountAssociation);
        NSUInteger contentCount = contents.count;
        NSUInteger startIndex = 0;
        if (processedContents == contents && processedCount != nil) {
            NSUInteger previousCount = processedCount.unsignedIntegerValue;
            if (previousCount == contentCount) continue;
            if (previousCount < contentCount) startIndex = previousCount;
        }
        NSMutableIndexSet *contentDrop = nil;
        for (NSUInteger contentIndex = startIndex;
             contentIndex < contentCount; contentIndex++) {
            if (YTMACEObjectHasAd(contents[contentIndex])) {
                if (contentDrop == nil) {
                    contentDrop = [NSMutableIndexSet indexSet];
                }
                [contentDrop addIndex:contentIndex];
            }
        }
        if (contentDrop.count != 0) {
            if (![contents isKindOfClass:NSMutableArray.class]) {
                if (contentDrop.count == contentCount) {
                    [drop addIndex:index];
                }
                objc_setAssociatedObject(section,
                                         YTMACESectionContentsAssociation,
                                         contents,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(section,
                                         YTMACESectionContentCountAssociation,
                                         @(contentCount),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                continue;
            }
            [(NSMutableArray *)contents removeObjectsAtIndexes:contentDrop];
        }
        objc_setAssociatedObject(section,
                                 YTMACESectionContentsAssociation,
                                 contents,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(section,
                                 YTMACESectionContentCountAssociation,
                                 @(contents.count),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (contents.count == 0) {
            [drop addIndex:index];
        }
    }
    if (drop.count == 0) {
        return sections;
    }
    NSMutableArray *filtered = [sections mutableCopy];
    [filtered removeObjectsAtIndexes:drop];
    return filtered;
}

static id YTMACENoCompanionAd(id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? nil
        : YTMACECallObjectGetter(OriginalCompanionAd, receiver, selector);
}

static BOOL YTMACENoCompanionFlag(IMP original, id receiver, SEL selector) {
    return YTMACEFeatureEnabled(YTMACENoAdsKey)
        ? NO
        : YTMACECallBooleanGetter(original, receiver, selector);
}

static BOOL YTMACEHasCompanionAdRenderer(id receiver, SEL selector) {
    return YTMACENoCompanionFlag(
        OriginalHasCompanionAdRenderer,
        receiver,
        selector
    );
}

static BOOL YTMACEHasAppPromoCompanionAdRenderer(id receiver, SEL selector) {
    return YTMACENoCompanionFlag(
        OriginalHasAppPromoCompanionAdRenderer,
        receiver,
        selector
    );
}

static BOOL YTMACEHasShoppingCompanionAdRenderer(id receiver, SEL selector) {
    return YTMACENoCompanionFlag(
        OriginalHasShoppingCompanionAdRenderer,
        receiver,
        selector
    );
}

static void YTMACEInstallAdsDecorateServiceHook(NSString *className,
                                                IMP replacement,
                                                IMP *originalStorage) {
    Class cls = NSClassFromString(className);
    if (cls == Nil) return;

    Method method = class_getInstanceMethod(
        cls,
        NSSelectorFromString(@"decorateContext:serviceType:")
    );
    if (method == NULL) return;

    const char *types = method_getTypeEncoding(method);
    if (types == NULL || strcmp(types, "v32@0:8@16q24") != 0) {
        return;
    }

    YTMACEInstallInstanceHook(className,
                              @"decorateContext:serviceType:",
                              replacement,
                              originalStorage);
}

void YTMACEInstallAdsHooks(void) {
    YTMACEAdTrieBuild();
    YTMACEInstallInstanceHook(@"NSURLSessionTask",
                              @"resume",
                              (IMP)YTMACEURLSessionTaskResume,
                              &OriginalURLSessionTaskResume);
    YTMACEInstallInstanceHook(@"YTGlobalConfig",
                              @"shouldBlockUpgradeDialog",
                              (IMP)YTMACEShouldBlockUpgradeDialog,
                              &OriginalShouldBlockUpgradeDialog);
    YTMACEInstallClassHook(@"YTAdShieldUtils",
                           @"spamSignalsDictionary",
                           (IMP)YTMACEAdShieldSignals,
                           &OriginalAdShieldSignals);
    YTMACEInstallClassHook(@"YTAdShieldUtils",
                           @"spamSignalsDictionaryWithoutIDFA",
                           (IMP)YTMACEAdShieldSignalsWithoutIDFA,
                           &OriginalAdShieldSignalsWithoutIDFA);
    YTMACEInstallInstanceHook(@"YTAdsInnerTubeContextDecorator",
                              @"decorateContext:",
                              (IMP)YTMACEAdsDecorateContext,
                              &OriginalAdsDecorateContext);
    // Renamed to ...Impl in YouTube 21.46.
    NSString *accountDecorator =
        NSClassFromString(@"YTAccountScopedAdsInnerTubeContextDecoratorImpl") != Nil
            ? @"YTAccountScopedAdsInnerTubeContextDecoratorImpl"
            : @"YTAccountScopedAdsInnerTubeContextDecorator";
    YTMACEInstallInstanceHook(accountDecorator,
                              @"decorateContext:",
                              (IMP)YTMACEAccountAdsDecorateContext,
                              &OriginalAccountAdsDecorateContext);
    YTMACEInstallAdsDecorateServiceHook(
        accountDecorator,
        (IMP)YTMACEAccountAdsDecorateService,
        &OriginalAccountAdsDecorateService
    );
    YTMACEInstallAdsDecorateServiceHook(
        @"YTAdsInnerTubeContextDecoratorImpl",
        (IMP)YTMACEAdsDecorateService,
        &OriginalAdsDecorateService
    );

    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"playerAdsArray",
                              (IMP)YTMACEPlayerAdsArray,
                              &OriginalPlayerAdsArray);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"adSlotsArray",
                              (IMP)YTMACEAdSlotsArray,
                              &OriginalAdSlotsArray);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"adPlacementsArray",
                              (IMP)YTMACEAdPlacementsArray,
                              &OriginalAdPlacementsArray);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"adBreakParams",
                              (IMP)YTMACEAdBreakParams,
                              &OriginalAdBreakParams);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"adNextParams",
                              (IMP)YTMACEAdNextParams,
                              &OriginalAdNextParams);
    YTMACEInstallInstanceHook(@"YTIPlayerResponse",
                              @"adParams",
                              (IMP)YTMACEAdParams,
                              &OriginalAdParams);
    YTMACEInstallInstanceHook(@"YTIClientMdxGlobalConfig",
                              @"enableSkippableAd",
                              (IMP)YTMACEEnableSkippableAd,
                              &OriginalEnableSkippableAd);
    YTMACEInstallInstanceHook(@"MDXSessionImpl",
                              @"adPlaying:",
                              (IMP)YTMACEMDXSessionImplAdPlaying,
                              &OriginalMDXSessionImplAdPlaying);
    YTMACEInstallInstanceHook(@"YTLocalPlaybackController",
                              @"isPlayingAd",
                              (IMP)YTMACEIsPlayingAd,
                              &OriginalIsPlayingAd);
    YTMACEInstallInstanceHook(@"YTLocalPlaybackController",
                              @"isPlayingAdSurvey",
                              (IMP)YTMACEIsPlayingAdSurvey,
                              &OriginalIsPlayingAdSurvey);
    YTMACEInstallInstanceHook(@"YTLocalPlaybackController",
                              @"isPlayingAdIntro",
                              (IMP)YTMACEIsPlayingAdIntro,
                              &OriginalIsPlayingAdIntro);
    // Not in Music: songs play through the ads coordinator, so without one
    // playback fails with "Something went wrong". Ads are already removed
    // from the player response above.
    (void)YTMACENoAdsPlaybackCoordinator;
    YTMACEInstallInstanceHook(@"YTReelDataSource",
                              @"makeContentModelForEntry:",
                              (IMP)YTMACEReelContentModel,
                              &OriginalReelContentModel);
    YTMACEInstallInstanceHook(@"YTReelContentModel",
                              @"shouldDisplay",
                              (IMP)YTMACEReelShouldDisplay,
                              &OriginalReelShouldDisplay);
    YTMACEInstallInstanceHook(@"YTIElementRenderer",
                              @"companionAd",
                              (IMP)YTMACENoCompanionAd,
                              &OriginalCompanionAd);
    YTMACEInstallInstanceHook(@"YTIElementRenderer",
                              @"hasCompanionAdRenderer",
                              (IMP)YTMACEHasCompanionAdRenderer,
                              &OriginalHasCompanionAdRenderer);
    YTMACEInstallInstanceHook(@"YTIElementRenderer",
                              @"hasAppPromoCompanionAdRenderer",
                              (IMP)YTMACEHasAppPromoCompanionAdRenderer,
                              &OriginalHasAppPromoCompanionAdRenderer);
    YTMACEInstallInstanceHook(@"YTIElementRenderer",
                              @"hasShoppingCompanionAdRenderer",
                              (IMP)YTMACEHasShoppingCompanionAdRenderer,
                              &OriginalHasShoppingCompanionAdRenderer);
}
