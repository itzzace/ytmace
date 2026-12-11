/*
 * Playback error recovery adapted from YTPlaybackFix by Mark02.
 * https://github.com/Mark02-2012/YTPlaybackFix
 *
 * Copyright (c) 2026 Mark02
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Localization.h"
#import <UIKit/UIKit.h>

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const YTMACEPlaybackFixKey = @"YTMACE.Preference.Playback.Fix";
static const NSTimeInterval YTMACEStallGrace = 0.8;
static const double YTMACEProgressEpsilon = 0.15;

static NSString *const YTMACEPlaybackErrorDomain =
    @"com.google.ios.youtube.ErrorDomain.playback";

static double gLatestTime = 0.0;
static BOOL gIsTimeToRetry = NO;
static bool gEmergencyCheckRunning = false;

static IMP OriginalCurrentVideoMediaTime;
static IMP OriginalSeekToTime;
static IMP OriginalHandleError;

NSInteger YTMACEPlaybackFixMode(void) {
    if (!YTMACEMasterEnabled()) return 0;
    id stored = YTMACEPreferenceObject(@"YTMACE.Preference.Playback.FixMode");
    if ([stored respondsToSelector:@selector(integerValue)]) {
        const NSInteger mode = [stored integerValue];
        return mode >= 0 && mode <= 3 ? mode : 0;
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.HLSMode")) return 2;
    return YTMACEFeatureEnabled(YTMACEPlaybackFixKey) ? 1 : 0;
}

static BOOL YTMACEPlaybackFixEnabled(void) {
    return YTMACEPlaybackFixMode() == 1;
}

static id YTMACEParentResponder(id overlay) {
    SEL responderGetter = NSSelectorFromString(@"parentResponder");
    if (![overlay respondsToSelector:responderGetter]) {
        YTMACEDownloadLog(@"fix", @"parentResponder unavailable");
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(overlay, responderGetter);
}

static void YTMACESendRetryEvent(id overlay, NSString *stage) {
    id responder = YTMACEParentResponder(overlay);
    if (responder == nil) {
        YTMACEDownloadLog(@"fix", @"%@ no responder", stage);
        return;
    }
    Class eventClass = NSClassFromString(@"YTPlayerTapToRetryResponderEvent");
    SEL factory = NSSelectorFromString(@"eventWithFirstResponder:");
    if (eventClass == Nil || ![eventClass respondsToSelector:factory]) {
        YTMACEDownloadLog(@"fix", @"%@ event class missing", stage);
        return;
    }
    id event = ((id (*)(Class, SEL, id))objc_msgSend)(eventClass, factory,
                                                      responder);
    SEL send = NSSelectorFromString(@"send");
    if (event == nil || ![event respondsToSelector:send]) {
        YTMACEDownloadLog(@"fix", @"%@ event not created", stage);
        return;
    }
    ((void (*)(id, SEL))objc_msgSend)(event, send);
    YTMACEDownloadLog(@"fix", @"%@ retry event sent to %@", stage,
                      NSStringFromClass([responder class]));
}

static BOOL YTMACEReloadPlayer(id pvc, NSString *stage) {
    SEL activeGetter = NSSelectorFromString(@"activeVideo");
    if (pvc == nil || ![pvc respondsToSelector:activeGetter]) return NO;
    id video = ((id (*)(id, SEL))objc_msgSend)(pvc, activeGetter);
    SEL reloadSel = NSSelectorFromString(@"player:reloadWithContext:");
    SEL mediaGetter = NSSelectorFromString(@"mediaPlayer");
    Class contextClass = NSClassFromString(@"MLPlayerReloadContext");
    SEL contextInit = NSSelectorFromString(
        @"initWithStartPlayback:refreshStreamingData:");
    if (video == nil || contextClass == Nil ||
        ![video respondsToSelector:reloadSel] ||
        ![video respondsToSelector:mediaGetter]) {
        YTMACEDownloadLog(@"fix", @"%@ player reload unavailable on %@", stage,
                          video == nil ? @"nil" : NSStringFromClass([video class]));
        YTMACEDebugLog(@"fix", @"%@ reload pvc=%@ video=%@ reload=%d media=%d context=%d", stage,
                       NSStringFromClass([pvc class]), video ? NSStringFromClass([video class]) : @"nil",
                       [video respondsToSelector:reloadSel], [video respondsToSelector:mediaGetter],
                       contextClass != Nil);
        return NO;
    }
    id allocated = [contextClass alloc];
    if (![allocated respondsToSelector:contextInit]) return NO;
    id context = ((id (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
        allocated, contextInit, YES, YES);
    if (context == nil) return NO;
    id media = ((id (*)(id, SEL))objc_msgSend)(video, mediaGetter);
    ((void (*)(id, SEL, id, id))objc_msgSend)(video, reloadSel, media, context);
    YTMACEDownloadLog(@"fix", @"%@ player reload on %@", stage,
                      NSStringFromClass([video class]));
    return YES;
}

static void YTMACESeek(id player, double position, NSString *stage) {
    SEL seek = NSSelectorFromString(@"seekToTime:");
    if (![player respondsToSelector:seek]) {
        YTMACEDownloadLog(@"fix", @"%@ seek unavailable", stage);
        return;
    }
    ((void (*)(id, SEL, double))objc_msgSend)(player, seek, position);
    YTMACEDownloadLog(@"fix", @"%@ seek %.2f", stage, position);
}


static void YTMACEScheduleCaptionRestore(id player) {
    __weak id weakPlayer = player;
    const double delays[] = { 0.6, 1.5, 3.0 };
    for (size_t index = 0; index < sizeof(delays) / sizeof(delays[0]); index++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delays[index] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            YTMACECaptionsRestore(weakPlayer);
        });
    }
}

static double YTMACEPosition(id player) {
    SEL time = NSSelectorFromString(@"currentVideoMediaTime");
    if (![player respondsToSelector:time]) return -1.0;
    return ((double (*)(id, SEL))objc_msgSend)(player, time);
}

static double YTMACECurrentVideoMediaTime(id receiver, SEL selector) {
    const double value = OriginalCurrentVideoMediaTime == NULL
        ? 0.0
        : ((double (*)(id, SEL))OriginalCurrentVideoMediaTime)(receiver, selector);
    gLatestTime = value;
    return value;
}

static void YTMACESeekToTime(id receiver, SEL selector, double time) {
    gLatestTime = time;
    if (OriginalSeekToTime != NULL) {
        ((void (*)(id, SEL, double))OriginalSeekToTime)(receiver, selector, time);
    }
}


// The player's "Something went wrong" screen: add the real reason, a hint for
// what to try in YTMACE, and a button that copies the log for an issue.
static NSString *YTMACEErrorReason;
static NSString *YTMACEErrorChain;
static BOOL YTMACEErrorNetwork;
static CFAbsoluteTime YTMACEErrorTime;
static IMP OriginalErrorShowMessage;
static IMP OriginalErrorLayout;
static IMP OriginalErrorShowReason;
static IMP OriginalErrorUpdateState;
static const void *YTMACEErrorInfoKey = &YTMACEErrorInfoKey;

static void YTMACERememberPlaybackError(id error) {
    if (![error isKindOfClass:NSError.class]) return;
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    NSString *reason = nil;
    BOOL network = NO;
    NSError *current = error;
    for (int depth = 0; current != nil && depth < 6; depth++) {
        [chain addObject:[NSString stringWithFormat:@"%@ %ld", current.domain, (long)current.code]];
        if ([current.domain isEqualToString:NSURLErrorDomain]) network = YES;
        NSString *text = current.userInfo[NSLocalizedDescriptionKey];
        if ([text isKindOfClass:NSString.class] && text.length != 0) reason = text;
        current = current.userInfo[NSUnderlyingErrorKey];
    }
    YTMACEErrorReason = reason;
    YTMACEErrorChain = [chain componentsJoinedByString:@" > "];
    YTMACEErrorNetwork = network;
    YTMACEErrorTime = CFAbsoluteTimeGetCurrent();
    YTMACEDownloadLog(@"fix", @"player error %@ reason=%@", YTMACEErrorChain, reason ?: @"-");
}

static NSString *YTMACEErrorHint(void) {
    if (YTMACEErrorNetwork) return YTMACELocalized(@"Check your connection and try again.");
    NSString *fix = YTMACELocalized(@"Playback Fix");
    // TV Streams fixes most refusals; if that's already on, HLS is the next thing to try.
    NSString *option = YTMACEPlaybackFixMode() == 3 ? YTMACELocalized(@"HLS Streams") : YTMACELocalized(@"TV Streams");
    return [NSString stringWithFormat:YTMACELocalized(@"Try %@ > %@ in YTMACE settings."), fix, option];
}

@interface YTMACEErrorInfo : NSObject
@property(nonatomic, strong) UILabel *detail;
@end

@implementation YTMACEErrorInfo
@end

static UIView *YTMACEErrorSubview(UIView *view, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![view respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(view, selector);
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static void YTMACEErrorAttach(UIView *receiver) {
    YTMACEErrorInfo *info = objc_getAssociatedObject(receiver, YTMACEErrorInfoKey);
    // The reason is only shown when the player itself just failed; the hint
    // shows on every error screen, since errors YouTube offers no retry for
    // (and ones from the server response, with no player error) are often
    // fixed by HLS too.
    const BOOL fresh = YTMACEErrorTime != 0 && CFAbsoluteTimeGetCurrent() - YTMACEErrorTime < 10.0;
    if (info == nil) {
        info = [YTMACEErrorInfo new];
        UILabel *detail = [UILabel new];
        detail.numberOfLines = 2;
        detail.lineBreakMode = NSLineBreakByTruncatingTail;
        detail.textAlignment = NSTextAlignmentCenter;
        detail.font = [UIFont systemFontOfSize:11.0];
        detail.textColor = [UIColor colorWithWhite:1.0 alpha:0.7];
        info.detail = detail;
        [receiver addSubview:detail];
        objc_setAssociatedObject(receiver, YTMACEErrorInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Skip the reason when YouTube's own labels already say it.
    BOOL shown = NO;
    if (fresh && YTMACEErrorReason.length != 0) {
        NSMutableArray<UIView *> *queue = [receiver.subviews mutableCopy];
        while (queue.count != 0 && !shown) {
            UIView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if (view == info.detail) continue;
            [queue addObjectsFromArray:view.subviews];
            NSString *text = [view isKindOfClass:UILabel.class] ? [(UILabel *)view text]
                : [view isKindOfClass:UITextView.class] ? [(UITextView *)view text] : nil;
            if ([text containsString:YTMACEErrorReason]) shown = YES;
        }
    }
    info.detail.text = fresh && YTMACEErrorReason.length != 0 && !shown
        ? [NSString stringWithFormat:@"%@\n%@", YTMACEErrorReason, YTMACEErrorHint()] : YTMACEErrorHint();
    info.detail.hidden = NO;
    [receiver setNeedsLayout];
}

static void YTMACEErrorShowMessage(UIView *receiver, SEL selector, id message,
                                   BOOL allowRetry, BOOL showRetry, BOOL background) {
    ((void (*)(id, SEL, id, BOOL, BOOL, BOOL))OriginalErrorShowMessage)(
        receiver, selector, message, allowRetry, showRetry, background);
    YTMACEErrorAttach(receiver);
}

// Errors from the server's response ("Sign in to confirm you're not a bot"...) come through here.
static void YTMACEErrorShowReason(UIView *receiver, SEL selector, id reason, id subreason, id learnMore,
                                  id proceed, id dismiss, BOOL disableOnClick,
                                  BOOL allowRetry, BOOL showRetry, BOOL background) {
    ((void (*)(id, SEL, id, id, id, id, id, BOOL, BOOL, BOOL, BOOL))OriginalErrorShowReason)(
        receiver, selector, reason, subreason, learnMore, proceed, dismiss, disableOnClick,
        allowRetry, showRetry, background);
    YTMACEErrorAttach(receiver);
}

// Both error screens update through here too; catches any other way in.
static void YTMACEErrorUpdateState(UIView *receiver, SEL selector, BOOL allowRetry, BOOL showRetry, BOOL background) {
    ((void (*)(id, SEL, BOOL, BOOL, BOOL))OriginalErrorUpdateState)(receiver, selector, allowRetry, showRetry, background);
    YTMACEErrorAttach(receiver);
}

// The lowest visible text on the error screen, for screens without YouTube's usual labels.
static UIView *YTMACEErrorLowestText(UIView *receiver, UIView *skip) {
    UIView *lowest = nil;
    NSMutableArray<UIView *> *queue = [receiver.subviews mutableCopy];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view == skip || view.hidden || view.alpha < 0.01) continue;
        [queue addObjectsFromArray:view.subviews];
        BOOL text = [view isKindOfClass:UILabel.class] ? [(UILabel *)view text].length != 0
            : [view isKindOfClass:UITextView.class];
        if (!text) continue;
        CGRect frame = [view convertRect:view.bounds toView:receiver];
        if (lowest == nil || CGRectGetMaxY(frame) > CGRectGetMaxY([lowest convertRect:lowest.bounds toView:receiver])) lowest = view;
    }
    return lowest;
}

static void YTMACEErrorLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalErrorLayout)(receiver, selector);
    YTMACEErrorInfo *info = objc_getAssociatedObject(receiver, YTMACEErrorInfoKey);
    if (info == nil || info.detail.hidden) return;
    UIView *retry = YTMACEErrorSubview(receiver, @"errorTapToRetryLabel");
    UIView *message = YTMACEErrorSubview(receiver, @"errorPlainTextLabel");
    // Under the lowest text on the screen: retry, the message, or the reason's "Learn more" link.
    UIView *anchor = YTMACEErrorLowestText(receiver, info.detail);
    if (anchor == nil) anchor = retry != nil && !retry.hidden ? retry : message;
    if (anchor == nil) return;
    const CGFloat width = MIN(CGRectGetWidth(receiver.bounds) - 40.0, 480.0);
    const CGFloat y = CGRectGetMaxY([anchor convertRect:anchor.bounds toView:receiver]) + 4.0;
    const CGFloat room = CGRectGetHeight(receiver.bounds) - 6.0 - y;
    // When there isn't room under YouTube's text, nudge everything up.
    CGSize size = [info.detail sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    const CGFloat shift = MAX(0.0, size.height - room);
    for (UIView *view in receiver.subviews) {
        if (view == info.detail || CGRectGetHeight(view.frame) >= CGRectGetHeight(receiver.bounds) - 1.0) continue;
        view.frame = CGRectOffset(view.frame, 0.0, -shift);
    }
    info.detail.frame = CGRectMake((CGRectGetWidth(receiver.bounds) - width) / 2.0, y - shift, width, size.height);
    [receiver bringSubviewToFront:info.detail];
}

static void YTMACECallOriginalHandleError(id receiver, SEL selector, id error) {
    if (OriginalHandleError != NULL) {
        ((void (*)(id, SEL, id))OriginalHandleError)(receiver, selector, error);
    }
}

static id YTMACEFixValue(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

// currentVideoID can be nil while the player is in an error state
static NSString *YTMACEPlayerVideoID(id pvc) {
    NSArray<NSArray<NSString *> *> *paths = @[
        @[@"currentVideoID"], @[@"contentVideoID"], @[@"activeVideo", @"videoID"],
        @[@"contentPlayerResponse", @"playerData", @"videoDetails", @"videoId"],
        @[@"playerResponse", @"playerData", @"videoDetails", @"videoId"]
    ];
    for (NSArray<NSString *> *path in paths) {
        id value = pvc;
        for (NSString *name in path) value = YTMACEFixValue(value, name);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) {
            YTMACEDebugLog(@"hls", @"video id from %@", [path componentsJoinedByString:@"."]);
            return value;
        }
    }
    return nil;
}

static void YTMACEHandleError(id receiver, SEL selector, id error) {
    YTMACERememberPlaybackError(error);
    if (YTMACEPlaybackFixMode() == 2) {
        NSError *hlsError = [error isKindOfClass:NSError.class] ? error : nil;
        YTMACEDownloadLog(@"hls", @"player error domain=%@ code=%ld", hlsError.domain ?: @"-",
                          (long)hlsError.code);
        SEL parentGetter = NSSelectorFromString(@"parentViewController");
        id pvc = [receiver respondsToSelector:parentGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(receiver, parentGetter) : nil;
        NSString *videoID = YTMACEPlayerVideoID(pvc);
        const double savedTime = YTMACEPosition(pvc);
        __weak id weakReceiver = receiver;
        __weak id weakPlayer = pvc;
        const BOOL started = YTMACEHLSBeginFallback(videoID, ^(BOOL available) {
                id strongReceiver = weakReceiver;
                id strongPlayer = weakPlayer;
                BOOL switched = NO;
                if (available && strongPlayer != nil) YTMACECaptionsSnapshot(strongPlayer);
                if (available && strongPlayer != nil && YTMACEReloadPlayer(strongPlayer, @"hls fallback")) {
                    YTMACEDownloadLog(@"hls", @"fallback to vision at %.2f", savedTime);
                    switched = YES;
                } else if (available && strongReceiver != nil) {
                    YTMACESendRetryEvent(strongReceiver, @"hls fallback");
                    YTMACEDownloadLog(@"hls", @"fallback to vision at %.2f retry", savedTime);
                    switched = YES;
                }
                if (switched) {
                    // pick up where the failed stream stopped
                    if (strongPlayer != nil && savedTime > 1.0) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            YTMACESeek(weakPlayer, savedTime, @"hls fallback");
                            YTMACEScheduleCaptionRestore(weakPlayer);
                        });
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            const double now = YTMACEPosition(weakPlayer);
                            YTMACEDownloadLog(@"hls", @"fallback verify saved=%.2f now=%.2f", savedTime, now);
                            if (now >= 0 && now < savedTime - 2.0) YTMACESeek(weakPlayer, savedTime, @"hls verify");
                        });
                    }
                    return;
                }
                YTMACEDownloadLog(@"hls", @"fallback unavailable video=%@", videoID);
                if (strongReceiver != nil) YTMACECallOriginalHandleError(strongReceiver, selector, error);
            });
        if (started) return;
        YTMACECallOriginalHandleError(receiver, selector, error);
        return;
    }
    if (!YTMACEPlaybackFixEnabled()) {
        YTMACECallOriginalHandleError(receiver, selector, error);
        return;
    }

    if (gIsTimeToRetry) {
        YTMACEDownloadLog(@"fix", @"retry already in flight, passing through");
        YTMACECallOriginalHandleError(receiver, selector, error);
        return;
    }

    NSError *failure = [error isKindOfClass:NSError.class] ? (NSError *)error : nil;
    if (failure != nil) {
        YTMACEDownloadLog(@"fix", @"handleError domain=%@ code=%ld",
                          failure.domain, (long)failure.code);
    } else {
        YTMACEDownloadLog(@"fix", @"handleError non-NSError %@",
                          NSStringFromClass([error class]));
    }

    if (failure != nil &&
        [failure.domain isEqualToString:YTMACEPlaybackErrorDomain] &&
        (failure.code == 14 || failure.code == 0)) {
        gIsTimeToRetry = YES;

        SEL parentGetter = NSSelectorFromString(@"parentViewController");
        id pvc = [receiver respondsToSelector:parentGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(receiver, parentGetter)
            : nil;
        const double savedTime = gLatestTime;
        YTMACEDownloadLog(@"fix", @"intercepted code=%ld at %.2f parent=%@",
                          (long)failure.code, savedTime,
                          pvc == nil ? @"nil" : NSStringFromClass([pvc class]));

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(YTMACEStallGrace * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            const double moved = YTMACEPosition(pvc);
            if (moved > savedTime + YTMACEProgressEpsilon) {
                gIsTimeToRetry = NO;
                YTMACEDownloadLog(@"fix", @"still playing %.2f -> %.2f, no retry",
                                  savedTime, moved);
                return;
            }
            YTMACEDownloadLog(@"fix", @"stalled at %.2f, retrying", savedTime);
            YTMACECaptionsSnapshot(pvc);
            if (!YTMACEReloadPlayer(pvc, @"primary")) {
                YTMACESendRetryEvent(receiver, @"primary");
            }

            if (pvc) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             (int64_t)(0.20 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    YTMACESeek(pvc, savedTime, @"primary");

                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                 (int64_t)(0.10 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        YTMACEScheduleCaptionRestore(pvc);

                        if (!gEmergencyCheckRunning) {
                            gEmergencyCheckRunning = true;

                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                         (int64_t)(3.00 * NSEC_PER_SEC)),
                                           dispatch_get_main_queue(), ^{
                                const double currentTime = YTMACEPosition(pvc);
                                YTMACEDownloadLog(@"fix",
                                    @"verify saved=%.2f now=%.2f", savedTime,
                                    currentTime);

                                if (currentTime <= savedTime + 0.05) {
                                    YTMACEDownloadLog(@"fix", @"still stalled");
                                    if (!YTMACEReloadPlayer(pvc, @"emergency")) {
                                        YTMACESendRetryEvent(receiver, @"emergency");
                                    }
                                    YTMACESeek(pvc, savedTime, @"emergency");

                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                                 (int64_t)(0.20 * NSEC_PER_SEC)),
                                                   dispatch_get_main_queue(), ^{
                                        YTMACEScheduleCaptionRestore(pvc);
                                        gIsTimeToRetry = NO;
                                        YTMACEDownloadLog(@"fix", @"emergency done");
                                    });
                                } else {
                                    gIsTimeToRetry = NO;
                                    YTMACEDownloadLog(@"fix", @"recovered");
                                }

                                gEmergencyCheckRunning = false;
                            });
                        } else {
                            YTMACEDownloadLog(@"fix", @"emergency check busy");
                        }
                    });
                });
            } else {
                gIsTimeToRetry = NO;
                YTMACEDownloadLog(@"fix", @"no parent view controller");
            }
        });

        return;
    }

    YTMACECallOriginalHandleError(receiver, selector, error);
}

void YTMACEInstallPlaybackFixHooks(void) {
    const BOOL time = YTMACEInstallInstanceHook(
        @"YTPlayerViewController", @"currentVideoMediaTime",
        (IMP)YTMACECurrentVideoMediaTime, &OriginalCurrentVideoMediaTime);
    const BOOL seek = YTMACEInstallInstanceHook(
        @"YTPlayerViewController", @"seekToTime:",
        (IMP)YTMACESeekToTime, &OriginalSeekToTime);
    const BOOL handle = YTMACEInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"handleError:",
        (IMP)YTMACEHandleError, &OriginalHandleError);
    YTMACEInstallInstanceHook(@"YTErrorPlayerOverlayView",
        @"showErrorWithMessage:allowTapToRetry:showTapToRetryMessage:showErrorBackground:",
        (IMP)YTMACEErrorShowMessage, &OriginalErrorShowMessage);
    YTMACEInstallInstanceHook(@"YTErrorPlayerOverlayView", @"layoutSubviews",
        (IMP)YTMACEErrorLayout, &OriginalErrorLayout);
    const BOOL reason = YTMACEInstallInstanceHook(@"YTErrorPlayerOverlayView",
        @"showErrorWithReason:subreason:learnMore:proceedButton:dismissButton:disableOnClick:"
         "allowTapToRetry:showTapToRetryMessage:showErrorBackground:",
        (IMP)YTMACEErrorShowReason, &OriginalErrorShowReason);
    const BOOL update = YTMACEInstallInstanceHook(@"YTErrorPlayerOverlayView",
        @"updateStateForNewErrorWithAllowTapToRetry:showTapToRetryMessage:showErrorBackground:",
        (IMP)YTMACEErrorUpdateState, &OriginalErrorUpdateState);
    if (!reason || !update) {
        YTMACEDownloadLog(@"fix", @"error screen hooks missing reason=%d update=%d", reason, update);
    }
    YTMACEDownloadLog(@"fix", @"hooks time=%d seek=%d handle=%d enabled=%d",
                      time, seek, handle, YTMACEPlaybackFixEnabled());
}
