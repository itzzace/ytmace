#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/YTMACEDownloadPlayerController.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const YTMACEShortsPiPKey = @"YTMACE.Preference.Shorts.PiPDisabled";

static IMP YTMACEShortsOrigAllowed;
static IMP YTMACEShortsOrigEligible;
static IMP YTMACEShortsOrigCanEnable;
static IMP YTMACEOrigSetWatchViewLayout;

static NSString *const YTMACEMiniplayerPiPKey = @"YTMACE.Preference.Playback.MiniplayerPiPDisabled";
static __weak id YTMACEWatchLayer;

static void YTMACESetWatchViewLayout(id self, SEL _cmd, long long layout) {
    ((void (*)(id, SEL, long long))YTMACEOrigSetWatchViewLayout)(self, _cmd, layout);
    YTMACEWatchLayer = self;
    YTMACEDebugLog(@"pip", @"watch layout=%lld", layout);
}

// The watch page is collapsed into the miniplayer.
static BOOL YTMACEMiniplayerBlocksPiP(void) {
    if (!YTMACEFeatureEnabled(YTMACEMiniplayerPiPKey)) return NO;
    id layer = YTMACEWatchLayer;
    SEL expanded = NSSelectorFromString(@"isWatchExpanded");
    if (layer == nil || ![layer respondsToSelector:expanded]) return NO;
    BOOL blocked = !((BOOL (*)(id, SEL))objc_msgSend)(layer, expanded);
    YTMACEDebugLog(@"pip", @"miniplayer block=%@", blocked ? @"YES" : @"NO");
    return blocked;
}

static id YTMACEShortsPiPOwner(id controller) {
    Ivar ivar = class_getInstanceVariable(object_getClass(controller), "_delegate");
    if (ivar == NULL) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (type == NULL || type[0] != '@') return nil;
    return object_getIvar(controller, ivar);
}

static BOOL YTMACELibraryOwnsPiP(void) {
    YTMACEDownloadPlaybackSession *session = YTMACEDownloadPlaybackSession.existingSession;
    return session.currentURL != nil && session.player.rate != 0.0f;
}

BOOL YTMACEPiPUserStartActive(void);

// "PiP Only With Button": nothing but the YTMACE PiP button may start PiP.
// A PiP that is already open is left alone.
static BOOL YTMACEPiPButtonOnlyBlocks(void) {
    if (!YTMACEFeatureEnabled(YTMACEPiPButtonOnlyKey)) return NO;
    BOOL blocked = !YTMACEPiPUserStartActive();
    static BOOL lastBlocked;
    if (blocked != lastBlocked) {
        lastBlocked = blocked;
        YTMACEDebugLog(@"pip", @"button-only block=%@", blocked ? @"YES" : @"NO");
    }
    return blocked;
}

static BOOL YTMACEShortsBlocksPiP(id controller) {
    if (YTMACELibraryOwnsPiP()) return YES;
    if (YTMACEPiPButtonOnlyBlocks()) return YES;
    if (YTMACEMiniplayerBlocksPiP()) return YES;
    if (!YTMACEFeatureEnabled(YTMACEShortsPiPKey)) return NO;
    SEL parentSel = NSSelectorFromString(@"parentResponder");
    id current = YTMACEShortsPiPOwner(controller);
    for (NSUInteger depth = 0; current != nil && depth < 10; depth++) {
        NSString *name = NSStringFromClass([current class]);
        if ([name containsString:@"Reel"] || [name containsString:@"Shorts"] ||
            YTMACEPlayerIsShorts(current)) {
            return YES;
        }
        if (![current respondsToSelector:parentSel]) break;
        current = ((id (*)(id, SEL))objc_msgSend)(current, parentSel);
    }
    return NO;
}

// YouTube says no to PiP for free accounts outside the US; with YTMACE PiP
// on, every video that isn't blocked above can use it.
static BOOL YTMACEShortsAllowed(id self, SEL _cmd) {
    if (YTMACEShortsBlocksPiP(self)) return NO;
    if (YTMACEFeatureEnabled(YTMACEPiPKey)) return YES;
    return ((BOOL (*)(id, SEL))YTMACEShortsOrigAllowed)(self, _cmd);
}

static BOOL YTMACEShortsEligible(id self, SEL _cmd) {
    if (YTMACEShortsBlocksPiP(self)) return NO;
    BOOL eligible = ((BOOL (*)(id, SEL))YTMACEShortsOrigEligible)(self, _cmd);
    if (!eligible && (YTMACEFeatureEnabled(YTMACEBackgroundPlaybackKey) || YTMACEFeatureEnabled(YTMACEPiPKey))) return YES;
    return eligible;
}

static BOOL YTMACEShortsCanEnable(id self, SEL _cmd) {
    if (YTMACEShortsBlocksPiP(self)) return NO;
    if (YTMACEFeatureEnabled(YTMACEPiPKey)) return YES;
    return ((BOOL (*)(id, SEL))YTMACEShortsOrigCanEnable)(self, _cmd);
}

void YTMACEInstallShortsPiPHooks(void) {
    NSString *pipClass = @"YTPlayerPIPController";
    YTMACEInstallInstanceHook(pipClass, @"isPictureInPictureAllowed",
        (IMP)YTMACEShortsAllowed, &YTMACEShortsOrigAllowed);
    YTMACEInstallInstanceHook(pipClass, @"isEligibleForPictureInPicture",
        (IMP)YTMACEShortsEligible, &YTMACEShortsOrigEligible);
    YTMACEInstallInstanceHook(pipClass, @"canEnablePictureInPicture",
        (IMP)YTMACEShortsCanEnable, &YTMACEShortsOrigCanEnable);
    YTMACEInstallInstanceHook(@"YTWatchLayerViewController", @"setWatchViewLayout:",
        (IMP)YTMACESetWatchViewLayout, &YTMACEOrigSetWatchViewLayout);
}
