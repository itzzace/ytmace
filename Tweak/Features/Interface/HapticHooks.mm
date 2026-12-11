#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString * const YTMACEHapticsDisabledKey = @"YTMACE.Preference.App.HapticsDisabled";
static NSMutableDictionary<NSString *, NSValue *> *YTMACEHapticOriginals;

static IMP YTMACEHapticOriginal(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEHapticsDisabledKey)) return NULL;
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        NSString *key = [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(selector)];
        IMP original = (IMP)[YTMACEHapticOriginals[key] pointerValue];
        if (original != NULL) return original;
    }
    return NULL;
}

static void YTMACEHapticPlain(id receiver, SEL selector) {
    IMP original = YTMACEHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL))original)(receiver, selector);
}

static void YTMACEHapticIntensity(id receiver, SEL selector, CGFloat intensity) {
    IMP original = YTMACEHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL, CGFloat))original)(receiver, selector, intensity);
}

static void YTMACEHapticLocation(id receiver, SEL selector, CGPoint location) {
    IMP original = YTMACEHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL, CGPoint))original)(receiver, selector, location);
}

static void YTMACEHapticIntensityLocation(id receiver, SEL selector, CGFloat intensity, CGPoint location) {
    IMP original = YTMACEHapticOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, CGFloat, CGPoint))original)(receiver, selector, intensity, location);
    }
}

static void YTMACEHapticType(id receiver, SEL selector, NSInteger type) {
    IMP original = YTMACEHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL, NSInteger))original)(receiver, selector, type);
}

static void YTMACEHapticTypeLocation(id receiver, SEL selector, NSInteger type, CGPoint location) {
    IMP original = YTMACEHapticOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, NSInteger, CGPoint))original)(receiver, selector, type, location);
    }
}

static BOOL YTMACEInstallHapticHook(NSString *className, NSString *selectorName, IMP replacement) {
    IMP original = NULL;
    if (!YTMACEInstallInstanceHook(className, selectorName, replacement, &original) || original == NULL) {
        return NO;
    }
    YTMACEHapticOriginals[[NSString stringWithFormat:@"%@|%@", className, selectorName]] =
        [NSValue valueWithPointer:(const void *)original];
    return YES;
}

void YTMACEInstallHapticHooks(void) {
    if (YTMACEHapticOriginals == nil) YTMACEHapticOriginals = [NSMutableDictionary dictionary];
    NSString *impact = @"UIImpactFeedbackGenerator";
    NSString *selection = @"UISelectionFeedbackGenerator";
    NSString *notification = @"UINotificationFeedbackGenerator";
    NSString *canvas = @"UICanvasFeedbackGenerator";
    BOOL impactPlain = YTMACEInstallHapticHook(impact, @"impactOccurred", (IMP)YTMACEHapticPlain);
    BOOL impactIntensity = YTMACEInstallHapticHook(impact, @"impactOccurredWithIntensity:",
                                                   (IMP)YTMACEHapticIntensity);
    BOOL impactLocation = YTMACEInstallHapticHook(impact, @"impactOccurredAtLocation:",
                                                  (IMP)YTMACEHapticLocation);
    BOOL impactBoth = YTMACEInstallHapticHook(impact, @"impactOccurredWithIntensity:atLocation:",
                                              (IMP)YTMACEHapticIntensityLocation);
    BOOL selectionPlain = YTMACEInstallHapticHook(selection, @"selectionChanged", (IMP)YTMACEHapticPlain);
    BOOL selectionLocation = YTMACEInstallHapticHook(selection, @"selectionChangedAtLocation:",
                                                     (IMP)YTMACEHapticLocation);
    BOOL notificationPlain = YTMACEInstallHapticHook(notification, @"notificationOccurred:",
                                                     (IMP)YTMACEHapticType);
    BOOL notificationLocation = YTMACEInstallHapticHook(notification, @"notificationOccurred:atLocation:",
                                                        (IMP)YTMACEHapticTypeLocation);
    BOOL canvasAlignment = YTMACEInstallHapticHook(canvas, @"alignmentOccurredAtLocation:",
                                                   (IMP)YTMACEHapticLocation);
    BOOL canvasPath = YTMACEInstallHapticHook(canvas, @"pathCompletedAtLocation:", (IMP)YTMACEHapticLocation);
    YTMACEDownloadLog(@"haptics", @"hooks impact=%d/%d/%d/%d selection=%d/%d notification=%d/%d canvas=%d/%d",
                      impactPlain, impactIntensity, impactLocation, impactBoth, selectionPlain, selectionLocation,
                      notificationPlain, notificationLocation, canvasAlignment, canvasPath);
}
