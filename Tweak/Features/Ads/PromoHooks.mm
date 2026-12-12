#import "../../YTMACE.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

static IMP OriginalMealbarPromo;
static IMP OriginalPromosheet;
static IMP OriginalUpgradeDialog;
static IMP OriginalOldUpgradeDialog;
static IMP OriginalShouldShowUpgrade;
static IMP OriginalShouldShowUpgradeDialog;
static IMP OriginalYouTherePrompt;
static IMP OriginalThrottleInterstitial;

static BOOL YTMACEHidePromos(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Ads.PremiumPromosHidden");
}

static void YTMACEMealbarPromo(id receiver, SEL selector, id event) {
    if (!YTMACEHidePromos() && OriginalMealbarPromo != NULL) {
        ((void (*)(id, SEL, id))OriginalMealbarPromo)(receiver, selector, event);
    }
}

static void YTMACEPromosheet(id receiver, SEL selector, id event) {
    if (!YTMACEHidePromos() && OriginalPromosheet != NULL) {
        ((void (*)(id, SEL, id))OriginalPromosheet)(receiver, selector, event);
    }
}

static void YTMACEUpgradeDialog(id receiver, SEL selector) {
    if (!YTMACEHidePromos() && OriginalUpgradeDialog != NULL) {
        ((void (*)(id, SEL))OriginalUpgradeDialog)(receiver, selector);
    }
}

static void YTMACEOldUpgradeDialog(id receiver, SEL selector) {
    if (!YTMACEHidePromos() && OriginalOldUpgradeDialog != NULL) {
        ((void (*)(id, SEL))OriginalOldUpgradeDialog)(receiver, selector);
    }
}

static BOOL YTMACEShouldShowUpgrade(id receiver, SEL selector) {
    return YTMACEHidePromos() ? NO :
        (OriginalShouldShowUpgrade != NULL &&
         ((BOOL (*)(id, SEL))OriginalShouldShowUpgrade)(receiver, selector));
}

static BOOL YTMACEShouldShowUpgradeDialog(id receiver, SEL selector) {
    return YTMACEHidePromos() ? NO :
        (OriginalShouldShowUpgradeDialog != NULL &&
         ((BOOL (*)(id, SEL))OriginalShouldShowUpgradeDialog)(receiver, selector));
}

// "Video paused. Continue watching?" YouTube can ask through the controller
// or a command from the server, so block every path.
static BOOL YTMACEBlockYouThere(void) {
    return YTMACEHidePromos() || YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.YouThereDisabled");
}

static IMP OriginalShowYouThere;
static IMP OriginalLegacyShouldShowYouThere;
static IMP OriginalLegacyShowYouThere;
static IMP OriginalYouThereCommands;

static BOOL YTMACEShouldShowYouThere(id receiver, SEL selector) {
    return YTMACEBlockYouThere() ? NO :
        (OriginalYouTherePrompt != NULL &&
         ((BOOL (*)(id, SEL))OriginalYouTherePrompt)(receiver, selector));
}

static void YTMACEShowYouThere(id receiver, SEL selector) {
    if (YTMACEBlockYouThere()) {
        YTMACEDebugLog(@"youthere", @"blocked prompt");
        return;
    }
    if (OriginalShowYouThere != NULL) ((void (*)(id, SEL))OriginalShowYouThere)(receiver, selector);
}

static BOOL YTMACELegacyShouldShowYouThere(id receiver, SEL selector) {
    return YTMACEBlockYouThere() ? NO :
        (OriginalLegacyShouldShowYouThere != NULL &&
         ((BOOL (*)(id, SEL))OriginalLegacyShouldShowYouThere)(receiver, selector));
}

static void YTMACELegacyShowYouThere(id receiver, SEL selector) {
    if (YTMACEBlockYouThere()) return;
    if (OriginalLegacyShowYouThere != NULL) ((void (*)(id, SEL))OriginalLegacyShowYouThere)(receiver, selector);
}

static BOOL YTMACEYouThereCommands(id receiver, SEL selector) {
    return YTMACEBlockYouThere() ? NO :
        (OriginalYouThereCommands != NULL &&
         ((BOOL (*)(id, SEL))OriginalYouThereCommands)(receiver, selector));
}

static BOOL YTMACEInterstitialIsPromo(id command, NSString **outMatch) {
    if (command == nil) return NO;
    NSString *text = [[command description] lowercaseString];
    if (text.length == 0) return NO;
    if ([text containsString:@"post"] || [text containsString:@"image"] ||
        [text containsString:@"lightbox"] || [text containsString:@"attachment"]) {
        if (outMatch != NULL) *outMatch = @"post content";
        return NO;
    }
    for (NSString *marker in @[@"premium", @"upsell", @"mealbar",
                               @"promo_sheet", @"promosheet"]) {
        if ([text containsString:marker]) {
            if (outMatch != NULL) *outMatch = marker;
            return YES;
        }
    }
    return NO;
}

static BOOL YTMACEShouldThrottleInterstitial(id receiver, SEL selector) {
    if (YTMACEHidePromos()) {
        NSString *match = nil;
        BOOL promo = YTMACEInterstitialIsPromo(receiver, &match);
        if (promo) {
            YTMACEDebugLog(@"promo", @"throttled interstitial (%@)", match);
            return YES;
        }
        // Modals with client throttling rules only show
        // once per time window.
        SEL hasRules = NSSelectorFromString(@"hasModalClientThrottlingRules");
        SEL rules = NSSelectorFromString(@"modalClientThrottlingRules");
        SEL setOnce = NSSelectorFromString(@"setOncePerTimeWindow:");
        if ([receiver respondsToSelector:hasRules] && [receiver respondsToSelector:rules] &&
            ((BOOL (*)(id, SEL))objc_msgSend)(receiver, hasRules)) {
            id value = ((id (*)(id, SEL))objc_msgSend)(receiver, rules);
            if ([value respondsToSelector:setOnce]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(value, setOnce, YES);
                YTMACEDebugLog(@"promo", @"interstitial set once per window");
            }
        }
    }
    return OriginalThrottleInterstitial != NULL &&
        ((BOOL (*)(id, SEL))OriginalThrottleInterstitial)(receiver, selector);
}

// Event handlers for commerce alerts (like "renew Premium"), promo
// interstitials and promo sheets. YouTube registers them once at setup, so
// the setting applies from the next launch.
static IMP OriginalCommerceHandlers;
static IMP OriginalInterstitialHandlers;
static IMP OriginalPromosheetHandlers;

static void YTMACECommerceHandlers(id receiver, SEL selector) {
    if (YTMACEHidePromos()) {
        YTMACEDebugLog(@"promo", @"blocked commerce handlers");
        return;
    }
    if (OriginalCommerceHandlers != NULL) ((void (*)(id, SEL))OriginalCommerceHandlers)(receiver, selector);
}

static void YTMACEInterstitialHandlers(id receiver, SEL selector) {
    if (YTMACEHidePromos()) {
        YTMACEDebugLog(@"promo", @"blocked interstitial handlers");
        return;
    }
    if (OriginalInterstitialHandlers != NULL) ((void (*)(id, SEL))OriginalInterstitialHandlers)(receiver, selector);
}

static void YTMACEPromosheetHandlers(id receiver, SEL selector) {
    if (YTMACEHidePromos()) {
        YTMACEDebugLog(@"promo", @"blocked promo sheet handlers");
        return;
    }
    if (OriginalPromosheetHandlers != NULL) ((void (*)(id, SEL))OriginalPromosheetHandlers)(receiver, selector);
}

static IMP OriginalCanShowPromo[2];
static IMP OriginalCanShowPromoCap[2];
static IMP OriginalCanShowPromoCaps[2];

static BOOL YTMACECanShowPromo0(id r, SEL s) {
    if (YTMACEHidePromos()) return NO;
    return OriginalCanShowPromo[0] != NULL && ((BOOL (*)(id, SEL))OriginalCanShowPromo[0])(r, s);
}
static BOOL YTMACECanShowPromo1(id r, SEL s) {
    if (YTMACEHidePromos()) return NO;
    return OriginalCanShowPromo[1] != NULL && ((BOOL (*)(id, SEL))OriginalCanShowPromo[1])(r, s);
}
static BOOL YTMACECanShowPromoCap0(id r, SEL s, id cap) {
    if (YTMACEHidePromos()) return NO;
    return OriginalCanShowPromoCap[0] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCap[0])(r, s, cap);
}
static BOOL YTMACECanShowPromoCap1(id r, SEL s, id cap) {
    if (YTMACEHidePromos()) return NO;
    return OriginalCanShowPromoCap[1] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCap[1])(r, s, cap);
}
static BOOL YTMACECanShowPromoCaps0(id r, SEL s, id caps) {
    if (YTMACEHidePromos()) return NO;
    return OriginalCanShowPromoCaps[0] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCaps[0])(r, s, caps);
}
static BOOL YTMACECanShowPromoCaps1(id r, SEL s, id caps) {
    if (YTMACEHidePromos()) return NO;
    return OriginalCanShowPromoCaps[1] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCaps[1])(r, s, caps);
}

static IMP OriginalShowSurvey;

static void YTMACEShowSurvey(id receiver, SEL selector, id renderer, id responder) {
    if (YTMACEHidePromos()) return;
    if (OriginalShowSurvey != NULL) ((void (*)(id, SEL, id, id))OriginalShowSurvey)(receiver, selector, renderer, responder);
}

// Music's Home banner for a Premium preview ("Keep listening to ad-free
// music") is an Elements compact banner linking to the Premium page. It's
// taken out of its section's items before Music builds the page.
static BOOL YTMACEIsPremiumBanner(id item) {
    SEL getter = NSSelectorFromString(@"elementRenderer");
    if (![item respondsToSelector:getter]) return NO;
    id renderer = ((id (*)(id, SEL))objc_msgSend)(item, getter);
    NSData *data = [renderer respondsToSelector:@selector(elementData)] ? ((id (*)(id, SEL))objc_msgSend)(renderer, @selector(elementData)) : nil;
    if (![data isKindOfClass:NSData.class] || data.length == 0) return NO;
    static const char banner[] = "music_compact_banner.eml";
    static const char premium[] = "SPunlimited";
    return memmem(data.bytes, data.length, banner, sizeof(banner) - 1) != NULL &&
           memmem(data.bytes, data.length, premium, sizeof(premium) - 1) != NULL;
}

static IMP OriginalItemSectionContents;
static NSMutableArray *YTMACEItemSectionContents(id self, SEL _cmd) {
    NSMutableArray *items = ((id (*)(id, SEL))OriginalItemSectionContents)(self, _cmd);
    if (!YTMACEHidePromos() || ![items isKindOfClass:NSMutableArray.class] || items.count == 0) return items;
    NSIndexSet *drop = [items indexesOfObjectsPassingTest:^BOOL(id item, __unused NSUInteger index, __unused BOOL *stop) {
        return YTMACEIsPremiumBanner(item);
    }];
    if (drop.count) {
        [items removeObjectsAtIndexes:drop];
        YTMACEDebugLog(@"promo", @"removed Premium banner");
    }
    return items;
}

void YTMACEInstallPromoHooks(void) {
    YTMACEInstallInstanceHook(@"YTIItemSectionRenderer", @"contentsArray", (IMP)YTMACEItemSectionContents, &OriginalItemSectionContents);
    YTMACEInstallInstanceHook(@"YTCommerceEventGroupHandler", @"addEventHandlers",
                              (IMP)YTMACECommerceHandlers, &OriginalCommerceHandlers);
    YTMACEInstallInstanceHook(@"YTInterstitialPromoEventGroupHandler", @"addEventHandlers",
                              (IMP)YTMACEInterstitialHandlers, &OriginalInterstitialHandlers);
    YTMACEInstallInstanceHook(@"YTPromosheetEventGroupHandler", @"addEventHandlers",
                              (IMP)YTMACEPromosheetHandlers, &OriginalPromosheetHandlers);
    NSArray<NSString *> *throttles = @[@"YTPromoThrottleController", @"YTPromoThrottleControllerImpl"];
    IMP canShow[2] = {(IMP)YTMACECanShowPromo0, (IMP)YTMACECanShowPromo1};
    IMP canShowCap[2] = {(IMP)YTMACECanShowPromoCap0, (IMP)YTMACECanShowPromoCap1};
    IMP canShowCaps[2] = {(IMP)YTMACECanShowPromoCaps0, (IMP)YTMACECanShowPromoCaps1};
    for (NSUInteger i = 0; i < 2; i++) {
        YTMACEInstallInstanceHook(throttles[i], @"canShowThrottledPromo",
                                  canShow[i], &OriginalCanShowPromo[i]);
        YTMACEInstallInstanceHook(throttles[i], @"canShowThrottledPromoWithFrequencyCap:",
                                  canShowCap[i], &OriginalCanShowPromoCap[i]);
        YTMACEInstallInstanceHook(throttles[i], @"canShowThrottledPromoWithFrequencyCaps:",
                                  canShowCaps[i], &OriginalCanShowPromoCaps[i]);
    }
    YTMACEInstallInstanceHook(@"YTSurveyController", @"showSurveyWithRenderer:surveyParentResponder:",
                              (IMP)YTMACEShowSurvey, &OriginalShowSurvey);
    YTMACEInstallInstanceHook(@"YTMealbarPromoController",
                              @"showMealbarPromoWithEvent:",
                              (IMP)YTMACEMealbarPromo,
                              &OriginalMealbarPromo);
    YTMACEInstallInstanceHook(@"YTPromosheetController",
                              @"presentPromosheetWithEvent:",
                              (IMP)YTMACEPromosheet,
                              &OriginalPromosheet);
    YTMACEInstallInstanceHook(@"YTUpgradeController", @"showUpgradeDialog",
                              (IMP)YTMACEUpgradeDialog,
                              &OriginalUpgradeDialog);
    YTMACEInstallInstanceHook(@"YTUpgradeController", @"showOldUpgradeDialog",
                              (IMP)YTMACEOldUpgradeDialog,
                              &OriginalOldUpgradeDialog);
    YTMACEInstallInstanceHook(@"YTGlobalConfig", @"shouldShowUpgrade",
                              (IMP)YTMACEShouldShowUpgrade,
                              &OriginalShouldShowUpgrade);
    YTMACEInstallInstanceHook(@"YTGlobalConfig", @"shouldShowUpgradeDialog",
                              (IMP)YTMACEShouldShowUpgradeDialog,
                              &OriginalShouldShowUpgradeDialog);
    YTMACEInstallInstanceHook(@"YTYouThereControllerImpl",
                              @"shouldShowYouTherePrompt",
                              (IMP)YTMACEShouldShowYouThere,
                              &OriginalYouTherePrompt);
    YTMACEInstallInstanceHook(@"YTYouThereControllerImpl", @"showYouTherePrompt",
                              (IMP)YTMACEShowYouThere, &OriginalShowYouThere);
    YTMACEInstallInstanceHook(@"YTYouThereController", @"shouldShowYouTherePrompt",
                              (IMP)YTMACELegacyShouldShowYouThere, &OriginalLegacyShouldShowYouThere);
    YTMACEInstallInstanceHook(@"YTYouThereController", @"showYouTherePrompt",
                              (IMP)YTMACELegacyShowYouThere, &OriginalLegacyShowYouThere);
    YTMACEInstallInstanceHook(@"YTColdConfig", @"enableYouthereCommandsOnIos",
                              (IMP)YTMACEYouThereCommands, &OriginalYouThereCommands);
    YTMACEInstallInstanceHook(@"YTIShowFullscreenInterstitialCommand",
                              @"shouldThrottleInterstitial",
                              (IMP)YTMACEShouldThrottleInterstitial,
                              &OriginalThrottleInterstitial);
}
