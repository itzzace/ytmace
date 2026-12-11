#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalSetActiveCaptionTrack;
static IMP OriginalSetSingleVideoCaptionTrack;
static IMP OriginalSetCaptionError;
static IMP OriginalSetLocalCaptionTrack;
static IMP OriginalSetMDXCaptionTrack;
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

static void YTMACENoteCaptionFailure(NSString *key) {
    if (key.length == 0) return;
    if (YTMACEFailedKeys == nil) {
        YTMACEFailedKeys = [NSMutableSet set];
    }
    @synchronized (YTMACEFailedKeys) {
        if (YTMACEFailedKeys.count >= 128) {
            [YTMACEFailedKeys removeAllObjects];
        }
        [YTMACEFailedKeys addObject:key];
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

static void YTMACESetActiveCaptionTrack(id receiver,
                                        SEL selector,
                                        id track,
                                        long long source) {
    YTMACEDownloadLog(@"caption", @"app set track=%@ source=%lld class=%@",
                      YTMACECaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (track == nil && source == 4) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:YTMACECaptionsUserOffKey];
    } else if (track != nil && source != 3) {
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:YTMACECaptionsUserOffKey];
    }
    if (track != nil) {
        YTMACERememberTrack(track, source);
    } else {
        YTMACEHasRememberedTrack = NO;
        YTMACERememberedTrack = nil;
        YTMACERememberedVSSID = nil;
        YTMACERememberedLanguage = nil;
    }
    if (OriginalSetActiveCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetActiveCaptionTrack)(
            receiver, selector, track, source);
    }
}

static void YTMACESetSingleVideoCaptionTrack(id receiver,
                                             SEL selector,
                                             id track,
                                             long long source) {
    YTMACEDownloadLog(@"caption", @"single set track=%@ source=%lld class=%@",
                      YTMACECaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (track != nil) {
        YTMACERememberTrack(track, source);
    }
    if (OriginalSetSingleVideoCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetSingleVideoCaptionTrack)(
            receiver, selector, track, source);
    }
}

static void YTMACESetCaptionError(id receiver, SEL selector, id error) {
    if (error != nil) {
        NSError *value = [error isKindOfClass:NSError.class] ? error : nil;
        YTMACEDownloadLog(@"caption",
                          @"ERROR domain=%@ code=%ld desc=%@ class=%@",
                          value.domain ?: @"?", (long)value.code,
                          value.localizedDescription ?: [error description],
                          NSStringFromClass(object_getClass(receiver)));
        if (value.code == 429) {
            YTMACENoteCaptionFailure(YTMACELastAppliedKey);
            YTMACECaptionBackoffUntil = CACurrentMediaTime() + 30;
            YTMACEDownloadLog(@"caption",
                              @"429 cooldown 30s blamed=%@",
                              YTMACELastAppliedKey ?: @"nil");
        }
    }
    if (OriginalSetCaptionError != NULL) {
        ((void (*)(id, SEL, id))OriginalSetCaptionError)(receiver, selector,
                                                        error);
    }
}

static void YTMACESetLocalCaptionTrack(id receiver, SEL selector, id track,
                                       long long source) {
    YTMACEDownloadLog(@"caption", @"local set track=%@ source=%lld class=%@",
                      YTMACECaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (OriginalSetLocalCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetLocalCaptionTrack)(
            receiver, selector, track, source);
    }
}

static void YTMACESetMDXCaptionTrack(id receiver, SEL selector, id track,
                                     long long source) {
    YTMACEDownloadLog(@"caption", @"mdx set track=%@ source=%lld class=%@",
                      YTMACECaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (OriginalSetMDXCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetMDXCaptionTrack)(
            receiver, selector, track, source);
    }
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

static NSString *YTMACETrackLanguage(id track) {
    id value = YTMACECaptionValueForKey(track, @"languageCode");
    return [value isKindOfClass:NSString.class] ? value : nil;
}

void YTMACEApplyPreferredCaptionLanguage(id player) {
    if (YTMACECaptionsMode() == 2) return;
    NSString *preferred = [NSUserDefaults.standardUserDefaults
        stringForKey:YTMACEPreferredLanguageKey];
    if (preferred.length == 0) return;

    id video = YTMACECaptionValueForKey(player, @"activeVideo");
    id available = YTMACECaptionValueForKey(video, @"availableCaptionTracks")
        ?: YTMACECaptionValueForKey(player, @"availableCaptionTracks");
    if (![available isKindOfClass:NSArray.class] || [available count] == 0) {
        return;
    }
    id active = YTMACECaptionValueForKey(video, @"activeCaptionTrack");
    if (active != nil &&
        [NSUserDefaults.standardUserDefaults boolForKey:YTMACECaptionsUserOffKey]) {
        // captions are showing again, so the user turned them back on
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:YTMACECaptionsUserOffKey];
        YTMACEDebugLog(@"caption", @"captions back on, clearing off flag");
    }
    if (active != nil &&
        [YTMACETrackLanguage(active) hasPrefix:preferred]) {
        return;
    }
    if (active == nil && YTMACECaptionsMode() != 1 &&
        [NSUserDefaults.standardUserDefaults boolForKey:YTMACECaptionsUserOffKey]) {
        YTMACEDebugLog(@"caption", @"skip, user turned captions off");
        __weak id weakPlayer = player;
        const double delays[] = { 2.0, 5.0 };
        for (size_t index = 0; index < 2; index++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[index] * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                id strong = weakPlayer;
                id current = YTMACECaptionValueForKey(strong, @"activeVideo");
                if (YTMACECaptionValueForKey(current, @"activeCaptionTrack") != nil) {
                    YTMACEApplyPreferredCaptionLanguage(strong);
                }
            });
        }
        return;
    }

    if (YTMACECaptionBackoffUntil != 0 &&
        CACurrentMediaTime() < YTMACECaptionBackoffUntil) {
        return;
    }

    NSString *videoID = nil;
    SEL videoIDSel = NSSelectorFromString(@"currentVideoID");
    if ([player respondsToSelector:videoIDSel]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(player, videoIDSel);
        if ([value isKindOfClass:NSString.class]) videoID = value;
    }
    NSString *appliedKey = videoID.length != 0
        ? [NSString stringWithFormat:@"%@|%@", videoID, preferred] : nil;
    if (YTMACEAppliedKeys == nil) {
        YTMACEAppliedKeys = [NSMutableSet set];
    }
    if (appliedKey != nil && [YTMACEAppliedKeys containsObject:appliedKey]) {
        return;
    }
    if (YTMACECaptionKeyFailed(appliedKey)) {
        YTMACEDownloadLog(@"caption", @"skip known-failed %@", appliedKey);
        return;
    }

    id exact = nil;
    NSInteger exactRank = NSIntegerMax;
    id prefix = nil;
    NSMutableArray<NSString *> *vssList = [NSMutableArray array];
    for (id track in (NSArray *)available) {
        NSString *code = YTMACETrackLanguage(track);
        if (code.length == 0) continue;
        NSString *vss = YTMACECaptionString(track, @"VSSID") ?: @"";
        if ([code caseInsensitiveCompare:preferred] == NSOrderedSame) {
            [vssList addObject:vss.length != 0 ? vss : @"-"];
            NSInteger rank = 2;
            if ([vss hasPrefix:@"."]) {
                rank = 0;
            } else if ([vss hasPrefix:@"a."]) {
                rank = 1;
            }
            if (rank < exactRank) {
                exactRank = rank;
                exact = track;
            }
            continue;
        }
        if (prefix == nil && [code.lowercaseString
                hasPrefix:preferred.lowercaseString]) {
            prefix = track;
        }
    }
    if (vssList.count > 1) {
        YTMACEDownloadLog(@"caption", @"candidates %@ picked rank=%ld",
                          [vssList componentsJoinedByString:@","],
                          (long)exactRank);
    }
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    for (id track in (NSArray *)available) {
        [codes addObject:YTMACETrackLanguage(track) ?: @"?"];
    }
    YTMACEDownloadLog(@"caption",
                      @"apply preferred=%@ count=%lu tracks=%@ active=%@ "
                       "haveSource=%d source=%lld",
                      preferred, (unsigned long)[available count],
                      [codes componentsJoinedByString:@","],
                      YTMACETrackLanguage(active) ?: @"nil",
                      YTMACEHasRememberedSource, YTMACERememberedSource);

    id chosen = exact ?: prefix;
    if (chosen == nil) {
        YTMACEDownloadLog(@"caption",
                          @"no usable track for %@ translatedOnly=%@",
                          preferred,
                          vssList.count != 0
                            ? [vssList componentsJoinedByString:@","] : @"-");
        return;
    }
    SEL setter = NSSelectorFromString(@"setActiveCaptionTrack:source:");
    if (![player respondsToSelector:setter]) return;
    if (appliedKey != nil) {
        if (YTMACEAppliedKeys.count >= 64) {
            [YTMACEAppliedKeys removeAllObjects];
        }
        [YTMACEAppliedKeys addObject:appliedKey];
        YTMACELastAppliedKey = appliedKey;
    }
    const long long applySource = 3;
    ((void (*)(id, SEL, id, long long))objc_msgSend)(
        player, setter, chosen, applySource);
    YTMACEDownloadLog(@"caption",
                      @"applied preferred=%@ chosen=%@ vss=%@ exact=%d "
                       "source=%lld video=%@",
                      preferred, YTMACETrackLanguage(chosen) ?: @"?",
                      YTMACECaptionString(chosen, @"VSSID") ?: @"-",
                      exact != nil, applySource,
                      videoID ?: @"?");
}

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

void YTMACEInstallCaptionHooks(void) {
    BOOL pvc = YTMACEInstallInstanceHook(@"YTPlayerViewController",
                                        @"setActiveCaptionTrack:source:",
                                        (IMP)YTMACESetActiveCaptionTrack,
                                        &OriginalSetActiveCaptionTrack);
    BOOL svc = YTMACEInstallInstanceHook(
        @"YTSingleVideoController", @"setActiveCaptionTrack:source:",
        (IMP)YTMACESetSingleVideoCaptionTrack,
        &OriginalSetSingleVideoCaptionTrack);
    BOOL err = YTMACEInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"setCaptionError:",
        (IMP)YTMACESetCaptionError, &OriginalSetCaptionError);
    BOOL loc = YTMACEInstallInstanceHook(
        @"YTLocalPlaybackController", @"setActiveCaptionTrack:source:",
        (IMP)YTMACESetLocalCaptionTrack, &OriginalSetLocalCaptionTrack);
    BOOL mdx = YTMACEInstallInstanceHook(
        @"MDXPlaybackController", @"setActiveCaptionTrack:source:",
        (IMP)YTMACESetMDXCaptionTrack, &OriginalSetMDXCaptionTrack);
    YTMACEDownloadLog(@"caption",
                      @"hooks pvc=%d single=%d error=%d local=%d mdx=%d",
                      pvc, svc, err, loc, mdx);
}
