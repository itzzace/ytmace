#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const YTMACEPreventShortsOpenKey =
    @"YTMACE.Preference.Shorts.PreventAutoOpen";

static IMP OriginalEligibilityModern;
static IMP OriginalEligibilityLegacy;
static IMP OriginalExecuteModern;
static IMP OriginalExecuteLegacy;
static IMP OriginalResumeToShorts;
static IMP OriginalShortsTargeted;
static IMP OriginalLaunchToShorts;

static BOOL YTMACEStartupTabIsOther(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"YTMACE.Preference.Tabs.Startup"];
    if ([stored isKindOfClass:NSString.class]) {
        NSString *token = stored;
        return token.length != 0 && ![token isEqualToString:@"shorts"];
    }
    NSInteger index = [stored respondsToSelector:@selector(integerValue)] ? [stored integerValue] : 0;
    return index > 0 && index != 3;
}

static BOOL YTMACEPreventShortsOpen(void) {
    return YTMACEFeatureEnabled(YTMACEPreventShortsOpenKey) || YTMACEStartupTabIsOther();
}

static BOOL YTMACEEligibilityModern(id receiver,
                                    SEL selector,
                                    id launchOptions,
                                    id sceneOptions) {
    if (YTMACEPreventShortsOpen()) {
        YTMACEDownloadLog(@"shorts", @"eligibility suppressed");
        return NO;
    }
    return OriginalEligibilityModern == NULL ? NO
        : ((BOOL (*)(id, SEL, id, id))OriginalEligibilityModern)(
            receiver, selector, launchOptions, sceneOptions);
}

static BOOL YTMACEEligibilityLegacy(id receiver,
                                    SEL selector,
                                    long long applicationState,
                                    id launchOptions) {
    if (YTMACEPreventShortsOpen()) {
        YTMACEDownloadLog(@"shorts", @"eligibility suppressed");
        return NO;
    }
    return OriginalEligibilityLegacy == NULL ? NO
        : ((BOOL (*)(id, SEL, long long, id))OriginalEligibilityLegacy)(
            receiver, selector, applicationState, launchOptions);
}

static BOOL YTMACEExecuteModern(id receiver,
                                SEL selector,
                                id responder,
                                id launchOptions,
                                id sceneOptions) {
    if (YTMACEPreventShortsOpen()) {
        YTMACEDownloadLog(@"shorts", @"execution suppressed");
        return NO;
    }
    return OriginalExecuteModern == NULL ? NO
        : ((BOOL (*)(id, SEL, id, id, id))OriginalExecuteModern)(
            receiver, selector, responder, launchOptions, sceneOptions);
}

static BOOL YTMACEExecuteLegacy(id receiver,
                                SEL selector,
                                id responder,
                                long long applicationState,
                                id launchOptions) {
    if (YTMACEPreventShortsOpen()) {
        YTMACEDownloadLog(@"shorts", @"execution suppressed");
        return NO;
    }
    return OriginalExecuteLegacy == NULL ? NO
        : ((BOOL (*)(id, SEL, id, long long, id))OriginalExecuteLegacy)(
            receiver, selector, responder, applicationState, launchOptions);
}

static id YTMACEResumeToShorts(id receiver, SEL selector) {
    if (YTMACEPreventShortsOpen()) return nil;
    return OriginalResumeToShorts == NULL ? nil
        : ((id (*)(id, SEL))OriginalResumeToShorts)(receiver, selector);
}

static id YTMACEShortsTargeted(id receiver, SEL selector) {
    if (YTMACEPreventShortsOpen()) return nil;
    return OriginalShortsTargeted == NULL ? nil
        : ((id (*)(id, SEL))OriginalShortsTargeted)(receiver, selector);
}

static id YTMACELaunchToShorts(id receiver, SEL selector) {
    if (YTMACEPreventShortsOpen()) return nil;
    return OriginalLaunchToShorts == NULL ? nil
        : ((id (*)(id, SEL))OriginalLaunchToShorts)(receiver, selector);
}

void YTMACEInstallShortsStartupHooks(void) {
    NSString *coordinator = nil;
    for (NSString *name in @[@"YTShortsStartupCoordinatorImpl",
                             @"YTShortsStartupCoordinator"]) {
        if (NSClassFromString(name) != Nil) {
            coordinator = name;
            break;
        }
    }
    if (coordinator == nil) {
        YTMACEDownloadLog(@"shorts", @"startup coordinator not found");
        return;
    }

    const BOOL eligibilityModern = YTMACEInstallInstanceHook(
        coordinator,
        @"evaluateShortsStartupEligibilityWithLaunchOptions:sceneConnectionOptions:",
        (IMP)YTMACEEligibilityModern, &OriginalEligibilityModern);
    const BOOL eligibilityLegacy = YTMACEInstallInstanceHook(
        coordinator,
        @"evaluateShortsStartupEligibilityWithApplicationState:launchOptions:",
        (IMP)YTMACEEligibilityLegacy, &OriginalEligibilityLegacy);
    const BOOL executeModern = YTMACEInstallInstanceHook(
        coordinator,
        @"executeStartupWithResponder:launchOptions:sceneConnectionOptions:",
        (IMP)YTMACEExecuteModern, &OriginalExecuteModern);
    const BOOL executeLegacy = YTMACEInstallInstanceHook(
        coordinator,
        @"executeStartupWithResponder:applicationState:launchOptions:",
        (IMP)YTMACEExecuteLegacy, &OriginalExecuteLegacy);
    const BOOL resume = YTMACEInstallInstanceHook(
        coordinator, @"evaluateResumeToShorts",
        (IMP)YTMACEResumeToShorts, &OriginalResumeToShorts);
    const BOOL targeted = YTMACEInstallInstanceHook(
        coordinator, @"evaluateShortsTargeted",
        (IMP)YTMACEShortsTargeted, &OriginalShortsTargeted);
    const BOOL launch = YTMACEInstallInstanceHook(
        coordinator, @"launchToShorts",
        (IMP)YTMACELaunchToShorts, &OriginalLaunchToShorts);

    YTMACEDownloadLog(@"shorts",
                      @"startup hooks on %@ em=%d el=%d xm=%d xl=%d r=%d t=%d l=%d enabled=%d",
                      coordinator, eligibilityModern, eligibilityLegacy,
                      executeModern, executeLegacy, resume, targeted, launch,
                      YTMACEPreventShortsOpen());
}
