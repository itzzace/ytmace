#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Assets.h"
#import "../../UI/OverlayButtonHost.h"
#import "../Downloads/DownloadLog.h"

#import <AVFoundation/AVFoundation.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

static NSMutableDictionary<NSString *, NSNumber *> *YTMACEMaximumRateOriginals;

static NSString * const YTMACELastRateKey = @"YTMACE.Preference.Player.SavedRate";
static NSString * const YTMACEStartRateKey = @"YTMACE.Preference.Player.StartRate";
static NSString * const YTMACELegacyRateKey = @"YTMACE.Preference.Player.DefaultRate";
static NSString * const YTMACELegacyModeKey =
    @"YTMACE.Preference.Player.DefaultRateMode";

static NSString * const YTMACECustomRateKey = @"YTMACE.Preference.Player.CustomRate";
static NSString * const YTMACEShortsRateKey = @"YTMACE.Preference.Shorts.PlaybackRate";

static const double YTMACERateFollowApp = 0.0;
static const double YTMACERateReuseLast = -1.0;
static const double YTMACERateUseCustom = -2.0;
static const double YTMACERateFloor = 0.25;
static const double YTMACERateCeiling = 5.0;

static BOOL YTMACERateIsUsable(double rate) {
    return isfinite(rate) && rate >= YTMACERateFloor && rate <= YTMACERateCeiling;
}

static double YTMACELastPlayedRate(void) {
    double rate = [NSUserDefaults.standardUserDefaults doubleForKey:YTMACELastRateKey];
    return YTMACERateIsUsable(rate) ? rate : 0.0;
}

static NSString * const YTMACERateMigratedKey =
    @"YTMACE.Preference.Player.StartRateMigrated";

static double YTMACEConfiguredStartRate(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:YTMACERateMigratedKey]) {
        return [defaults doubleForKey:YTMACEStartRateKey];
    }
    [defaults setBool:YES forKey:YTMACERateMigratedKey];
    double migrated = YTMACERateFollowApp;
    switch ([defaults integerForKey:YTMACELegacyModeKey]) {
        case 1:
            migrated = YTMACERateReuseLast;
            break;
        case 2: {
            double legacy = [defaults doubleForKey:YTMACELegacyRateKey];
            if (YTMACERateIsUsable(legacy)) {
                [defaults setDouble:legacy forKey:YTMACECustomRateKey];
                migrated = YTMACERateUseCustom;
            }
            break;
        }
        default:
            break;
    }
    [defaults setDouble:migrated forKey:YTMACEStartRateKey];
    return migrated;
}

static double YTMACEShortsRate(void) {
    const double rate =
        [NSUserDefaults.standardUserDefaults doubleForKey:YTMACEShortsRateKey];
    return YTMACERateIsUsable(rate) ? rate : 0.0;
}

static BOOL YTMACESourceUsesShortsRate(id source) {
    return YTMACEShortsRate() > 0.0 && source != nil && YTMACEPlayerIsShorts(source);
}

double YTMACEStartPlaybackRate(void) {
    const double configured = YTMACEConfiguredStartRate();
    if (configured == YTMACERateReuseLast) {
        const double last = YTMACELastPlayedRate();
        return last > 0.0 ? last : 1.0;
    }
    if (configured == YTMACERateUseCustom) {
        const double custom =
            [NSUserDefaults.standardUserDefaults doubleForKey:YTMACECustomRateKey];
        return YTMACERateIsUsable(custom) ? custom : 1.0;
    }
    return YTMACERateIsUsable(configured) ? configured : 1.0;
}

static BOOL YTMACESpeedMenuStyle(void) {
    return [YTMACEPreferenceObject(@"YTMACE.Preference.Player.SpeedButtonStyle") integerValue] == 1;
}

static BOOL YTMACEDeliverRate(id target, NSString *name, double rate) {
    SEL selector = NSSelectorFromString(name);
    if (![target respondsToSelector:selector]) return NO;
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (signature == nil || signature.numberOfArguments != 3) return NO;

    NSInvocation *call = [NSInvocation invocationWithMethodSignature:signature];
    call.target = target;
    call.selector = selector;

    const long long scaled = llround(rate * 100.0);
    switch ([signature getArgumentTypeAtIndex:2][0]) {
        case 'd': {
            double value = rate;
            [call setArgument:&value atIndex:2];
            break;
        }
        case 'f': {
            float value = (float)rate;
            [call setArgument:&value atIndex:2];
            break;
        }
        case '@': {
            id value = @(rate);
            [call setArgument:&value atIndex:2];
            break;
        }
        case 'c': case 'C': {
            char value = (char)scaled;
            [call setArgument:&value atIndex:2];
            break;
        }
        case 's': case 'S': {
            short value = (short)scaled;
            [call setArgument:&value atIndex:2];
            break;
        }
        case 'i': case 'I': {
            int value = (int)scaled;
            [call setArgument:&value atIndex:2];
            break;
        }
        case 'l': case 'L': case 'q': case 'Q': {
            long long value = scaled;
            [call setArgument:&value atIndex:2];
            break;
        }
        default:
            return NO;
    }
    [call invoke];
    return YES;
}

static NSString *YTMACESpeedText(double rate) {
    if (fabs(rate - round(rate)) < 0.001) {
        return [NSString stringWithFormat:@"%.0fx", rate];
    }
    if (fabs(rate * 2.0 - round(rate * 2.0)) < 0.001) {
        return [NSString stringWithFormat:@"%.1fx", rate];
    }
    return [NSString stringWithFormat:@"%.2fx", rate];
}

UIImage *YTMACESpeedButtonImage(BOOL plus) {
    CGSize size = CGSizeMake(22.0, 22.0);
    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    CGContextRef context = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(context, UIColor.whiteColor.CGColor);
    CGContextSetLineWidth(context, 2.0);
    CGContextAddEllipseInRect(context, CGRectInset((CGRect){CGPointZero, size}, 1.5, 1.5));
    CGContextMoveToPoint(context, 6.5, 11.0);
    CGContextAddLineToPoint(context, 15.5, 11.0);
    if (plus) {
        CGContextMoveToPoint(context, 11.0, 6.5);
        CGContextAddLineToPoint(context, 11.0, 15.5);
    }
    CGContextStrokePath(context);
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// System buttons crossfade title changes, which made fast +/- taps feel laggy.
static void YTMACESetSpeedTitle(UIButton *button, NSString *title) {
    if (button == nil || [title isEqualToString:[button titleForState:UIControlStateNormal]]) return;
    [UIView performWithoutAnimation:^{
        [button setTitle:title forState:UIControlStateNormal];
        [button layoutIfNeeded];
    }];
    YTMACEOverlayButtonResized(button);
}

@interface YTMACESpeedCoordinator : NSObject
+ (instancetype)sharedCoordinator;
@property(nonatomic, weak) UIView *overlay;
@property(nonatomic, weak) UIButton *valueButton;
@property(nonatomic, weak) id rateSource;
@property(nonatomic, copy) NSString *primedVideo;
@property(nonatomic, assign) double observedRate;
@property(nonatomic, readonly) double currentRate;
- (void)decrease;
- (void)increase;
- (void)reset;
- (void)valueTapped:(UIButton *)sender;
- (void)valueHeld:(UILongPressGestureRecognizer *)recognizer;
- (BOOL)openSpeedMenuFrom:(UIButton *)sender;
@end

@implementation YTMACESpeedCoordinator

+ (instancetype)sharedCoordinator {
    static YTMACESpeedCoordinator *coordinator;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        coordinator = [YTMACESpeedCoordinator new];
    });
    return coordinator;
}

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _observedRate = 0.0;
        [NSNotificationCenter.defaultCenter
            addObserver:self
               selector:@selector(playbackTimeChanged:)
                   name:@"YTMACEPlaybackTimeDidChange"
                 object:nil];
        [NSNotificationCenter.defaultCenter
            addObserver:self
               selector:@selector(preferencesChanged:)
                   name:YTMACEPreferencesDidChangeNotification
                 object:nil];
    }
    return self;
}

- (double)rateFromObject:(id)object depth:(NSUInteger)depth {
    if (object == nil || depth > 2) {
        return 0.0;
    }
    for (NSString *name in @[@"playbackRate", @"currentPlaybackRate", @"rate"]) {
        SEL selector = NSSelectorFromString(name);
        NSMethodSignature *signature = [object methodSignatureForSelector:selector];
        if (![object respondsToSelector:selector] || signature == nil) {
            continue;
        }
        const char *type = signature.methodReturnType;
        double rate = 0.0;
        if (type[0] == 'd') {
            rate = ((double (*)(id, SEL))objc_msgSend)(object, selector);
        } else if (type[0] == 'f') {
            rate = ((float (*)(id, SEL))objc_msgSend)(object, selector);
        } else if (strchr("cislqCISLQ", type[0]) != NULL) {
            rate = ((NSInteger (*)(id, SEL))objc_msgSend)(object, selector);
        } else if (type[0] == '@') {
            id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
            if ([value respondsToSelector:@selector(doubleValue)]) {
                rate = [value doubleValue];
            }
        }
        if (isfinite(rate) && rate >= 0.25 && rate <= 5.0) {
            return rate;
        }
    }
    for (NSString *name in @[@"eventsDelegate", @"playbackController",
                              @"playerController", @"player"]) {
        SEL selector = NSSelectorFromString(name);
        if (![object respondsToSelector:selector]) {
            continue;
        }
        id child = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        if (child == object) {
            continue;
        }
        double rate = [self rateFromObject:child depth:depth + 1];
        if (rate >= 0.25) {
            return rate;
        }
    }
    return 0.0;
}

- (NSString *)identifierForSource:(id)source {
    NSString *resolved = nil;
    for (NSString *probe in @[@"currentVideoID", @"videoID", @"videoId"]) {
        SEL selector = NSSelectorFromString(probe);
        if (![source respondsToSelector:selector]) continue;
        id candidate = ((id (*)(id, SEL))objc_msgSend)(source, selector);
        if (![candidate isKindOfClass:NSString.class]) continue;
        if ([candidate length] == 0) continue;
        resolved = candidate;
        break;
    }
    return resolved.length != 0 ? resolved : YTMACELastVideoID();
}

- (BOOL)primeStartRateForSource:(id)source {
    NSString *identifier = [self identifierForSource:source];
    if (identifier.length == 0) return NO;
    if ([self.primedVideo isEqualToString:identifier]) return NO;
    self.primedVideo = identifier;

    const double target = YTMACESourceUsesShortsRate(source)
        ? YTMACEShortsRate() : YTMACEStartPlaybackRate();
    if (!YTMACERateIsUsable(target)) return NO;
    const double playing = [self rateFromObject:source depth:0];
    if (fabs(playing - target) < 0.01) return NO;

    [self setRate:target];
    return YES;
}

- (void)preferencesChanged:(NSNotification *)notification {
    NSString *key = notification.userInfo[@"key"];
    if (![key isEqualToString:YTMACEStartRateKey] &&
        ![key isEqualToString:YTMACELegacyRateKey] &&
        ![key isEqualToString:YTMACELegacyModeKey] &&
        ![key isEqualToString:YTMACEShortsRateKey]) {
        return;
    }
    self.primedVideo = nil;
    id source = self.rateSource;
    if ([self rateFromObject:source depth:0] >= 0.25) {
        [self primeStartRateForSource:source];
    }
}

- (void)playbackTimeChanged:(NSNotification *)notification {
    self.rateSource = notification.object;
    if ([self primeStartRateForSource:notification.object]) {
        return;
    }
    double rate = [self rateFromObject:notification.object depth:0];
    if (rate < 0.25) {
        AVPlayer *player = self.activePlayer;
        if (player.rate >= 0.25f) {
            rate = player.rate;
        }
    }
    if (rate < 0.25 || rate > 5.0) {
        return;
    }
    self.observedRate = rate;
    if (!YTMACESourceUsesShortsRate(notification.object)) {
        [NSUserDefaults.standardUserDefaults setFloat:(float)rate
                                               forKey:YTMACELastRateKey];
    }
    YTMACESetSpeedTitle(self.valueButton, YTMACESpeedText(rate));
}

- (id)eventsDelegate {
    SEL selector = NSSelectorFromString(@"eventsDelegate");
    if ([self.overlay respondsToSelector:selector]) {
        return ((id (*)(id, SEL))objc_msgSend)(self.overlay, selector);
    }
    return nil;
}

- (double)currentRate {
    if (isfinite(self.observedRate) && self.observedRate >= 0.25 &&
        self.observedRate <= 5.0) {
        return self.observedRate;
    }
    double saved = YTMACELastPlayedRate();
    return saved >= 0.25 ? saved : 1.0;
}

- (AVPlayer *)activePlayerInLayer:(CALayer *)layer {
    if ([layer isKindOfClass:AVPlayerLayer.class]) {
        AVPlayer *player = ((AVPlayerLayer *)layer).player;
        if (player != nil) {
            return player;
        }
    }
    for (CALayer *child in layer.sublayers) {
        AVPlayer *player = [self activePlayerInLayer:child];
        if (player != nil) {
            return player;
        }
    }
    return nil;
}

- (AVPlayer *)activePlayer {
    UIView *root = self.overlay;
    while (root.superview != nil) {
        root = root.superview;
    }
    return [self activePlayerInLayer:root.layer];
}

- (BOOL)applyRate:(double)rate toObject:(id)object depth:(NSUInteger)depth {
    if (object == nil || depth > 2) {
        return NO;
    }
    if (YTMACEDeliverRate(object, @"setPlaybackRate:", rate)) {
        return YES;
    }
    if (depth == 0 && YTMACEDeliverRate(object, @"setRate:", rate)) {
        return YES;
    }
    for (NSString *name in @[@"eventsDelegate", @"playbackController",
                              @"playerController"]) {
        SEL selector = NSSelectorFromString(name);
        if (![object respondsToSelector:selector]) {
            continue;
        }
        id child = ((id (*)(id, SEL))objc_msgSend)(object, selector);
        if (child == object) {
            continue;
        }
        if ([self applyRate:rate toObject:child depth:depth + 1]) {
            return YES;
        }
    }
    return NO;
}

- (void)setRate:(double)rate {
    rate = MIN(5.0, MAX(0.25, rate));
    if (![self applyRate:rate toObject:self.eventsDelegate depth:0]) {
        [self applyRate:rate toObject:self.rateSource depth:0];
    }
    if (!YTMACESourceUsesShortsRate(self.rateSource)) {
        [NSUserDefaults.standardUserDefaults setFloat:(float)rate
                                               forKey:YTMACELastRateKey];
    }
    self.observedRate = rate;
    YTMACESetSpeedTitle(self.valueButton, YTMACESpeedText(rate));
}

- (void)decrease {
    [self setRate:(ceil(self.currentRate * 4.0 - 0.001) - 1.0) / 4.0];
}

- (void)increase {
    [self setRate:(floor(self.currentRate * 4.0 + 0.001) + 1.0) / 4.0];
}

- (void)reset {
    [self setRate:1.0];
}

- (void)valueTapped:(UIButton *)sender {
    if (!YTMACESpeedMenuStyle() || ![self openSpeedMenuFrom:sender]) {
        [self reset];
    }
}

// Holding the number opens YouTube's speed menu in either style.
- (void)valueHeld:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    UIButton *button = [recognizer.view isKindOfClass:UIButton.class] ? (UIButton *)recognizer.view : nil;
    button.highlighted = NO;
    [button cancelTrackingWithEvent:nil];
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    [self openSpeedMenuFrom:button];
}

- (BOOL)openSpeedMenuFrom:(UIButton *)sender {
    SEL open = NSSelectorFromString(@"didPressVarispeed:");
    // start from the tapped button: the last laid out overlay can be another player's
    for (UIResponder *responder = sender.window != nil ? (UIResponder *)sender : self.overlay; responder != nil;
         responder = responder.nextResponder) {
        if ([responder respondsToSelector:open]) {
            ((void (*)(id, SEL, id))objc_msgSend)(responder, open, sender);
            return YES;
        }
    }
    return NO;
}

@end

double YTMACECurrentPlaybackRate(void) {
    return [YTMACESpeedCoordinator sharedCoordinator].currentRate;
}

static NSString *const YTMACEHoldSpeedKey =
    @"YTMACE.Preference.Player.HoldSpeedEnabled";
static NSString *const YTMACEHoldSpeedRateKey =
    @"YTMACE.Preference.Player.HoldSpeedRate";


static BOOL YTMACEHoldPillActive;

// Holding for speed: other player gestures (swipe to seek) stay off.
BOOL YTMACEHoldSpeedActive(void) {
    return YTMACEHoldPillActive;
}
static __weak id YTMACEHoldPillNode;
static NSDictionary *YTMACEHoldPillAttributes;
static NSString *YTMACEHoldPillOriginalText;


static id YTMACESpeedValue(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

void YTMACERouteSpeedMenuItem(id renderers, id actions, UIView *view, id responder) {
    SEL open = NSSelectorFromString(@"didPressVarispeed:");
    SEL extensionSelector = NSSelectorFromString(@"messageForFieldNumber:");
    if (![renderers isKindOfClass:NSArray.class] || ![actions isKindOfClass:NSArray.class] ||
        ![responder respondsToSelector:open]) {
        return;
    }
    NSArray *items = renderers;
    NSArray *built = actions;
    for (NSUInteger index = 0; index < items.count && index < built.count; index++) {
        id options = YTMACESpeedValue(YTMACESpeedValue(items[index], @"elementRenderer"), @"compatibilityOptions");
        if (![options respondsToSelector:extensionSelector]) continue;
        id extension = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(options, extensionSelector, 396644439);
        id identifier = YTMACESpeedValue(extension, @"menuItemIdentifier");
        if (![identifier isKindOfClass:NSString.class] ||
            ![identifier isEqualToString:@"menu_item_playback_speed"]) {
            continue;
        }
        id action = built[index];
        SEL setHandler = NSSelectorFromString(@"setHandler:");
        if (![action respondsToSelector:setHandler]) return;
        __weak id weakResponder = responder;
        __weak UIView *weakView = view;
        dispatch_block_t handler = ^{
            id target = weakResponder;
            if ([target respondsToSelector:open]) {
                ((void (*)(id, SEL, id))objc_msgSend)(target, open, weakView);
            }
        };
        ((void (*)(id, SEL, id))objc_msgSend)(action, setHandler, handler);
        @try {
            UIView *elementView = [YTMACESpeedValue(action, @"button") valueForKey:@"_elementView"];
            if ([elementView isKindOfClass:UIView.class]) elementView.userInteractionEnabled = NO;
        } @catch (__unused NSException *exception) {
        }
        return;
    }
}
