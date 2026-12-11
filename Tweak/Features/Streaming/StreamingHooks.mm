#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <CoreGraphics/CoreGraphics.h>

static IMP OriginalLegacyQuality;
static IMP OriginalSetUserSelectableFormats;
static IMP OriginalDidLoadContentPlaybackData;
static IMP OriginalQualityHandleTap;
static NSMutableDictionary<NSString *, NSValue *> *YTMACEStreamingOriginals;
static const void *YTMACERedesignedQualityControllerKey =
    &YTMACERedesignedQualityControllerKey;

static NSString *YTMACEStreamingKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
                                      NSStringFromSelector(selector)];
}

static IMP YTMACEStreamingOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        IMP value = (IMP)[YTMACEStreamingOriginals[
            YTMACEStreamingKey(cls, selector)] pointerValue];
        if (value != NULL) {
            return value;
        }
    }
    return NULL;
}

static BOOL YTMACELegacyQuality(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.LegacyQualityMenu")) {
        return NO;
    }
    return OriginalLegacyQuality != NULL
        ? ((BOOL (*)(id, SEL))OriginalLegacyQuality)(receiver, selector)
        : NO;
}

static id YTMACEValue(id object, NSString *key) {
    if (object == nil || key.length == 0) {
        return nil;
    }
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSArray<NSString *> *YTMACEQualityLabels(void) {
    return @[@"", @"2160p60", @"2160p", @"1440p60", @"1440p",
             @"1080p60", @"1080p", @"720p60", @"720p", @"480p",
             @"360p", @"240p", @"144p"];
}

// AirPlay video, AirPlay audio or a mirrored screen.
static BOOL YTMACEExternalPlayback(void) {
    if (UIScreen.screens.count > 1) return YES;
    for (AVAudioSessionPortDescription *output in
         AVAudioSession.sharedInstance.currentRoute.outputs) {
        if ([output.portType isEqualToString:AVAudioSessionPortAirPlay]) return YES;
    }
    return NO;
}

static NSInteger YTMACEQualityIndex(void) {
    SCNetworkReachabilityRef reachability =
        SCNetworkReachabilityCreateWithName(NULL, "youtube.com");
    SCNetworkReachabilityFlags flags = 0;
    BOOL hasFlags = reachability != NULL &&
        SCNetworkReachabilityGetFlags(reachability, &flags);
    if (reachability != NULL) {
        CFRelease(reachability);
    }
    BOOL onCellular = hasFlags &&
        (flags & kSCNetworkReachabilityFlagsIsWWAN) != 0;
    BOOL onWiFi = !onCellular;
    NSString *key = onWiFi ? @"YTMACE.Preference.Playback.WiFiQuality" : @"YTMACE.Preference.Playback.CellularQuality";
    NSInteger count = (NSInteger)YTMACEQualityLabels().count;
    // Low Power Mode, then AirPlay, then the network. -1 (Off) falls through.
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    if (NSProcessInfo.processInfo.lowPowerModeEnabled) {
        [keys addObject:@"YTMACE.Preference.Playback.LowPowerQuality"];
    }
    if (YTMACEExternalPlayback()) {
        [keys addObject:onWiFi ? @"YTMACE.Preference.Playback.AirPlayWiFiQuality"
                               : @"YTMACE.Preference.Playback.AirPlayCellularQuality"];
    }
    [keys addObject:key];
    for (NSString *candidate in keys) {
        id value = YTMACEPreferenceObject(candidate);
        NSInteger index = [value respondsToSelector:@selector(integerValue)]
            ? [value integerValue] : (candidate == key ? 0 : -1);
        if (index < 0 && candidate != key) continue;
        return index >= 0 && index < count ? index : 0;
    }
    return 0;
}

static NSInteger YTMACEResolution(NSString *label) {
    NSScanner *scanner = [NSScanner scannerWithString:label ?: @""];
    NSInteger value = 0;
    return [scanner scanInteger:&value] ? value : 0;
}

static NSString *YTMACETargetQualityLabel(NSArray *formats, NSString *target) {
    NSString *nearest = nil;
    NSInteger nearestDistance = NSIntegerMax;
    NSInteger targetResolution = YTMACEResolution(target);
    for (id format in formats) {
        id value = YTMACEValue(format, @"qualityLabel");
        if (![value isKindOfClass:NSString.class]) {
            continue;
        }
        NSString *label = value;
        if ([label isEqualToString:target]) {
            return label;
        }
        if ([label rangeOfString:@"Premium"
                         options:NSCaseInsensitiveSearch].location != NSNotFound) {
            continue;
        }
        NSInteger resolution = YTMACEResolution(label);
        NSInteger distance = labs(resolution - targetResolution);
        if (resolution > 0 && distance < nearestDistance) {
            nearest = label;
            nearestDistance = distance;
        }
    }
    return nearest;
}

static __weak id YTMACEQualityController;

static void YTMACEApplyPreferredQuality(id controller) {
    NSInteger index = YTMACEQualityIndex();
    if (index == 0) {
        return;
    }
    id activeVideo = YTMACEValue(controller, @"activeVideo");
    id formats = YTMACEValue(activeVideo, @"selectableVideoFormats");
    if (![formats isKindOfClass:NSArray.class] || [formats count] == 0) {
        return;
    }
    NSString *label = YTMACETargetQualityLabel(formats, YTMACEQualityLabels()[index]);
    Class constraintClass = NSClassFromString(
        @"MLQuickMenuVideoQualitySettingFormatConstraint");
    SEL initializer = NSSelectorFromString(
        @"initWithVideoQualitySetting:formatSelectionReason:qualityLabel:");
    SEL setter = NSSelectorFromString(@"setVideoFormatConstraint:");
    if (label.length == 0 || constraintClass == Nil ||
        ![activeVideo respondsToSelector:setter]) {
        return;
    }
    id allocated = [constraintClass alloc];
    if (![allocated respondsToSelector:initializer]) {
        return;
    }
    id constraint = ((id (*)(id, SEL, NSInteger, NSInteger, id))objc_msgSend)(
        allocated, initializer, 3, 2, label);
    if (constraint != nil) {
        ((void (*)(id, SEL, id))objc_msgSend)(activeVideo, setter, constraint);
    }
}

BOOL YTMACEPlayerIsShorts(id player) {
    SEL parentSelector = NSSelectorFromString(@"parentViewController");
    id current = player;
    for (NSUInteger depth = 0; current != nil && depth < 6; depth++) {
        NSString *name = NSStringFromClass(object_getClass(current));
        if ([name containsString:@"Reel"] || [name containsString:@"Shorts"]) {
            return YES;
        }
        if (![current respondsToSelector:parentSelector]) break;
        current = ((id (*)(id, SEL))objc_msgSend)(current, parentSelector);
    }
    return NO;
}

static void YTMACEDidLoadContentPlaybackData(id receiver,
                                              SEL selector,
                                              id playbackController,
                                              id playbackData) {
    if (OriginalDidLoadContentPlaybackData != NULL) {
        ((void (*)(id, SEL, id, id))OriginalDidLoadContentPlaybackData)(
            receiver, selector, playbackController, playbackData);
    }
    if (playbackController == nil || playbackData == nil ||
        YTMACEQualityIndex() == 0) {
        return;
    }
    if (YTMACEPlayerIsShorts(receiver)) {
        return;
    }
    YTMACEQualityController = receiver;
    __weak id weakReceiver = receiver;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        YTMACEApplyPreferredQuality(weakReceiver);
    });
}

// AirPlay or Low Power Mode changed during a video.
static void YTMACEQualityScenarioChanged(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSInteger lastIndex = -1;
        NSInteger index = YTMACEQualityIndex();
        if (index == lastIndex) return;
        BOOL first = lastIndex == -1;
        lastIndex = index;
        id controller = YTMACEQualityController;
        if (!first && index != 0 && controller != nil) YTMACEApplyPreferredQuality(controller);
    });
}

static void YTMACEObserveQualityScenario(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[AVAudioSessionRouteChangeNotification,
                                      UIScreenDidConnectNotification,
                                      UIScreenDidDisconnectNotification,
                                      NSProcessInfoPowerStateDidChangeNotification]) {
        [center addObserverForName:name object:nil queue:nil
                        usingBlock:^(__unused NSNotification *note) {
            YTMACEQualityScenarioChanged();
        }];
    }
    YTMACEQualityScenarioChanged();
}




static IMP OriginalAVEligibleForHDR;
static IMP OriginalAVAvailableHDRModes;

static BOOL YTMACECallerIsYouTube(const void *address) {
    static const void *mainBase;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (uint32_t index = 0; index < _dyld_image_count(); index++) {
            const struct mach_header *header = _dyld_get_image_header(index);
            if (header != NULL && header->filetype == MH_EXECUTE) {
                mainBase = header;
                break;
            }
        }
    });
    Dl_info info;
    return address != NULL && mainBase != NULL &&
        dladdr(address, &info) != 0 && info.dli_fbase == mainBase;
}

static BOOL YTMACEHDRSuppressed(const void *caller) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.HDRDisabled") &&
        YTMACECallerIsYouTube(caller);
}

static BOOL YTMACEAVEligibleForHDR(id receiver, SEL selector) {
    if (YTMACEHDRSuppressed(__builtin_return_address(0))) return NO;
    return OriginalAVEligibleForHDR != NULL
        ? ((BOOL (*)(id, SEL))OriginalAVEligibleForHDR)(receiver, selector) : NO;
}

static NSInteger YTMACEAVAvailableHDRModes(id receiver, SEL selector) {
    if (YTMACEHDRSuppressed(__builtin_return_address(0))) return 0;
    return OriginalAVAvailableHDRModes != NULL
        ? ((NSInteger (*)(id, SEL))OriginalAVAvailableHDRModes)(receiver, selector) : 0;
}


static NSArray *YTMACEFormatsWithoutPremium(NSArray *formats) {
    if (!YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.PremiumQualityHidden") ||
        ![formats isKindOfClass:NSArray.class]) {
        return formats;
    }
    NSMutableArray *kept = [NSMutableArray array];
    for (id format in formats) {
        id label = YTMACEValue(format, @"qualityLabel");
        if ([label isKindOfClass:NSString.class] &&
            [label rangeOfString:@"Premium"
                         options:NSCaseInsensitiveSearch].location != NSNotFound) {
            continue;
        }
        [kept addObject:format];
    }
    return kept.count != 0 ? kept : formats;
}

static IMP OriginalRedesignedSetFormats;

static void YTMACERedesignedSetFormats(id receiver, SEL selector, NSArray *formats) {
    NSArray *selected = YTMACEFormatsWithoutPremium(formats);
    if (OriginalRedesignedSetFormats != NULL) {
        ((void (*)(id, SEL, id))OriginalRedesignedSetFormats)(receiver, selector,
                                                              selected);
    }
}

static void YTMACESetUserSelectableFormats(id receiver,
                                            SEL selector,
                                            NSArray *formats) {
    NSArray *selectedFormats = formats;
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.LegacyQualityMenu")) {
        id redesigned = objc_getAssociatedObject(
            receiver, YTMACERedesignedQualityControllerKey);
        if (redesigned == nil) {
            Class controllerClass = NSClassFromString(
                @"YTVideoQualitySwitchRedesignedController");
            SEL initializer = NSSelectorFromString(
                @"initWithServiceRegistryScope:parentResponder:");
            id allocated = [controllerClass alloc];
            if ([allocated respondsToSelector:initializer]) {
                redesigned = ((id (*)(id, SEL, id, id))objc_msgSend)(
                    allocated, initializer, nil, nil);
                objc_setAssociatedObject(receiver,
                    YTMACERedesignedQualityControllerKey,
                    redesigned,
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        id video = YTMACEValue(receiver, @"_video");
        if (redesigned != nil && video != nil) {
            @try {
                [redesigned setValue:video forKey:@"_video"];
            } @catch (__unused NSException *exception) {
            }
        }
        SEL restrictSelector = NSSelectorFromString(@"addRestrictedFormats:");
        if ([redesigned respondsToSelector:restrictSelector]) {
            id restricted = ((id (*)(id, SEL, id))objc_msgSend)(
                redesigned, restrictSelector, formats);
            if ([restricted isKindOfClass:NSArray.class]) {
                selectedFormats = restricted;
            }
        }
    }
    selectedFormats = YTMACEFormatsWithoutPremium(selectedFormats);
    if (OriginalSetUserSelectableFormats != NULL) {
        ((void (*)(id, SEL, id))OriginalSetUserSelectableFormats)(
            receiver, selector, selectedFormats);
    }
}

static void YTMACEQualityHandleTap(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.LegacyQualityMenu")) {
        id controller = YTMACEValue(receiver, @"_controller");
        id node = YTMACEValue(controller, @"node");
        SEL identifierSelector = NSSelectorFromString(@"accessibilityIdentifier");
        SEL labelSelector = NSSelectorFromString(@"accessibilityLabel");
        NSString *identifier = [node respondsToSelector:identifierSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(node, identifierSelector) : nil;
        NSString *label = [node respondsToSelector:labelSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(node, labelSelector) : nil;
        NSRegularExpression *quality = [NSRegularExpression
            regularExpressionWithPattern:@"\\d+p" options:0 error:nil];
        BOOL qualityRow = [identifier hasPrefix:
            @"id.elements.components.overflow_menu_item_"] &&
            [label isKindOfClass:NSString.class] &&
            [quality firstMatchInString:label options:0
                range:NSMakeRange(0, label.length)] != nil;
        SEL closestSelector = NSSelectorFromString(@"closestViewController");
        id sheet = qualityRow && [node respondsToSelector:closestSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(node, closestSelector) : nil;
        Class sheetClass = NSClassFromString(@"YTActionSheetDialogViewController");
        Class bottomSheetClass = NSClassFromString(@"YTBottomSheetController");
        SEL parentSelector = NSSelectorFromString(@"parentViewController");
        id parent = [sheet respondsToSelector:parentSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(sheet, parentSelector) : nil;
        if (sheetClass != Nil && bottomSheetClass != Nil &&
            [sheet isKindOfClass:sheetClass] && [parent isKindOfClass:bottomSheetClass]) {
            id delegate = YTMACEValue(sheet, @"delegate");
            id overlay = YTMACEValue(delegate, @"parentResponder");
            Class overlayClass = NSClassFromString(
                @"YTMainAppVideoPlayerOverlayViewController");
            SEL qualitySelector = NSSelectorFromString(@"didPressVideoQuality:");
            if (overlayClass != Nil && [overlay isKindOfClass:overlayClass] &&
                [overlay respondsToSelector:qualitySelector]) {
                __weak id weakOverlay = overlay;
                SEL dismissSelector = NSSelectorFromString(
                    @"dismissViewControllerAnimated:completion:");
                void (^completion)(void) = ^{
                    id strongOverlay = weakOverlay;
                    if ([strongOverlay respondsToSelector:qualitySelector]) {
                        ((void (*)(id, SEL, id))objc_msgSend)(
                            strongOverlay, qualitySelector, nil);
                    }
                };
                ((void (*)(id, SEL, BOOL, id))objc_msgSend)(
                    overlay, dismissSelector, YES, completion);
                return;
            }
        }
    }
    if (OriginalQualityHandleTap != NULL) {
        ((void (*)(id, SEL))OriginalQualityHandleTap)(receiver, selector);
    }
}

static BOOL YTMACEAutoplayIsQueueConfig(id receiver) {
    NSString *name = NSStringFromClass(object_getClass(receiver));
    return [name containsString:@"QueueConfig"] ||
        [name containsString:@"GaplessPlaybackCoordinator"];
}

static BOOL YTMACEAutoplayValue(id receiver, SEL selector) {
    const BOOL disabled =
        YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.AutoplayDisabled");
    BOOL result;
    if (disabled) {
        result = NO;
    } else if (YTMACEQueueHasItems() && YTMACEQueueOwnsCurrentVideo() &&
               !YTMACEAutoplayIsQueueConfig(receiver)) {
        result = NO;
    } else {
        IMP original = YTMACEStreamingOriginal(receiver, selector);
        result = original != NULL
            ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
    }

    return result;
}

static void YTMACEAutoplaySetter(id receiver, SEL selector, BOOL enabled) {
    IMP original = YTMACEStreamingOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, BOOL))original)(
            receiver,
            selector,
            YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.AutoplayDisabled") ? NO : enabled
        );
    }
}

static BOOL YTMACECellularQualityValue(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.HDOnCellular")) {
        NSString *name = NSStringFromSelector(selector).lowercaseString;
        BOOL limiter = [name containsString:@"limit"] ||
            [name containsString:@"restrict"] ||
            [name containsString:@"datasaver"] ||
            [name containsString:@"data_saver"];
        return !limiter;
    }
    IMP original = YTMACEStreamingOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

// YouTube's player config can carry hlsProxyConfig.condensedURLPrefix. When it
// does, the app adds cnd=<prefix> to every HLS media playlist request and gets
// back a condensed playlist whose segments are mlhls:// URLs. Each segment then
// goes receiver -> app -> redirect to googlevideo. Apple receivers follow that
// redirect. Roku's AirPlay receiver asks for the same segment again and again
// and never starts. With no prefix the app does not send cnd= and the playlist
// has plain https segment URLs.
static NSString *const YTMACEAirPlayRokuFixKey = @"YTMACE.Preference.Playback.AirPlayRokuFix";
static IMP OriginalCondensedURLPrefix;

static id YTMACECondensedURLPrefix(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEAirPlayRokuFixKey)) return nil;
    return OriginalCondensedURLPrefix != NULL
        ? ((id (*)(id, SEL))OriginalCondensedURLPrefix)(receiver, selector)
        : nil;
}

static IMP OriginalHasCondensedURLPrefix;

static BOOL YTMACEHasCondensedURLPrefix(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEAirPlayRokuFixKey)) return NO;
    return OriginalHasCondensedURLPrefix != NULL
        ? ((BOOL (*)(id, SEL))OriginalHasCondensedURLPrefix)(receiver, selector)
        : NO;
}

static void YTMACEStoreStreamingOriginal(NSString *className,
                                         NSString *selectorName,
                                         IMP original) {
    if (original == NULL) {
        return;
    }
    Class cls = NSClassFromString(className);
    if (cls != Nil) {
        YTMACEStreamingOriginals[YTMACEStreamingKey(cls,
            NSSelectorFromString(selectorName))] =
            [NSValue valueWithPointer:(const void *)original];
    }
}

static BOOL YTMACEInstallBoolGetter(NSString *className,
                                    NSString *selectorName,
                                    IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 2) {
        return NO;
    }
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != 'B' && type[0] != 'c') {
        return NO;
    }
    IMP original = NULL;
    if (!YTMACEInstallInstanceHook(className, selectorName, replacement, &original)) {
        return NO;
    }
    YTMACEStoreStreamingOriginal(className, selectorName, original);
    return YES;
}

static BOOL YTMACEInstallBoolSetter(NSString *className,
                                    NSString *selectorName,
                                    IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 3) {
        return NO;
    }
    IMP original = NULL;
    if (!YTMACEInstallInstanceHook(className, selectorName, replacement, &original)) {
        return NO;
    }
    YTMACEStoreStreamingOriginal(className, selectorName, original);
    return YES;
}

void YTMACEInstallStreamingHooks(void) {
    if (YTMACEStreamingOriginals == nil) {
        YTMACEStreamingOriginals = [NSMutableDictionary dictionary];
    }
    YTMACEInstallClassHook(@"AVPlayer", @"eligibleForHDRPlayback",
                           (IMP)YTMACEAVEligibleForHDR, &OriginalAVEligibleForHDR);
    YTMACEInstallClassHook(@"AVPlayer", @"availableHDRModes",
                           (IMP)YTMACEAVAvailableHDRModes, &OriginalAVAvailableHDRModes);
    YTMACEInstallInstanceHook(
        @"YTVideoQualitySwitchRedesignedController", @"setUserSelectableFormats:",
        (IMP)YTMACERedesignedSetFormats, &OriginalRedesignedSetFormats);
    YTMACEInstallInstanceHook(@"YTIHlsProxyConfig", @"condensedURLPrefix",
                              (IMP)YTMACECondensedURLPrefix, &OriginalCondensedURLPrefix);
    YTMACEInstallInstanceHook(@"YTIHlsProxyConfig", @"hasCondensedURLPrefix",
                              (IMP)YTMACEHasCondensedURLPrefix, &OriginalHasCondensedURLPrefix);

    Class qualityClass = NSClassFromString(@"YTIMediaQualitySettingsHotConfig");
    Method qualityMethod = qualityClass == Nil ? NULL : class_getInstanceMethod(
        qualityClass,
        NSSelectorFromString(@"enableQuickMenuVideoQualitySettings")
    );
    if (qualityMethod != NULL) {
        YTMACEInstallInstanceHook(@"YTIMediaQualitySettingsHotConfig",
                                  @"enableQuickMenuVideoQualitySettings",
                                  (IMP)YTMACELegacyQuality,
                                  &OriginalLegacyQuality);
    } else {
        YTMACEAddInstanceMethod(@"YTIMediaQualitySettingsHotConfig",
                                @"enableQuickMenuVideoQualitySettings",
                                (IMP)YTMACELegacyQuality,
                                "B@:");
    }

    YTMACEInstallInstanceHook(@"YTVideoQualitySwitchOriginalController",
                              @"setUserSelectableFormats:",
                              (IMP)YTMACESetUserSelectableFormats,
                              &OriginalSetUserSelectableFormats);
    YTMACEInstallInstanceHook(@"YTPlayerViewController",
                              @"playbackController:didLoadContentPlaybackData:",
                              (IMP)YTMACEDidLoadContentPlaybackData,
                              &OriginalDidLoadContentPlaybackData);
    YTMACEObserveQualityScenario();
    YTMACEInstallInstanceHook(@"ELMTouchCommandPropertiesHandler",
                              @"handleTap",
                              (IMP)YTMACEQualityHandleTap,
                              &OriginalQualityHandleTap);

    NSArray<NSString *> *autoplayClasses = @[
        @"YTDefaultQueueConfig",
        @"YTGaplessPlaybackCoordinator",
        @"YTAdsControlFlowPlaybackCoordinator",
        @"YTSettings",
        @"YTSettingsImpl",
        @"YTUserDefaults",
        @"YTAutonavEndscreenController",
        @"YTMainAppVideoPlayerOverlayViewController",
        @"YTOverflowMenuView",
        @"YTOverflowMenuViewController",
        @"YTWatchFloatingMiniplayerViewController",
        @"YTWatchMiniBarViewController",
        @"YTAutoplayAutonavWatchFeedLayoutController",
        @"YTAutoplayAutonavController",
        @"YTAutonavController",
        @"YTLocalPlaybackController",
        @"YTPlayerViewController"
    ];
    NSArray<NSString *> *autoplayGetters = @[
        @"isAutonavEnabled",
        @"autonavEnabled",
        @"isAutoplayEnabled",
        @"autoplayEnabled",
        @"isAutoplayEnabledForContent",
        @"shouldAutoplay",
        @"shouldStartAutoplay"
    ];
    NSArray<NSString *> *autoplaySetters = @[
        @"setAutonavEnabled:",
        @"setAutoplayEnabled:",
        @"setIsAutoplayEnabled:"
    ];
    NSUInteger autoplayBound = 0;
    for (NSString *className in autoplayClasses) {
        if (NSClassFromString(className) == Nil) continue;
        for (NSString *selectorName in autoplayGetters) {
            if (YTMACEInstallBoolGetter(className, selectorName,
                                        (IMP)YTMACEAutoplayValue)) {
                autoplayBound++;
            }
        }
        for (NSString *selectorName in autoplaySetters) {
            if (YTMACEInstallBoolSetter(className, selectorName,
                                        (IMP)YTMACEAutoplaySetter)) {
                autoplayBound++;
            }
        }
    }
    YTMACEDownloadLog(@"autoplay", @"bound %lu hooks",
                      (unsigned long)autoplayBound);

    NSArray<NSString *> *qualityClasses = @[
        @"YTUserDefaults",
        @"YTPlaybackConfig",
        @"YTIPlayerConfig",
        @"YTIMediaQualitySettingsHotConfig"
    ];
    NSArray<NSString *> *qualitySelectors = @[
        @"isHDOnCellularEnabled",
        @"allowHDOnCellular",
        @"allowsHDOnCellular",
        @"isHighDefinitionOnCellularEnabled",
        @"shouldLimitVideoQualityOnCellular",
        @"isDataSaverEnabled"
    ];
    for (NSString *className in qualityClasses) {
        for (NSString *selectorName in qualitySelectors) {
            YTMACEInstallBoolGetter(className,
                                    selectorName,
                                    (IMP)YTMACECellularQualityValue);
        }
    }
}
