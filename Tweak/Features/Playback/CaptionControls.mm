#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

static BOOL YTMACEHasRememberedSource;
static NSMutableSet<NSString *> *YTMACEAppliedKeys;
static NSMutableDictionary<NSString *, NSNumber *> *YTMACERestoredAt;
static const NSTimeInterval YTMACERestoreWindow = 4.0;
static NSMutableSet<NSString *> *YTMACEFailedKeys;
static NSString *YTMACELastAppliedKey;

static BOOL YTMACECaptionKeyFailed(NSString *key) {
    if (key.length == 0 || YTMACEFailedKeys == nil) return NO;
    @synchronized (YTMACEFailedKeys) {
        return [YTMACEFailedKeys containsObject:key];
    }
}

static NSString *YTMACECurrentVideoID(id player) {
    SEL selector = NSSelectorFromString(@"currentVideoID");
    if (![player respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(player, selector);
    return [value isKindOfClass:NSString.class] ? value : nil;
}
static NSTimeInterval YTMACECaptionBackoffUntil;

static __weak id YTMACERememberedTrack;
static NSString *YTMACERememberedVSSID;
static NSString *YTMACERememberedLanguage;
static long long YTMACERememberedSource;
static BOOL YTMACEHasRememberedTrack;
static NSString *const YTMACECaptionsUserOffKey = @"YTMACE.State.CaptionsUserOff";

static NSString *YTMACECaptionString(id track, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (track == nil || ![track respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(track, selector);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static id YTMACECaptionValueForKey(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (receiver == nil || ![receiver respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static void YTMACERememberTrack(id track, long long source) {
    YTMACERememberedTrack = track;
    YTMACERememberedVSSID = [YTMACECaptionString(track, @"VSSID") copy];
    YTMACERememberedLanguage = [YTMACECaptionString(track, @"languageCode") copy];
    YTMACERememberedSource = source;
    YTMACEHasRememberedSource = YES;
    YTMACEHasRememberedTrack = YES;
}

static id YTMACEMatchingTrack(id player) {
    id video = YTMACECaptionValueForKey(player, @"activeVideo");
    id available = YTMACECaptionValueForKey(video, @"availableCaptionTracks")
        ?: YTMACECaptionValueForKey(player, @"availableCaptionTracks");
    if (![available isKindOfClass:NSArray.class]) return YTMACERememberedTrack;
    for (id track in (NSArray *)available) {
        NSString *vssID = YTMACECaptionString(track, @"VSSID");
        if (YTMACERememberedVSSID.length != 0 &&
            [vssID isEqualToString:YTMACERememberedVSSID]) {
            return track;
        }
    }
    for (id track in (NSArray *)available) {
        NSString *language = YTMACECaptionString(track, @"languageCode");
        if (YTMACERememberedLanguage.length != 0 &&
            [language isEqualToString:YTMACERememberedLanguage]) {
            return track;
        }
    }
    return YTMACERememberedTrack;
}


static NSString *const YTMACEPreferredLanguageKey =
    @"YTMACE.Preference.Playback.CaptionLanguage";

void YTMACECaptionsSnapshot(id player) {
    id video = YTMACECaptionValueForKey(player, @"activeVideo");
    id active = YTMACECaptionValueForKey(video, @"activeCaptionTrack");
    if (active != nil) {
        YTMACERememberTrack(active, YTMACERememberedSource);
    }
}

void YTMACECaptionsRestore(id player) {
    if (!YTMACEHasRememberedTrack) return;
    if (YTMACECaptionBackoffUntil != 0 &&
        CACurrentMediaTime() < YTMACECaptionBackoffUntil) {
        return;
    }
    id video = YTMACECaptionValueForKey(player, @"activeVideo");
    if (YTMACECaptionValueForKey(video, @"activeCaptionTrack") != nil) return;

    id track = YTMACEMatchingTrack(player);
    if (track == nil) return;

    NSString *videoID = YTMACECurrentVideoID(player);
    NSString *language = YTMACECaptionString(track, @"languageCode") ?: @"?";
    NSString *restoreKey = videoID.length != 0
        ? [NSString stringWithFormat:@"%@|%@", videoID, language] : nil;
    if (YTMACERestoredAt == nil) {
        YTMACERestoredAt = [NSMutableDictionary dictionary];
    }
    const NSTimeInterval now = CACurrentMediaTime();
    NSNumber *lastRestore = restoreKey != nil ? YTMACERestoredAt[restoreKey] : nil;
    if (lastRestore != nil && now - lastRestore.doubleValue < YTMACERestoreWindow) {
        return;
    }
    if (YTMACECaptionKeyFailed(restoreKey)) return;

    SEL setter = NSSelectorFromString(@"setActiveCaptionTrack:source:");
    if (![player respondsToSelector:setter]) return;
    if (restoreKey != nil) {
        if (YTMACERestoredAt.count >= 64) {
            [YTMACERestoredAt removeAllObjects];
        }
        YTMACERestoredAt[restoreKey] = @(now);
        YTMACELastAppliedKey = restoreKey;
    }
    ((void (*)(id, SEL, id, long long))objc_msgSend)(
        player, setter, track, YTMACERememberedSource);
    YTMACEDownloadLog(@"fix", @"captions restored %@ video=%@", language,
                      videoID ?: @"?");
}
