#import "../Downloads/DownloadLog.h"
#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalBrowseLoadResponse;
static IMP OriginalBrowseLoadInitialResponse;

static BOOL YTMACEHomeBool(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSInteger YTMACEHomeInt(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? (NSInteger)((int (*)(id, SEL))objc_msgSend)(object, selector) : -1;
}

static id YTMACEHomeObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static void YTMACEHomeSetBool(id object, NSString *name, BOOL value) {
    SEL selector = NSSelectorFromString(name);
    if ([object respondsToSelector:selector]) ((void (*)(id, SEL, BOOL))objc_msgSend)(object, selector, value);
}

static IMP OriginalFoxScrollableTabs;
static IMP OriginalFoxCollapsingTabs;
static IMP OriginalFoxIosCollapsingTabs;

static BOOL YTMACEFoxTabsSeen;

// Home and Subscriptions tabs at the top of Home, which sit where the filter
// chips used to be.
BOOL YTMACEHomeTabsLayoutActive(void) {
    return YTMACEFoxTabsSeen && !YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeTabsHidden");
}

static BOOL YTMACEFoxFlag(IMP original, id receiver, SEL selector) {
    BOOL value = original != NULL && ((BOOL (*)(id, SEL))original)(receiver, selector);
    if (value) YTMACEFoxTabsSeen = YES;
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeTabsHidden")) return NO;
    return value;
}

static BOOL YTMACEFoxScrollableTabs(id receiver, SEL selector) {
    return YTMACEFoxFlag(OriginalFoxScrollableTabs, receiver, selector);
}

static BOOL YTMACEFoxCollapsingTabs(id receiver, SEL selector) {
    return YTMACEFoxFlag(OriginalFoxCollapsingTabs, receiver, selector);
}

static BOOL YTMACEFoxIosCollapsingTabs(id receiver, SEL selector) {
    return YTMACEFoxFlag(OriginalFoxIosCollapsingTabs, receiver, selector);
}

static NSString *YTMACEHomeTabBrowseID(id tab) {
    id renderer = YTMACEHomeObject(tab, @"tabRenderer");
    id endpoint = YTMACEHomeObject(YTMACEHomeObject(renderer, @"endpoint"), @"browseEndpoint");
    id browseID = YTMACEHomeObject(endpoint, @"browseId");
    return [browseID isKindOfClass:NSString.class] ? browseID : nil;
}

static id YTMACEHomeNew(NSString *name) {
    Class cls = NSClassFromString(name);
    return cls != Nil ? [cls new] : nil;
}

static void YTMACEHomeSet(id object, NSString *name, id value) {
    SEL selector = NSSelectorFromString(name);
    if (object != nil && value != nil && [object respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(object, selector, value);
    }
}

static id YTMACEHomeExtension(NSString *className, NSInteger field) {
    static NSMutableDictionary *cache;
    NSString *key = [NSString stringWithFormat:@"%@|%ld", className, (long)field];
    if (cache[key] != nil) return cache[key] == NSNull.null ? nil : cache[key];
    if (cache == nil) cache = [NSMutableDictionary dictionary];
    id result = nil;
    Class registryClass = NSClassFromString(@"GoogleGlobalExtensionRegistry");
    Class target = NSClassFromString(className);
    SEL registrySel = NSSelectorFromString(@"extensionRegistry");
    SEL lookup = NSSelectorFromString(@"extensionForDescriptor:fieldNumber:");
    if (registryClass != Nil && target != Nil && [registryClass respondsToSelector:registrySel] &&
        [target respondsToSelector:@selector(descriptor)]) {
        id registry = ((id (*)(id, SEL))objc_msgSend)(registryClass, registrySel);
        id descriptor = ((id (*)(id, SEL))objc_msgSend)(target, @selector(descriptor));
        if ([registry respondsToSelector:lookup]) {
            result = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(registry, lookup, descriptor, field);
        }
    }
    cache[key] = result ?: NSNull.null;
    return result;
}

static id YTMACEHomeWrap(NSString *className, NSInteger field, id value) {
    id extension = YTMACEHomeExtension(className, field);
    id wrapper = YTMACEHomeNew(className);
    SEL setter = NSSelectorFromString(@"setExtension:value:");
    if (extension == nil || wrapper == nil || value == nil || ![wrapper respondsToSelector:setter]) return nil;
    ((void (*)(id, SEL, id, id))objc_msgSend)(wrapper, setter, extension, value);
    return wrapper;
}

static id YTMACEHomeReloadData(id tab) {
    id list = YTMACEHomeObject(YTMACEHomeObject(YTMACEHomeObject(tab, @"tabRenderer"), @"content"), @"sectionListRenderer");
    for (id continuation in YTMACEHomeObject(list, @"continuationsArray")) {
        id data = YTMACEHomeObject(continuation, @"reloadContinuationData");
        if ([YTMACEHomeObject(data, @"continuation") length] != 0) return data;
    }
    return nil;
}

static id YTMACEHomeReloadCommand(id data) {
    id endpoint = YTMACEHomeNew(@"YTIBrowseSectionListReloadEndpoint");
    id continuations = YTMACEHomeNew(@"YTIBrowseSectionListReloadSupportedContinuations");
    if (data == nil || endpoint == nil || continuations == nil) return nil;
    YTMACEHomeSet(continuations, @"setReloadContinuationData:", data);
    YTMACEHomeSet(endpoint, @"setContinuation:", continuations);
    return YTMACEHomeWrap(@"YTICommand", 120837120, endpoint);
}

static id YTMACEHomeChip(NSString *title, NSInteger icon, id command, BOOL selected) {
    id chip = YTMACEHomeNew(@"YTIChipCloudChipRenderer");
    if (chip == nil) return nil;
    id style = YTMACEHomeNew(@"YTIChipCloudChipStyle");
    id styleDescriptor = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"YTIChipCloudChipStyle"), @selector(descriptor));
    id field = ((id (*)(id, SEL, id))objc_msgSend)(styleDescriptor, NSSelectorFromString(@"fieldWithName:"), @"styleType");
    id enumDescriptor = YTMACEHomeObject(field, @"enumDescriptor");
    int32_t value = 0;
    SEL lookup = NSSelectorFromString(@"getValue:forEnumTextFormatName:");
    if ([enumDescriptor respondsToSelector:lookup] &&
        ((BOOL (*)(id, SEL, int32_t *, id))objc_msgSend)(enumDescriptor, lookup, &value, @"STYLE_HOME_FILTER")) {
        ((void (*)(id, SEL, int))objc_msgSend)(style, NSSelectorFromString(@"setStyleType:"), value);
        YTMACEHomeSet(chip, @"setStyle:", style);
    }
    if (title.length != 0) {
        Class formatted = NSClassFromString(@"YTIFormattedString");
        SEL make = NSSelectorFromString(@"formattedStringWithString:");
        if ([formatted respondsToSelector:make]) {
            YTMACEHomeSet(chip, @"setText:", ((id (*)(id, SEL, id))objc_msgSend)(formatted, make, title));
        }
    }
    if (icon > 0) {
        id image = YTMACEHomeNew(@"YTIIcon");
        ((void (*)(id, SEL, int))objc_msgSend)(image, NSSelectorFromString(@"setIconType:"), (int)icon);
        YTMACEHomeSet(chip, @"setIcon:", image);
    }
    YTMACEHomeSet(chip, @"setNavigationEndpoint:", command);
    YTMACEHomeSetBool(chip, @"setIsSelected:", selected);
    return YTMACEHomeWrap(@"YTIRenderer", 91394224, chip);
}

static void YTMACEHomeBuildChips(NSArray *tabs, id home) {
    id list = YTMACEHomeObject(YTMACEHomeObject(YTMACEHomeObject(home, @"tabRenderer"), @"content"), @"sectionListRenderer");
    if (list == nil) return;
    id header = YTMACEHomeObject(list, @"header");
    if (YTMACEHomeBool(list, @"hasHeader") && YTMACEHomeBool(header, @"hasFeedFilterChipBarRenderer")) return;
    id bar = YTMACEHomeNew(@"YTIFeedFilterChipBarRenderer");
    NSMutableArray *contents = YTMACEHomeObject(bar, @"contentsArray");
    if (![contents isKindOfClass:NSMutableArray.class]) return;
    id homeReload = nil;
    for (id continuation in YTMACEHomeObject(list, @"continuationsArray")) {
        id data = YTMACEHomeObject(continuation, @"reloadContinuationData");
        if ([YTMACEHomeObject(data, @"continuation") length] != 0) homeReload = data;
    }
    for (id tab in tabs) {
        if (tab == home) continue;
        id renderer = YTMACEHomeObject(tab, @"tabRenderer");
        if (!YTMACEHomeBool(renderer, @"unselectable")) continue;
        id command = YTMACEHomeObject(renderer, @"endpoint");
        NSInteger icon = YTMACEHomeInt(renderer, @"tabIcon");
        if (command == nil || icon <= 0) continue;
        id chip = YTMACEHomeChip(nil, icon, command, NO);
        if (chip != nil) [contents addObject:chip];
        Class dividerClass = YTMACEHomeObject(YTMACEHomeExtension(@"YTIRenderer", 325920579), @"msgClass");
        id divider = dividerClass != Nil ? YTMACEHomeWrap(@"YTIRenderer", 325920579, [dividerClass new]) : nil;
        if (divider != nil) [contents addObject:divider];
    }
    NSString *homeTitle = YTMACEHomeObject(YTMACEHomeObject(home, @"tabRenderer"), @"title");
    id all = YTMACEHomeChip(homeTitle.length != 0 ? homeTitle : @"All", 0, YTMACEHomeReloadCommand(homeReload), YES);
    if (all != nil) [contents addObject:all];
    for (id tab in tabs) {
        if (tab == home) continue;
        id renderer = YTMACEHomeObject(tab, @"tabRenderer");
        NSString *title = YTMACEHomeObject(renderer, @"title");
        if (title.length == 0 || YTMACEHomeBool(renderer, @"unselectable")) continue;
        id command = YTMACEHomeReloadCommand(YTMACEHomeReloadData(tab)) ?: YTMACEHomeObject(renderer, @"endpoint");
        id chip = YTMACEHomeChip(title, 0, command, NO);
        if (chip != nil) [contents addObject:chip];
    }
    YTMACEDownloadLog(@"home", @"redesign chips=%lu", (unsigned long)contents.count);
    if (contents.count < 2) return;
    YTMACEHomeSet(bar, @"setOnFiltersCleared:", YTMACEHomeReloadCommand(homeReload));
    id newHeader = header ?: YTMACEHomeNew(@"YTISectionListHeaderSupportedRenderers");
    YTMACEHomeSet(newHeader, @"setFeedFilterChipBarRenderer:", bar);
    YTMACEHomeSet(list, @"setHeader:", newHeader);
}

// Notes when Home comes with its Home and Subscriptions tabs. YouTube can turn
// that layout on from the server without the flags above.
static void YTMACENoteHomeTabs(id single) {
    NSArray *tabs = YTMACEHomeObject(single, @"tabsArray");
    if (![tabs isKindOfClass:NSArray.class] || tabs.count < 2) return;
    for (id tab in tabs) {
        NSString *browseID = YTMACEHomeTabBrowseID(tab);
        if ([browseID isEqualToString:@"FEwhat_to_watch"] ||
            [browseID isEqualToString:@"FEsubscriptions"]) {
            if (!YTMACEFoxTabsSeen) YTMACEDebugLog(@"topics", @"home tabs layout seen");
            YTMACEFoxTabsSeen = YES;
            return;
        }
    }
}

static void YTMACETrimHomeTabsInRenderer(id single) {
    YTMACENoteHomeTabs(single);
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeTabsHidden")) return;
    NSMutableArray *tabs = YTMACEHomeObject(single, @"tabsArray");
    if (![tabs isKindOfClass:NSMutableArray.class] || tabs.count < 2) return;
    id home = nil;
    BOOL subscriptions = NO;
    for (id tab in tabs) {
        NSString *browseID = YTMACEHomeTabBrowseID(tab);
        if (home == nil && [browseID isEqualToString:@"FEwhat_to_watch"]) home = tab;
        if ([browseID isEqualToString:@"FEsubscriptions"]) subscriptions = YES;
    }
    if (home == nil && subscriptions) home = tabs.firstObject;
    if (home == nil) return;
    YTMACEHomeBuildChips([tabs copy], home);
    [tabs setArray:@[home]];
    YTMACEHomeSetBool(single, @"setHideTabBar:", YES);
    YTMACEHomeSetBool(single, @"setDisableTabSwiping:", YES);
    YTMACEHomeSetBool(YTMACEHomeObject(home, @"tabRenderer"), @"setHasPresentationStyle:", NO);
}

static void YTMACETrimHomeTabs(id response) {
    YTMACETrimHomeTabsInRenderer(YTMACEHomeObject(YTMACEHomeObject(response, @"contents"),
                                                  @"singleColumnBrowseResultsRenderer"));
}

static IMP OriginalTabsLoadModel;
static IMP OriginalTabsLoadModelReload;
static IMP OriginalTabsUpdateModel;

static void YTMACETabsLoadModel(id receiver, SEL selector, id model) {
    YTMACETrimHomeTabsInRenderer(model);
    ((void (*)(id, SEL, id))OriginalTabsLoadModel)(receiver, selector, model);
}

static void YTMACETabsLoadModelReload(id receiver, SEL selector, id model, BOOL reload) {
    YTMACETrimHomeTabsInRenderer(model);
    ((void (*)(id, SEL, id, BOOL))OriginalTabsLoadModelReload)(receiver, selector, model, reload);
}

static void YTMACETabsUpdateModel(id receiver, SEL selector, id model, BOOL isDefault, BOOL reload) {
    YTMACETrimHomeTabsInRenderer(model);
    ((void (*)(id, SEL, id, BOOL, BOOL))OriginalTabsUpdateModel)(receiver, selector, model, isDefault, reload);
}

static void YTMACEBrowseLoadResponse(id receiver, SEL selector, id response) {
    YTMACETrimHomeTabs(response);
    ((void (*)(id, SEL, id))OriginalBrowseLoadResponse)(receiver, selector, response);
}

static void YTMACEBrowseLoadInitialResponse(id receiver, SEL selector, id response) {
    YTMACETrimHomeTabs(response);
    ((void (*)(id, SEL, id))OriginalBrowseLoadInitialResponse)(receiver, selector, response);
}

// Report an older app version on Home requests so the server sends the
// layout from before the redesign.
static NSString * const YTMACEHomeSpoofVersion = @"21.33.6";
static IMP OriginalBrowseRequestWrite;
static IMP OriginalBrowseRequestSize;

static BOOL YTMACEIsHomeContinuation(NSString *token) {
    if (![token isKindOfClass:NSString.class] || token.length == 0) return NO;
    NSString *base64 = [[token stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
        stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    base64 = [base64 stringByRemovingPercentEncoding] ?: base64;
    while (base64.length % 4 != 0) base64 = [base64 stringByAppendingString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:base64
                                                        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    NSData *needle = [@"FEwhat_to_watch" dataUsingEncoding:NSUTF8StringEncoding];
    return data.length != 0 && [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
}

static void YTMACESpoofHomeRequest(id request) {
    id browseID = YTMACEHomeObject(request, @"browseId");
    BOOL home = [browseID isKindOfClass:NSString.class] && [browseID isEqualToString:@"FEwhat_to_watch"];
    if (!home && YTMACEIsHomeContinuation(YTMACEHomeObject(request, @"continuation"))) home = YES;
    if (!home) return;
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Feed.HomeTabsHidden")) return;
    id context = YTMACEHomeObject(request, @"context");
    NSString *version = YTMACEHomeObject(YTMACEHomeObject(context, @"client"), @"clientVersion");
    if (context == nil || [version isEqualToString:YTMACEHomeSpoofVersion]) return;
    id copy = [context copy];
    YTMACEHomeSet(YTMACEHomeObject(copy, @"client"), @"setClientVersion:", YTMACEHomeSpoofVersion);
    YTMACEHomeSet(request, @"setContext:", copy);
}

static size_t YTMACEBrowseRequestSize(id receiver, SEL selector) {
    YTMACESpoofHomeRequest(receiver);
    return ((size_t (*)(id, SEL))OriginalBrowseRequestSize)(receiver, selector);
}

static void YTMACEBrowseRequestWrite(id receiver, SEL selector, id stream) {
    YTMACESpoofHomeRequest(receiver);
    ((void (*)(id, SEL, id))OriginalBrowseRequestWrite)(receiver, selector, stream);
}

static IMP OriginalRequestSetHeader;
static IMP OriginalRequestSetBody;

static BOOL YTMACEIsSpoofedHomeBody(NSData *body) {
    if (body.length == 0) return NO;
    NSData *needle = [YTMACEHomeSpoofVersion dataUsingEncoding:NSUTF8StringEncoding];
    return [body rangeOfData:needle options:0 range:NSMakeRange(0, body.length)].location != NSNotFound;
}

// Keep the version header in line with the spoofed request body.
static void YTMACEMatchVersionHeader(NSMutableURLRequest *request) {
    if (![request.URL.path containsString:@"/browse"] || !YTMACEIsSpoofedHomeBody(request.HTTPBody)) return;
    NSString *current = [request valueForHTTPHeaderField:@"X-Youtube-Client-Version"];
    if (current == nil || [current isEqualToString:YTMACEHomeSpoofVersion]) return;
    ((void (*)(id, SEL, id, id))OriginalRequestSetHeader)(request, @selector(setValue:forHTTPHeaderField:),
                                                         YTMACEHomeSpoofVersion, @"X-Youtube-Client-Version");
}

static void YTMACERequestSetHeader(NSMutableURLRequest *receiver, SEL selector, NSString *value, NSString *field) {
    ((void (*)(id, SEL, id, id))OriginalRequestSetHeader)(receiver, selector, value, field);
    if (![field isKindOfClass:NSString.class] ||
        [field caseInsensitiveCompare:@"X-Youtube-Client-Version"] != NSOrderedSame) return;
    YTMACEMatchVersionHeader(receiver);
}

static void YTMACERequestSetBody(NSMutableURLRequest *receiver, SEL selector, NSData *body) {
    ((void (*)(id, SEL, id))OriginalRequestSetBody)(receiver, selector, body);
    YTMACEMatchVersionHeader(receiver);
}

__attribute__((constructor)) static void YTMACEInstallHomeTabs(void) {
    YTMACEInstallInstanceHook(@"NSMutableURLRequest", @"setValue:forHTTPHeaderField:",
                              (IMP)YTMACERequestSetHeader, &OriginalRequestSetHeader);
    YTMACEInstallInstanceHook(@"NSMutableURLRequest", @"setHTTPBody:",
                              (IMP)YTMACERequestSetBody, &OriginalRequestSetBody);
    Class browseRequest = NSClassFromString(@"YTIBrowseRequest");
    SEL write = NSSelectorFromString(@"writeToCodedOutputStream:");
    Method inherited = class_getInstanceMethod(browseRequest, write);
    const char *writeTypes = inherited != NULL ? method_getTypeEncoding(inherited) : NULL;
    if (writeTypes != NULL && strncmp(writeTypes, "v24@0:8@16", 10) == 0) {
        OriginalBrowseRequestWrite = method_getImplementation(inherited);
        if (!class_addMethod(browseRequest, write, (IMP)YTMACEBrowseRequestWrite, writeTypes)) {
            OriginalBrowseRequestWrite = method_setImplementation(
                class_getInstanceMethod(browseRequest, write), (IMP)YTMACEBrowseRequestWrite);
        }
    }
    SEL size = NSSelectorFromString(@"serializedSize");
    Method sizeMethod = class_getInstanceMethod(browseRequest, size);
    const char *sizeTypes = sizeMethod != NULL ? method_getTypeEncoding(sizeMethod) : NULL;
    if (OriginalBrowseRequestWrite != NULL && sizeTypes != NULL && strncmp(sizeTypes, "Q16@0:8", 7) == 0) {
        OriginalBrowseRequestSize = method_getImplementation(sizeMethod);
        if (!class_addMethod(browseRequest, size, (IMP)YTMACEBrowseRequestSize, sizeTypes)) {
            OriginalBrowseRequestSize = method_setImplementation(
                class_getInstanceMethod(browseRequest, size), (IMP)YTMACEBrowseRequestSize);
        }
    }
    YTMACEInstallInstanceHook(@"YTBrowseViewController", @"loadWithResponse:",
                              (IMP)YTMACEBrowseLoadResponse, &OriginalBrowseLoadResponse);
    YTMACEInstallInstanceHook(@"YTBrowseViewController", @"loadWithInitialResponse:",
                              (IMP)YTMACEBrowseLoadInitialResponse, &OriginalBrowseLoadInitialResponse);
    YTMACEInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIosEnableScrollableTabsInFox",
                              (IMP)YTMACEFoxScrollableTabs, &OriginalFoxScrollableTabs);
    YTMACEInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientEnableCollapsingTabsAfterDwellInFox",
                              (IMP)YTMACEFoxCollapsingTabs, &OriginalFoxCollapsingTabs);
    YTMACEInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIosEnableCollapsingTabsAfterDwellInFox",
                              (IMP)YTMACEFoxIosCollapsingTabs, &OriginalFoxIosCollapsingTabs);
    YTMACEInstallInstanceHook(@"YTTabsViewController", @"loadWithModel:",
                              (IMP)YTMACETabsLoadModel, &OriginalTabsLoadModel);
    YTMACEInstallInstanceHook(@"YTTabsViewController", @"loadWithModel:reloadContentViewControllers:",
                              (IMP)YTMACETabsLoadModelReload, &OriginalTabsLoadModelReload);
    YTMACEInstallInstanceHook(@"YTTabsViewController", @"updateWithModel:isDefaultModel:reloadContentViewControllers:",
                              (IMP)YTMACETabsUpdateModel, &OriginalTabsUpdateModel);
}
