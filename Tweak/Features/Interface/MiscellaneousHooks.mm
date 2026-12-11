#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdlib.h>

static IMP OriginalAddInteraction;
static IMP OriginalSemanticContent;
static IMP OriginalSetSemanticContent;
static IMP OriginalCaptionControllerAlloc;
static NSMutableDictionary<NSString *, NSValue *> *YTMACEMiscOriginals;
static const void *YTMACECaptionTracksAssociation =
    &YTMACECaptionTracksAssociation;
static const void *YTMACELastCaptionTrackAssociation =
    &YTMACELastCaptionTrackAssociation;
static const void *YTMACEAppliedCaptionAssociation =
    &YTMACEAppliedCaptionAssociation;
static NSHashTable *YTMACECaptionControllers;

static NSString *YTMACECaptionTrackKey(id track) {
    if (track == nil) {
        return nil;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in @[@"languageCode", @"displayName", @"vssId",
                             @"kind"]) {
        @try {
            id value = [track valueForKey:key];
            if (value != nil) {
                [parts addObject:[value description]];
            }
        } @catch (__unused NSException *exception) {
        }
    }
    return parts.count != 0 ? [parts componentsJoinedByString:@"|"] :
        [NSString stringWithFormat:@"%p", (__bridge void *)track];
}

static BOOL YTMACECaptionRequestReceiver(id receiver, SEL selector) {
    NSString *className = NSStringFromClass([receiver class]).lowercaseString;
    NSString *name = NSStringFromSelector(selector).lowercaseString;
    return [className containsString:@"request"] ||
        [className containsString:@"params"] ||
        [className containsString:@"config"] ||
        [name containsString:@"requested"] ||
        [name containsString:@"devicecaptions"] ||
        [name containsString:@"persistence"] ||
        [name containsString:@"respectdevice"] ||
        [name containsString:@"hiddenonstart"];
}

static NSString *YTMACEMiscKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
                                      NSStringFromSelector(selector)];
}

static IMP YTMACEMiscOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        IMP original = (IMP)[YTMACEMiscOriginals[
            YTMACEMiscKey(cls, selector)] pointerValue];
        if (original != NULL) {
            return original;
        }
    }
    return NULL;
}

static BOOL YTMACEMiniPlayerEnabled(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.KidsMiniPlayer");
}

static NSString *const YTMACELayoutIdiomKey = @"YTMACE.Preference.App.LayoutIdiom";

static BOOL YTMACEIdiomForced;
static UIUserInterfaceIdiom YTMACEForcedIdiom;
static UIUserInterfaceIdiom YTMACERealIdiom;
static IMP OriginalDeviceIdiom;

typedef struct {
    uintptr_t start;
    uintptr_t end;
} YTMACETextRange;

static YTMACETextRange YTMACEIdiomRanges[2];
static NSUInteger YTMACEIdiomRangeCount;

static void YTMACEAddTextRange(const struct mach_header *header) {
    if (header == NULL || YTMACEIdiomRangeCount >= 2) return;
    unsigned long size = 0;
    const uint8_t *text = getsectiondata(
        (const struct mach_header_64 *)header, "__TEXT", "__text", &size);
    if (text == NULL || size == 0) return;
    YTMACEIdiomRanges[YTMACEIdiomRangeCount].start = (uintptr_t)text;
    YTMACEIdiomRanges[YTMACEIdiomRangeCount].end = (uintptr_t)text + size;
    YTMACEIdiomRangeCount++;
}

static void YTMACEComputeIdiomRanges(void) {
    for (uint32_t index = 0; index < _dyld_image_count(); index++) {
        const struct mach_header *header = _dyld_get_image_header(index);
        if (header == NULL) continue;
        if (header->filetype != MH_EXECUTE) continue;
        YTMACEAddTextRange(header);
        break;
    }
    Dl_info info;
    if (dladdr((const void *)&YTMACEComputeIdiomRanges, &info) != 0) {
        YTMACEAddTextRange((const struct mach_header *)info.dli_fbase);
    }
}

static inline BOOL YTMACECallerIsApp(uintptr_t caller) {
    for (NSUInteger index = 0; index < YTMACEIdiomRangeCount; index++) {
        if (caller >= YTMACEIdiomRanges[index].start &&
            caller < YTMACEIdiomRanges[index].end) {
            return YES;
        }
    }
    return NO;
}

NSInteger YTMACERealUserInterfaceIdiom(void) {
    if (YTMACEIdiomForced) {
        return (NSInteger)YTMACERealIdiom;
    }
    return (NSInteger)UIDevice.currentDevice.userInterfaceIdiom;
}

static UIUserInterfaceIdiom YTMACEUserInterfaceIdiom(id receiver, SEL selector) {
    if (YTMACEIdiomForced &&
        YTMACECallerIsApp((uintptr_t)__builtin_return_address(0))) {
        return YTMACEForcedIdiom;
    }
    return OriginalDeviceIdiom != NULL
        ? ((UIUserInterfaceIdiom (*)(id, SEL))OriginalDeviceIdiom)(receiver,
                                                                   selector)
        : YTMACERealIdiom;
}

static void YTMACEResolveForcedIdiom(void) {
    UIUserInterfaceIdiom actual = UIDevice.currentDevice.userInterfaceIdiom;
    id stored = YTMACEPreferenceObject(YTMACELayoutIdiomKey);
    NSInteger choice = [stored respondsToSelector:@selector(integerValue)]
        ? [stored integerValue] : 0;
    if (choice == 0 &&
        YTMACEFeatureEnabled(@"YTMACE.Preference.App.iPadLayout")) {
        choice = 2;
    }
    UIUserInterfaceIdiom desired;
    if (choice == 1) {
        desired = UIUserInterfaceIdiomPhone;
    } else if (choice == 2) {
        desired = UIUserInterfaceIdiomPad;
    } else {
        return;
    }
    if (desired == actual) return;
    YTMACERealIdiom = actual;
    YTMACEForcedIdiom = desired;
    YTMACEIdiomForced = YES;
}

static BOOL YTMACEForcedIsIPad(__unused id receiver, __unused SEL selector) {
    return YTMACEForcedIdiom == UIUserInterfaceIdiomPad;
}

static void YTMACEAddInteraction(UIView *receiver, SEL selector, id interaction) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.App.DragDropDisabled") &&
        ([interaction isKindOfClass:UIDragInteraction.class] ||
         [interaction isKindOfClass:UIDropInteraction.class])) {
        return;
    }
    if (OriginalAddInteraction != NULL) {
        ((void (*)(id, SEL, id))OriginalAddInteraction)(receiver, selector, interaction);
    }
}

static UISemanticContentAttribute YTMACESemanticContent(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.App.RTLDisabled")) {
        return UISemanticContentAttributeForceLeftToRight;
    }
    return OriginalSemanticContent != NULL
        ? ((UISemanticContentAttribute (*)(id, SEL))OriginalSemanticContent)(receiver, selector)
        : UISemanticContentAttributeUnspecified;
}

static void YTMACESetSemanticContent(id receiver,
                                     SEL selector,
                                     UISemanticContentAttribute value) {
    if (OriginalSetSemanticContent != NULL) {
        ((void (*)(id, SEL, UISemanticContentAttribute))OriginalSetSemanticContent)(
            receiver,
            selector,
            YTMACEFeatureEnabled(@"YTMACE.Preference.App.RTLDisabled")
                ? UISemanticContentAttributeForceLeftToRight
                : value
        );
    }
}

static BOOL YTMACEMiniPlayerValue(id receiver, SEL selector) {
    if (YTMACEMiniPlayerEnabled()) {
        NSString *name = NSStringFromSelector(selector).lowercaseString;
        return !([name containsString:@"disable"] ||
                 [name containsString:@"unavailable"] ||
                 [name containsString:@"blocked"] ||
                 [name containsString:@"prevent"] ||
                 [name containsString:@"hide"] ||
                 [name containsString:@"onlywhenplaying"]);
    }
    IMP original = YTMACEMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

static BOOL YTMACEMiniPlayerPauseOnlyValue(id receiver, SEL selector) {
    if (YTMACEMiniPlayerEnabled()) {
        return NO;
    }
    IMP original = YTMACEMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

static BOOL YTMACEAgeValue(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Content.AgeGateBypass")) {
        NSString *name = NSStringFromSelector(selector).lowercaseString;
        return [name containsString:@"verified"] ||
            [name containsString:@"allowed"];
    }
    IMP original = YTMACEMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

NSInteger YTMACECaptionsMode(void) {
    if (!YTMACEMasterEnabled()) return 0;
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"YTMACE.Preference.Playback.CaptionsMode"];
    if ([stored respondsToSelector:@selector(integerValue)]) return MAX(0, MIN(2, [stored integerValue]));
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.CaptionsDisabled")) return 2;
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.CaptionsAlwaysOn")) return 1;
    return 0;
}

static BOOL YTMACECaptionValue(id receiver, SEL selector) {
    NSString *name = NSStringFromSelector(selector).lowercaseString;
    BOOL negative = [name containsString:@"disabled"] ||
        [name containsString:@"hidden"];
    if ((YTMACECaptionsMode() == 2) && YTMACECaptionRequestReceiver(receiver, selector)) {
        return negative;
    }
    if ((YTMACECaptionsMode() == 1)) {
        if (!YTMACECaptionRequestReceiver(receiver, selector)) {
            IMP original = YTMACEMiscOriginal(receiver, selector);
            return original != NULL
                ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
        }
        if ([name containsString:@"respectdevicecaption"] ||
            [name containsString:@"hiddenonstart"]) {
            return NO;
        }
        return !negative;
    }
    IMP original = YTMACEMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

static void YTMACECaptionSetter(id receiver, SEL selector, BOOL enabled) {
    IMP original = YTMACEMiscOriginal(receiver, selector);
    if (original == NULL) {
        return;
    }
    NSString *name = NSStringFromSelector(selector).lowercaseString;
    BOOL negative = [name containsString:@"disabled"] ||
        [name containsString:@"hidden"];
    BOOL value = enabled;
    if ((YTMACECaptionsMode() == 2) && YTMACECaptionRequestReceiver(receiver, selector)) {
        value = negative;
    } else if ((YTMACECaptionsMode() == 1) &&
               YTMACECaptionRequestReceiver(receiver, selector)) {
        value = !negative;
    }
    ((void (*)(id, SEL, BOOL))original)(receiver, selector, value);
}

static id YTMACEFirstCaptionTrack(id tracks) {
    if ([tracks isKindOfClass:NSArray.class]) {
        return [tracks firstObject];
    }
    if ([tracks respondsToSelector:@selector(allObjects)]) {
        id objects = ((id (*)(id, SEL))objc_msgSend)(tracks,
                                                     @selector(allObjects));
        return [objects isKindOfClass:NSArray.class] ? [objects firstObject] : nil;
    }
    return nil;
}

static NSString *YTMACETrackText(id track, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![track respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(track, selector);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static id YTMACEBestCaptionTrackForLanguage(NSArray *tracks, NSString *language) {
    if (language.length == 0) return nil;
    NSString *base = [[language.lowercaseString componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"-_"]] firstObject];
    id best = nil;
    NSInteger bestRank = NSIntegerMax;
    for (id track in tracks) {
        NSString *code = YTMACETrackText(track, @"languageCode").lowercaseString;
        if (code.length == 0) continue;
        NSString *codeBase = [[code componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"-_"]] firstObject];
        if (![code isEqualToString:language.lowercaseString] && ![codeBase isEqualToString:base]) continue;
        NSString *vss = YTMACETrackText(track, @"VSSID") ?: @"";
        NSInteger rank = [vss hasPrefix:@"."] ? 0 : ([vss hasPrefix:@"a."] ? 1 : 2);
        if (rank < bestRank) {
            bestRank = rank;
            best = track;
        }
    }
    return best;
}

static id YTMACEPreferredCaptionTrack(id tracks) {
    id first = YTMACEFirstCaptionTrack(tracks);
    if (first == nil) return nil;
    NSArray *list = [tracks isKindOfClass:NSArray.class] ? tracks
        : ([tracks respondsToSelector:@selector(allObjects)]
            ? ((id (*)(id, SEL))objc_msgSend)(tracks, @selector(allObjects)) : nil);
    if (![list isKindOfClass:NSArray.class]) return first;
    NSString *preferred = [NSUserDefaults.standardUserDefaults
        stringForKey:@"YTMACE.Preference.Playback.CaptionLanguage"];
    id match = YTMACEBestCaptionTrackForLanguage(list, preferred);
    for (NSString *language in NSLocale.preferredLanguages) {
        if (match != nil) break;
        match = YTMACEBestCaptionTrackForLanguage(list, language);
    }
    if (match != nil) return match;
    for (id track in list) {
        if (![[YTMACETrackText(track, @"VSSID") ?: @"" lowercaseString] hasPrefix:@"t"]) return track;
    }
    return first;
}

static void YTMACEScheduleCaptionSelection(id track) {
    if (track == nil || !(YTMACECaptionsMode() == 1)) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                  (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        NSString *key = YTMACECaptionTrackKey(track);
        NSArray *controllers = nil;
        @synchronized (YTMACECaptionControllers) {
            controllers = YTMACECaptionControllers.allObjects;
        }
        for (id controller in controllers) {
            NSString *applied = objc_getAssociatedObject(
                controller, YTMACEAppliedCaptionAssociation);
            if ([applied isEqualToString:key]) {
                continue;
            }
            SEL selector = NSSelectorFromString(
                @"setSelectedCaptionTrack:selectionReason:");
            if (![controller respondsToSelector:selector]) {
                continue;
            }
            objc_setAssociatedObject(controller,
                YTMACEAppliedCaptionAssociation, key,
                OBJC_ASSOCIATION_COPY_NONATOMIC);
            ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(
                controller, selector, track, 1);
        }
    });
}

static id YTMACECaptionControllerAlloc(id receiver, SEL selector, NSZone *zone) {
    id result = OriginalCaptionControllerAlloc != NULL
        ? ((id (*)(id, SEL, NSZone *))OriginalCaptionControllerAlloc)(
            receiver, selector, zone) : nil;
    if (result != nil) {
        @synchronized (YTMACECaptionControllers) {
            [YTMACECaptionControllers addObject:result];
        }
    }
    return result;
}

static id YTMACECaptionControllerInit(id receiver, SEL selector) {
    IMP original = YTMACEMiscOriginal(receiver, selector);
    id result = original != NULL
        ? ((id (*)(id, SEL))original)(receiver, selector) : receiver;
    if (result != nil) {
        @synchronized (YTMACECaptionControllers) {
            [YTMACECaptionControllers addObject:result];
        }
    }
    return result;
}

static void YTMACECaptionTracksSetter(id receiver, SEL selector, id tracks) {
    IMP original = YTMACEMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, tracks);
    }
    id track = YTMACEPreferredCaptionTrack(tracks);
    id previousTrack = objc_getAssociatedObject(
        receiver, YTMACELastCaptionTrackAssociation);
    if (previousTrack != track) {
        objc_setAssociatedObject(receiver, YTMACELastCaptionTrackAssociation,
                                 track, OBJC_ASSOCIATION_ASSIGN);
        YTMACEScheduleCaptionSelection(track);
    }
    if (track == nil) {
        return;
    }
    objc_setAssociatedObject(receiver,
                             YTMACECaptionTracksAssociation,
                             tracks,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void YTMACECaptionTrackSetter(id receiver, SEL selector, id track) {
    IMP original = YTMACEMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, track);
    }
}

static void YTMACECaptionSelectedTrackSetter(id receiver,
                                             SEL selector,
                                             id track,
                                             NSInteger reason) {
    IMP original = YTMACEMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id, NSInteger))original)(receiver,
                                                      selector,
                                                      track,
                                                      reason);
    }
}

static void YTMACEHUDMessage(id receiver, SEL selector, id message) {
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.App.HUDAlertsHidden")) {
        return;
    }
    NSString *text = nil;
    if ([message isKindOfClass:NSString.class]) {
        text = message;
    } else if ([message isKindOfClass:NSAttributedString.class]) {
        text = [(NSAttributedString *)message string];
    } else {
        for (NSString *name in @[@"text", @"message", @"title"]) {
            SEL valueSelector = NSSelectorFromString(name);
            if (![message respondsToSelector:valueSelector]) {
                continue;
            }
            id value = ((id (*)(id, SEL))objc_msgSend)(message,
                                                       valueSelector);
            if ([value isKindOfClass:NSString.class]) {
                text = value;
                break;
            }
            if ([value isKindOfClass:NSAttributedString.class]) {
                text = [(NSAttributedString *)value string];
                break;
            }
        }
    }
    NSString *lower = text.lowercaseString;
    if (YTMACEMiniPlayerEnabled() &&
        [lower containsString:@"miniplayer"] &&
        [lower containsString:@"kids"]) {
        return;
    }
    IMP original = YTMACEMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, message);
    }
}

static void YTMACEStoreMiscOriginal(NSString *className,
                                    NSString *selectorName,
                                    IMP original) {
    Class cls = NSClassFromString(className);
    if (cls != Nil && original != NULL) {
        YTMACEMiscOriginals[YTMACEMiscKey(
            cls,
            NSSelectorFromString(selectorName)
        )] = [NSValue valueWithPointer:(const void *)original];
    }
}

static void YTMACEInstallMiscBool(NSString *className,
                                  NSString *selectorName,
                                  IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 2) {
        return;
    }
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != 'B' && type[0] != 'c') {
        return;
    }
    IMP original = NULL;
    if (YTMACEInstallInstanceHook(className, selectorName, replacement, &original)) {
        YTMACEStoreMiscOriginal(className, selectorName, original);
    }
}

static void YTMACEInstallMiscSetter(NSString *className,
                                    NSString *selectorName,
                                    IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 3) {
        return;
    }
    IMP original = NULL;
    if (YTMACEInstallInstanceHook(className, selectorName, replacement, &original)) {
        YTMACEStoreMiscOriginal(className, selectorName, original);
    }
}

static void YTMACEInstallMiscObjectSetter(NSString *className,
                                          NSString *selectorName,
                                          IMP replacement) {
    Class cls = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(cls, selector);
    if (method == NULL || method_getNumberOfArguments(method) != 3) {
        return;
    }
    char type[8] = {0};
    method_getArgumentType(method, 2, type, sizeof(type));
    if (type[0] != '@') {
        return;
    }
    IMP original = NULL;
    if (YTMACEInstallInstanceHook(className, selectorName,
                                  replacement, &original)) {
        YTMACEStoreMiscOriginal(className, selectorName, original);
    }
}

static void YTMACEInstallCaptionSelectedSetter(NSString *className) {
    NSString *selectorName = @"setSelectedCaptionTrack:selectionReason:";
    Class cls = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(cls, selector);
    if (method == NULL || method_getNumberOfArguments(method) != 4) {
        return;
    }
    char type[8] = {0};
    method_getArgumentType(method, 2, type, sizeof(type));
    if (type[0] != '@') {
        return;
    }
    IMP original = NULL;
    if (YTMACEInstallInstanceHook(className, selectorName,
                                  (IMP)YTMACECaptionSelectedTrackSetter,
                                  &original)) {
        YTMACEStoreMiscOriginal(className, selectorName, original);
    }
}

static BOOL YTMACEClassNameMatches(NSString *className,
                                   NSArray<NSString *> *tokens) {
    NSString *lower = className.lowercaseString;
    for (NSString *token in tokens) {
        if ([lower containsString:token]) {
            return YES;
        }
    }
    return NO;
}

static NSString *YTMACEMiscDiscoveryCacheKey(void) {
    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    return [@"YTMACEMiscHookTargets." stringByAppendingString:version];
}

static void YTMACEApplyMiscDiscoveryTarget(NSString *target) {
    NSArray<NSString *> *parts = [target componentsSeparatedByString:@"|"];
    if (parts.count != 3) return;
    NSString *kind = parts[0];
    NSString *className = parts[1];
    NSString *selectorName = parts[2];
    if ([kind isEqualToString:@"mini"]) {
        YTMACEInstallMiscBool(className, selectorName,
                              (IMP)YTMACEMiniPlayerValue);
    } else if ([kind isEqualToString:@"miniPause"]) {
        YTMACEInstallMiscBool(className, selectorName,
                              (IMP)YTMACEMiniPlayerPauseOnlyValue);
    } else if ([kind isEqualToString:@"captionBool"]) {
        YTMACEInstallMiscBool(className, selectorName,
                              (IMP)YTMACECaptionValue);
    } else if ([kind isEqualToString:@"captionSetter"]) {
        YTMACEInstallMiscSetter(className, selectorName,
                                (IMP)YTMACECaptionSetter);
    } else if ([kind isEqualToString:@"captionTracks"]) {
        YTMACEInstallMiscObjectSetter(className, selectorName,
                                      (IMP)YTMACECaptionTracksSetter);
    } else if ([kind isEqualToString:@"captionTrack"]) {
        YTMACEInstallMiscObjectSetter(className, selectorName,
                                      (IMP)YTMACECaptionTrackSetter);
    } else if ([kind isEqualToString:@"captionSelected"]) {
        YTMACEInstallCaptionSelectedSetter(className);
    }
}

static void YTMACEApplyCachedMiscDiscovery(void) {
    NSArray<NSString *> *targets = [NSUserDefaults.standardUserDefaults
        arrayForKey:YTMACEMiscDiscoveryCacheKey()];
    for (NSString *target in targets) {
        YTMACEApplyMiscDiscoveryTarget(target);
    }
}

static void YTMACEDiscoverMiscHooks(void) {
    NSSet<NSString *> *miniSelectors = [NSSet setWithArray:@[
        @"isPlayableInMiniPlayer", @"isPlayableInMiniplayer",
        @"miniplayerEnabled", @"isMiniplayerDisabled",
        @"miniPlayerDisabled", @"isMiniplayerUnavailable",
        @"enableIosFloatingMiniplayer", @"enableMiniPlayerOnlyWhenPlaying",
        @"disableMiniPlayerWhenPaused", @"disableIphoneMiniplayerTransitionFix",
        @"enableIosFloatingMiniplayerTransitionBugFix",
        @"enableMiniplayerErrorFix", @"enableMiniplayerChangesPostCairo",
        @"shouldOpenMiniplayerOnStateChange", @"shouldShowMiniPlayer",
        @"hasShouldShowMiniPlayer", @"hasDisplayMiniPlayer",
        @"hasMiniplayer", @"isMiniplayer", @"allowDockingForMiniplayer",
        @"blockedForKidsContent", @"hasBlockedForKidsContent"
    ]];
    NSSet<NSString *> *captionGetters = [NSSet setWithArray:@[
        @"captionsEnabled", @"areCaptionsEnabled", @"captionEnabled",
        @"isCaptionEnabled", @"closedCaptionsEnabled",
        @"closedCaptioningEnabled", @"captionsEnabledWhenAvailable",
        @"shouldShowCaptions", @"captionsActive", @"captionVisible",
        @"captionsVisible", @"captionsRequested", @"deviceCaptionsOn",
        @"captionsDisabled", @"captionsHidden",
        @"captionVisibilityPersistenceEnabled",
        @"captionLanguagePersistenceEnabled", @"respectDeviceCaptionSetting",
        @"inlinePlaybackCaptionHiddenOnStartEnabled"
    ]];
    NSSet<NSString *> *captionSetters = [NSSet setWithArray:@[
        @"setCaptionsEnabled:", @"setClosedCaptionsEnabled:",
        @"setCaptionEnabled:", @"setIsCaptionEnabled:",
        @"setCaptionsActive:", @"setCaptionVisible:",
        @"setCaptionsVisible:", @"setCaptionsRequested:",
        @"setDeviceCaptionsOn:", @"setCaptionsDisabled:",
        @"setCaptionsHidden:", @"setPersistentUserCaptionVisibility:",
        @"setUserPreferredCaptionVisibilityAsHidden:"
    ]];
    NSSet<NSString *> *trackLists = [NSSet setWithArray:@[
        @"setAvailableCaptionTracks:", @"setCaptionTrackArray:",
        @"setUserVisibleCaptionTracks:", @"setTracklistCaptionTracks:"
    ]];
    NSSet<NSString *> *trackSetters = [NSSet setWithArray:@[
        @"setActiveCaptionTrack:", @"setCaptionTrack:"
    ]];
    NSArray<NSString *> *miniTokens = @[
        @"mini", @"playability", @"playerresponse",
        @"watch", @"playerhotconfig", @"globalconfig"
    ];
    NSArray<NSString *> *captionTokens = @[
        @"caption", @"player", @"playback", @"watch", @"globalconfig"
    ];
    NSMutableOrderedSet<NSString *> *targets = [NSMutableOrderedSet orderedSet];
    for (NSString *className in YTMACEAppClassNames()) {
        BOOL mini = YTMACEClassNameMatches(className, miniTokens);
        BOOL caption = YTMACEClassNameMatches(className, captionTokens);
        if (!mini && !caption) continue;
        Class cls = NSClassFromString(className);
        if (cls == Nil) continue;
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0;
             methodIndex < methodCount;
             methodIndex++) {
            NSString *selectorName = NSStringFromSelector(
                method_getName(methods[methodIndex])
            );
            NSString *kind = nil;
            if (mini && [selectorName isEqualToString:
                         @"isMiniplayerRendererPlaybackModePauseOnly"]) {
                kind = @"miniPause";
            } else if (mini && [miniSelectors containsObject:selectorName]) {
                kind = @"mini";
            } else if (caption &&
                       [captionGetters containsObject:selectorName]) {
                kind = @"captionBool";
            } else if (caption &&
                       [captionSetters containsObject:selectorName]) {
                kind = @"captionSetter";
            } else if (caption &&
                       [trackLists containsObject:selectorName]) {
                kind = @"captionTracks";
            } else if (caption &&
                       [trackSetters containsObject:selectorName]) {
                kind = @"captionTrack";
            } else if (caption && [selectorName isEqualToString:
                       @"setSelectedCaptionTrack:selectionReason:"]) {
                kind = @"captionSelected";
            }
            if (kind != nil) {
                [targets addObject:[NSString stringWithFormat:@"%@|%@|%@",
                    kind, className, selectorName]];
            }
        }
        free(methods);
    }

    NSArray<NSString *> *result = targets.array;
    [NSUserDefaults.standardUserDefaults setObject:result
                                    forKey:YTMACEMiscDiscoveryCacheKey()];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSString *target in result) {
            YTMACEApplyMiscDiscoveryTarget(target);
        }
    });
}

void YTMACEInstallMiscellaneousHooks(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:@"YTMACE.Preference.Playback.CaptionsMode"] == nil) {
        NSInteger legacy = [defaults boolForKey:@"YTMACE.Preference.Playback.CaptionsDisabled"] ? 2
            : ([defaults boolForKey:@"YTMACE.Preference.Playback.CaptionsAlwaysOn"] ? 1 : 0);
        if (legacy != 0) [defaults setInteger:legacy forKey:@"YTMACE.Preference.Playback.CaptionsMode"];
    }
    if (YTMACEMiscOriginals == nil) {
        YTMACEMiscOriginals = [NSMutableDictionary dictionary];
        YTMACECaptionControllers = [NSHashTable weakObjectsHashTable];
    }
    YTMACEResolveForcedIdiom();
    if (YTMACEIdiomForced) {
        YTMACEComputeIdiomRanges();
        for (NSString *name in @[@"YTCommonUtils", @"OGLMetrics"]) {
            YTMACEInstallClassHook(name, @"isIPad",
                                   (IMP)YTMACEForcedIsIPad, NULL);
        }
        YTMACEInstallInstanceHook(@"UIDevice", @"userInterfaceIdiom",
                                  (IMP)YTMACEUserInterfaceIdiom,
                                  &OriginalDeviceIdiom);
    }
    YTMACEInstallInstanceHook(@"UIView", @"addInteraction:",
                              (IMP)YTMACEAddInteraction,
                              &OriginalAddInteraction);
    YTMACEInstallInstanceHook(@"UIView", @"semanticContentAttribute",
                              (IMP)YTMACESemanticContent,
                              &OriginalSemanticContent);
    YTMACEInstallInstanceHook(@"UIView", @"setSemanticContentAttribute:",
                              (IMP)YTMACESetSemanticContent,
                              &OriginalSetSemanticContent);
    NSArray<NSString *> *miniClasses = @[
        @"YTIPlayabilityStatus",
        @"YTPlayerResponse",
        @"YTIPlayerResponse",
        @"YTMiniplayerController"
    ];
    NSArray<NSString *> *miniSelectors = @[
        @"isPlayableInMiniPlayer",
        @"isPlayableInMiniplayer",
        @"miniplayerEnabled",
        @"isMiniplayerDisabled",
        @"miniPlayerDisabled",
        @"isMiniplayerUnavailable"
    ];
    for (NSString *className in miniClasses) {
        YTMACEInstallMiscBool(className,
            @"isMiniplayerRendererPlaybackModePauseOnly",
            (IMP)YTMACEMiniPlayerPauseOnlyValue);
        for (NSString *selectorName in miniSelectors) {
            YTMACEInstallMiscBool(className, selectorName, (IMP)YTMACEMiniPlayerValue);
        }
    }

    for (NSString *className in @[@"YTIPlayabilityStatus", @"YTPlayerResponse"] ) {
        for (NSString *selectorName in @[
            @"isAgeRestricted",
            @"requiresAgeVerification",
            @"shouldShowAgeGate",
            @"ageGateRequired",
            @"isAgeVerified",
            @"isAgeAllowed"
        ]) {
            YTMACEInstallMiscBool(className, selectorName, (IMP)YTMACEAgeValue);
        }
    }

    NSArray<NSString *> *captionClasses = @[
        @"YTPlayerViewController",
        @"YTLocalPlaybackController",
        @"YTMainAppVideoPlayerOverlayViewController",
        @"YTCaptionController"
    ];
    for (NSString *className in captionClasses) {
        for (NSString *selectorName in @[
            @"captionsEnabled",
            @"areCaptionsEnabled",
            @"isCaptionTrackSelected",
            @"closedCaptionsEnabled",
            @"captionsDisabled"
        ]) {
            YTMACEInstallMiscBool(className, selectorName, (IMP)YTMACECaptionValue);
        }
        for (NSString *selectorName in @[
            @"setCaptionsEnabled:",
            @"setClosedCaptionsEnabled:"
        ]) {
            YTMACEInstallMiscSetter(className, selectorName, (IMP)YTMACECaptionSetter);
        }
    }

    NSString *controllerClass = @"MLInnerTubeCaptionController";
    YTMACEInstallClassHook(controllerClass, @"allocWithZone:",
                          (IMP)YTMACECaptionControllerAlloc,
                          &OriginalCaptionControllerAlloc);
    IMP controllerOriginal = NULL;
    if (YTMACEInstallInstanceHook(controllerClass, @"init",
                                  (IMP)YTMACECaptionControllerInit,
                                  &controllerOriginal)) {
        YTMACEStoreMiscOriginal(controllerClass, @"init",
                                controllerOriginal);
    }
    YTMACEApplyCachedMiscDiscovery();
    static dispatch_once_t discoveryObserverToken;
    dispatch_once(&discoveryObserverToken, ^{
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:nil
                    usingBlock:^(__unused NSNotification *notification) {
            if ([NSUserDefaults.standardUserDefaults
                    arrayForKey:YTMACEMiscDiscoveryCacheKey()].count != 0) {
                return;
            }
            static dispatch_once_t discoveryToken;
            dispatch_once(&discoveryToken, ^{
                for (NSNumber *delay in @[@0.5, @5.0]) {
                    dispatch_after(
                        dispatch_time(DISPATCH_TIME_NOW,
                          (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                            YTMACEDiscoverMiscHooks();
                        }
                    );
                }
            });
        }];
    });

    for (NSString *selectorName in @[@"showMessageMainThread:", @"showMessage:"]) {
        IMP original = NULL;
        if (YTMACEInstallInstanceHook(@"GOOHUDManagerInternal",
                                      selectorName,
                                      (IMP)YTMACEHUDMessage,
                                      &original)) {
            YTMACEStoreMiscOriginal(@"GOOHUDManagerInternal", selectorName, original);
        }
    }
}
