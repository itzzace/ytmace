#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <objc/runtime.h>

// Background play for free accounts. Selectors are from YouTube Music 9.49.

static BOOL YTMACEMusicBackground(void) {
    return YTMACEFeatureEnabled(YTMACEBackgroundPlaybackKey);
}

static BOOL YTMACEMusicPrompts(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Ads.PremiumPromosHidden");
}

#define YTMACE_BOOL_GETTER(name, gate)                                      \
    static IMP Original##name;                                              \
    static BOOL YTMACE##name(id self, SEL _cmd) {                           \
        if (gate()) return YES;                                             \
        return Original##name != NULL && ((BOOL (*)(id, SEL))Original##name)(self, _cmd); \
    }

#define YTMACE_NIL_GETTER(name, gate)                                       \
    static IMP Original##name;                                              \
    static id YTMACE##name(id self, SEL _cmd) {                             \
        if (gate()) return nil;                                             \
        return Original##name != NULL ? ((id (*)(id, SEL))Original##name)(self, _cmd) : nil; \
    }

#define YTMACE_VOID_SKIP(name, gate)                                        \
    static IMP Original##name;                                              \
    static void YTMACE##name(id self, SEL _cmd) {                           \
        if (gate()) return;                                                 \
        if (Original##name != NULL) ((void (*)(id, SEL))Original##name)(self, _cmd); \
    }

YTMACE_BOOL_GETTER(StatusPlayable, YTMACEMusicBackground)
YTMACE_BOOL_GETTER(DataPlayable, YTMACEMusicBackground)
YTMACE_BOOL_GETTER(MetadataBackground, YTMACEMusicBackground)
YTMACE_BOOL_GETTER(LocalBackgroundable, YTMACEMusicBackground)
YTMACE_BOOL_GETTER(RendererBackgroundable, YTMACEMusicBackground)
YTMACE_VOID_SKIP(PauseIneligible, YTMACEMusicBackground)
YTMACE_VOID_SKIP(SkipIneligible, YTMACEMusicBackground)
YTMACE_VOID_SKIP(MaybeStopBackground, YTMACEMusicBackground)
YTMACE_VOID_SKIP(ScheduleUpsellNotification, YTMACEMusicBackground)
YTMACE_NIL_GETTER(UpsellNotificationTrigger, YTMACEMusicBackground)
YTMACE_NIL_GETTER(StatusBackgroundUpsell, YTMACEMusicBackground)
YTMACE_NIL_GETTER(ResponseBackgroundUpsell, YTMACEMusicBackground)
YTMACE_NIL_GETTER(RendererBackgroundUpsell, YTMACEMusicBackground)
YTMACE_NIL_GETTER(StatusOfflineUpsell, YTMACEMusicPrompts)
YTMACE_NIL_GETTER(ResponseOfflineUpsell, YTMACEMusicPrompts)

static IMP OriginalShouldSkipIneligible;
static BOOL YTMACEShouldSkipIneligible(id self, SEL _cmd, int policy) {
    if (YTMACEMusicBackground()) return NO;
    return OriginalShouldSkipIneligible != NULL &&
        ((BOOL (*)(id, SEL, int))OriginalShouldSkipIneligible)(self, _cmd, policy);
}

typedef id (*YTMACEPlayerStatusInit)(id, SEL, BOOL, BOOL, BOOL, int, BOOL, BOOL, id, id, id, BOOL, BOOL, int);
static IMP OriginalPlayerStatusInit;
static id YTMACEPlayerStatusInitHook(id self, SEL _cmd, BOOL external, BOOL background, BOOL inlineActive,
                                     int layout, BOOL audioOnly, BOOL embargo, id embargoToken, id clipID,
                                     id linkState, BOOL muted, BOOL pip, int loopStatus) {
    if (YTMACEMusicBackground()) background = YES;
    return ((YTMACEPlayerStatusInit)OriginalPlayerStatusInit)(self, _cmd, external, background, inlineActive,
        layout, audioOnly, embargo, embargoToken, clipID, linkState, muted, pip, loopStatus);
}

void YTMACEInstallMusicPlaybackHooks(void) {
    struct { NSString *cls; NSString *sel; IMP imp; IMP *orig; } hooks[] = {
        {@"YTIPlayabilityStatus", @"isPlayableInBackground", (IMP)YTMACEStatusPlayable, &OriginalStatusPlayable},
        {@"YTIPlayabilityStatus", @"backgroundUpsell", (IMP)YTMACEStatusBackgroundUpsell, &OriginalStatusBackgroundUpsell},
        {@"YTIPlayabilityStatus", @"offlineUpsell", (IMP)YTMACEStatusOfflineUpsell, &OriginalStatusOfflineUpsell},
        {@"YTIPlayerResponse", @"backgroundUpsell", (IMP)YTMACEResponseBackgroundUpsell, &OriginalResponseBackgroundUpsell},
        {@"YTIPlayerResponse", @"offlineUpsell", (IMP)YTMACEResponseOfflineUpsell, &OriginalResponseOfflineUpsell},
        {@"YTIBackgroundabilityRenderer", @"backgroundable", (IMP)YTMACERendererBackgroundable, &OriginalRendererBackgroundable},
        {@"YTIBackgroundabilityRenderer", @"backgroundUpsell", (IMP)YTMACERendererBackgroundUpsell, &OriginalRendererBackgroundUpsell},
        {@"YTPlaybackData", @"isPlayableInBackground", (IMP)YTMACEDataPlayable, &OriginalDataPlayable},
        {@"YTMMusicAppMetadataImpl", @"canPlayBackgroundableContent", (IMP)YTMACEMetadataBackground, &OriginalMetadataBackground},
        {@"YTLocalPlaybackController", @"isPlaybackBackgroundable", (IMP)YTMACELocalBackgroundable, &OriginalLocalBackgroundable},
        {@"YTLocalPlaybackController", @"shouldSkipBackgroundIneligiblePlaybackWithPolicy:", (IMP)YTMACEShouldSkipIneligible, &OriginalShouldSkipIneligible},
        {@"YTLocalPlaybackController", @"pauseBackgroundIneligiblePlayback", (IMP)YTMACEPauseIneligible, &OriginalPauseIneligible},
        {@"YTLocalPlaybackController", @"skipBackgroundIneligiblePlayback", (IMP)YTMACESkipIneligible, &OriginalSkipIneligible},
        {@"YTLocalPlaybackController", @"maybeStopBackgroundPlayback", (IMP)YTMACEMaybeStopBackground, &OriginalMaybeStopBackground},
        {@"YTMBackgroundUpsellNotificationController", @"maybeScheduleBackgroundUpsellNotification", (IMP)YTMACEScheduleUpsellNotification, &OriginalScheduleUpsellNotification},
        {@"YTMBackgroundUpsellNotificationController", @"upsellNotificationTriggerOnBackground", (IMP)YTMACEUpsellNotificationTrigger, &OriginalUpsellNotificationTrigger},
        {@"YTPlayerStatus", @"initWithExternalPlayback:backgroundPlayback:inlinePlaybackActive:layout:userAudioOnlyModeActive:embargoActive:embargoStatusToken:clipID:accountLinkState:muted:pictureInPicture:playlistLoopStatus:", (IMP)YTMACEPlayerStatusInitHook, &OriginalPlayerStatusInit},
    };
    NSUInteger count = sizeof(hooks) / sizeof(hooks[0]), installed = 0;
    NSMutableArray *missing = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        if (YTMACEInstallInstanceHook(hooks[i].cls, hooks[i].sel, hooks[i].imp, hooks[i].orig)) installed++;
        else [missing addObject:[NSString stringWithFormat:@"%@ %@", hooks[i].cls, hooks[i].sel]];
    }
    YTMACEDownloadLog(@"music", @"playback hooks %lu/%lu missing=%@", (unsigned long)installed,
                      (unsigned long)count, missing);
}
