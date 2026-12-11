#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Shows the time the video will end after the duration in the player's time
// pill, like "1:53 / 16:44 • 7:42 PM". Speed changes are taken into account.

static NSString *const YTMACEEndTimeKey = @"YTMACE.Preference.Overlay.EndTimeShown";
static const void *YTMACEEndDurationAssociation = &YTMACEEndDurationAssociation;
static const void *YTMACEEndBaseTextAssociation = &YTMACEEndBaseTextAssociation;
static const void *YTMACEEndCurrentAssociation = &YTMACEEndCurrentAssociation;
static IMP OriginalSetCurrentTime;
static IMP OriginalSetDuration;

double YTMACECurrentPlaybackRate(void);

static UILabel *YTMACEEndDurationLabel(UIView *view) {
    SEL selector = NSSelectorFromString(@"durationLabel");
    if (![view respondsToSelector:selector]) return nil;
    id label = ((id (*)(id, SEL))objc_msgSend)(view, selector);
    return [label isKindOfClass:UILabel.class] ? label : nil;
}

static NSString *YTMACEEndClock(NSDate *date) {
    static NSDateFormatter *formatter;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [NSDateFormatter new];
        formatter.dateStyle = NSDateFormatterNoStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
    });
    return [formatter stringFromDate:date];
}

static void YTMACEEndSetText(UIView *view, UILabel *label, NSString *text) {
    if ([label.text isEqualToString:text]) return;
    label.text = text;
    [label sizeToFit];
    [view invalidateIntrinsicContentSize];
    [view setNeedsLayout];
    [view.superview setNeedsLayout];
}

static void YTMACEEndUpdate(UIView *view, double current) {
    UILabel *label = YTMACEEndDurationLabel(view);
    NSString *base = objc_getAssociatedObject(view, YTMACEEndBaseTextAssociation);
    if (label == nil || base == nil) return;
    double duration = [objc_getAssociatedObject(view, YTMACEEndDurationAssociation) doubleValue];
    if (!YTMACEFeatureEnabled(YTMACEEndTimeKey) || duration <= 0.0 || current > duration) {
        YTMACEEndSetText(view, label, base);
        return;
    }
    double rate = YTMACECurrentPlaybackRate();
    if (!(rate > 0.0)) rate = 1.0;
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:(duration - MAX(current, 0.0)) / rate];
    YTMACEEndSetText(view, label, [NSString stringWithFormat:@"%@ • %@", base, YTMACEEndClock(end)]);
}

static void YTMACEEndSetDuration(UIView *receiver, SEL selector, double duration, BOOL offsetFromLive) {
    if (OriginalSetDuration != NULL) {
        ((void (*)(id, SEL, double, BOOL))OriginalSetDuration)(receiver, selector, duration, offsetFromLive);
    }
    UILabel *label = YTMACEEndDurationLabel(receiver);
    // Live streams have no end.
    objc_setAssociatedObject(receiver, YTMACEEndDurationAssociation,
                             offsetFromLive ? nil : @(duration), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(receiver, YTMACEEndBaseTextAssociation,
                             label.text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    // YouTube sets the duration again on every tick, right after the time.
    NSNumber *current = objc_getAssociatedObject(receiver, YTMACEEndCurrentAssociation);
    if (current != nil) YTMACEEndUpdate(receiver, current.doubleValue);
}

static void YTMACEEndSetCurrentTime(UIView *receiver, SEL selector, double current, BOOL remaining) {
    if (OriginalSetCurrentTime != NULL) {
        ((void (*)(id, SEL, double, BOOL))OriginalSetCurrentTime)(receiver, selector, current, remaining);
    }
    objc_setAssociatedObject(receiver, YTMACEEndCurrentAssociation, @(current),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEEndUpdate(receiver, current);
}

__attribute__((constructor)) static void YTMACEInstallEndTime(void) {
    YTMACEInstallInstanceHook(@"WatchTimestampView", @"setDuration:isOffsetFromLive:",
                              (IMP)YTMACEEndSetDuration, &OriginalSetDuration);
    YTMACEInstallInstanceHook(@"WatchTimestampView", @"setCurrentTime:displaysRemaining:",
                              (IMP)YTMACEEndSetCurrentTime, &OriginalSetCurrentTime);
}
