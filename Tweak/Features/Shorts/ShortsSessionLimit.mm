#import "../../YTMACE.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../../UI/Notice.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const YTMACEShortsLimitKey = @"YTMACE.Preference.Shorts.LimitEnabled";
static NSString * const YTMACEShortsLimitCountKey = @"YTMACE.Preference.Shorts.LimitCount";

static NSMutableOrderedSet<NSString *> *YTMACEShortsSeen;
static BOOL YTMACEShortsBlocked;
static id YTMACEShortsLimitObserver;

static NSInteger YTMACEShortsLimitValue(void) {
    NSInteger value = [NSUserDefaults.standardUserDefaults
        integerForKey:YTMACEShortsLimitCountKey];
    if (value < 1) value = 20;
    return MIN(value, 500);
}

BOOL YTMACEShortsLimitReached(void) {
    return YTMACEShortsBlocked;
}

static UIViewController *YTMACEReelRootController(UIViewController *controller,
                                                  NSUInteger depth) {
    if (controller == nil || depth > 6) return nil;
    SEL active = NSSelectorFromString(@"activeReelPlaybackVideoID");
    if ([controller respondsToSelector:active]) return controller;
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *found = YTMACEReelRootController(child, depth + 1);
        if (found != nil) return found;
    }
    return YTMACEReelRootController(controller.presentedViewController, depth + 1);
}

static UIViewController *YTMACEActiveReelController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isHidden) continue;
            UIViewController *found = YTMACEReelRootController(window.rootViewController, 0);
            if (found != nil) return found;
        }
    }
    return nil;
}

static UIScrollView *YTMACEReelPager(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 8) return nil;
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:UIScrollView.class]) {
            UIScrollView *candidate = (UIScrollView *)child;
            if (CGRectGetHeight(candidate.bounds) > 200.0 &&
                candidate.contentSize.height > CGRectGetHeight(candidate.bounds)) {
                return candidate;
            }
        }
        UIScrollView *found = YTMACEReelPager(child, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void YTMACEApplyShortsBlock(UIViewController *reel) {
    UIScrollView *pager = YTMACEReelPager(reel.view, 0);
    if (pager == nil) return;
    if (!pager.scrollEnabled) return;
    pager.scrollEnabled = NO;
}

static void YTMACENoteShort(NSString *videoID, UIViewController *reel) {
    if (videoID.length == 0) return;
    if (YTMACEShortsSeen == nil) YTMACEShortsSeen = [NSMutableOrderedSet orderedSet];
    const NSUInteger before = YTMACEShortsSeen.count;
    [YTMACEShortsSeen addObject:videoID];
    if (YTMACEShortsSeen.count == before) return;

    const NSInteger limit = YTMACEShortsLimitValue();
    if ((NSInteger)YTMACEShortsSeen.count < limit) return;

    const BOOL announce = !YTMACEShortsBlocked;
    YTMACEShortsBlocked = YES;
    YTMACEApplyShortsBlock(reel);
    if (announce) {
        YTMACEShowNotice([NSString stringWithFormat:
            YTMACELocalized(@"Shorts limit reached (%ld). Restart YouTube to reset."),
            (long)limit]);
    }
}

static void YTMACEShortsLimitTick(void) {
    if (!YTMACEFeatureEnabled(YTMACEShortsLimitKey)) return;
    static NSTimeInterval last = 0.0;
    const NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (now - last < 0.4) return;
    last = now;

    UIViewController *reel = YTMACEActiveReelController();
    if (reel == nil) return;
    SEL active = NSSelectorFromString(@"activeReelPlaybackVideoID");
    id value = ((id (*)(id, SEL))objc_msgSend)(reel, active);
    if (![value isKindOfClass:NSString.class] || [value length] == 0) return;

    if (YTMACEShortsBlocked) {
        YTMACEApplyShortsBlock(reel);
        return;
    }
    YTMACENoteShort(value, reel);
}

void YTMACEInstallShortsLimitHooks(void) {
    if (YTMACEShortsLimitObserver != nil) return;
    YTMACEShortsLimitObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:@"YTMACEPlaybackTimeDidChange"
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *notification) {
                    YTMACEShortsLimitTick();
                }];
}
