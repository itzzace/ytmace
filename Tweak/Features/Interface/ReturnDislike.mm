#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>

// Shows the dislike count from the Return YouTube Dislike API next to the
// watch page dislike button.

static NSString *const YTMACEReturnDislikeKey = @"YTMACE.Preference.ActionBar.ReturnDislike";
static const void *YTMACEDislikeNumberAssociation = &YTMACEDislikeNumberAssociation;
static const void *YTMACEDislikeVideoAssociation = &YTMACEDislikeVideoAssociation;
static const void *YTMACEDislikeCountAssociation = &YTMACEDislikeCountAssociation;
static const void *YTMACEDislikeStyleAssociation = &YTMACEDislikeStyleAssociation;
static IMP OriginalRollingUpdate;
static IMP OriginalRollingPrepare;
static IMP OriginalRollingSize;
static IMP OriginalRollingLayout;
static const CGFloat YTMACEDislikeGap = 4.0;
static NSCache<NSString *, NSNumber *> *YTMACEDislikeCounts;
static NSMutableDictionary<NSString *, NSHashTable<UIView *> *> *YTMACEDislikeWaiting;

static id YTMACEDislikeGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static id YTMACEDislikeIvar(id object, const char *name) {
    for (Class cls = [object class]; cls != Nil; cls = class_getSuperclass(cls)) {
        Ivar ivar = class_getInstanceVariable(cls, name);
        if (ivar != NULL) return object_getIvar(object, ivar);
    }
    return nil;
}

// ICU's short compact format ("1.5K", "1,5 mil", "1.5万"), so the count matches
// the language of YouTube's own like count next to it.
extern "C" {
void *unum_open(int style, const uint16_t *pattern, int32_t patternLength,
                const char *locale, void *parseError, int *status);
int32_t unum_formatDouble(const void *format, double number, uint16_t *result,
                          int32_t resultLength, void *position, int *status);
}

static NSString *YTMACECompactNumber(double value) {
    static void *format;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *language = NSBundle.mainBundle.preferredLocalizations.firstObject ?: @"en";
        NSString *locale = [NSLocale canonicalLocaleIdentifierFromString:language];
        int status = 0;
        void *opened = unum_open(14 /* UNUM_DECIMAL_COMPACT_SHORT */, NULL, 0,
                                 locale.UTF8String, NULL, &status);
        if (status <= 0) format = opened;
    });
    if (format == NULL) return nil;
    uint16_t buffer[64];
    int status = 0;
    int32_t length = unum_formatDouble(format, value, buffer, 64, NULL, &status);
    if (status > 0 || length <= 0 || length > 64) return nil;
    return [NSString stringWithCharacters:buffer length:(NSUInteger)length];
}

static NSString *YTMACEDislikeText(long long count) {
    if (count < 1000) return [NSString stringWithFormat:@"%lld", count];
    // Round down like YouTube (1,565 shows as 1.5K), then let ICU write it.
    double scale = 1000.0;
    while ((double)count / scale >= 1000.0 && scale < 1e9) scale *= 1000.0;
    const double amount = (double)count / scale;
    const double rounded = amount < 10.0 ? floor(amount * 10.0) / 10.0 : floor(amount);
    NSString *compact = YTMACECompactNumber(rounded * scale);
    if (compact.length != 0) return compact;
    NSArray<NSString *> *units = @[@"K", @"M", @"B"];
    double value = (double)count;
    NSUInteger unit = 0;
    value /= 1000.0;
    while (value >= 1000.0 && unit + 1 < units.count) {
        value /= 1000.0;
        unit++;
    }
    NSString *number = value < 10.0
        ? [NSString stringWithFormat:@"%.1f", floor(value * 10.0) / 10.0]
        : [NSString stringWithFormat:@"%.0f", floor(value)];
    if ([number hasSuffix:@".0"]) number = [number substringToIndex:number.length - 2];
    return [number stringByAppendingString:units[unit]];
}

static NSString *YTMACEDislikeVideoID(UIView *view) {
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        id player = [NSStringFromClass(responder.class) isEqualToString:@"YTPlayerViewController"]
            ? responder : YTMACEDislikeGet(responder, @"playerViewController");
        id video = YTMACEDislikeGet(player, @"currentVideoID");
        if ([video isKindOfClass:NSString.class] && [video length] != 0) return video;
        if ([NSStringFromClass(responder.class) isEqualToString:@"YTReelContainerViewController"]) {
            id model = YTMACEDislikeGet(responder, @"model");
            for (NSString *name in @[@"videoId", @"videoID", @"onesieVideoID", @"contentVideoID"]) {
                id value = YTMACEDislikeGet(model, name);
                if ([value isKindOfClass:NSString.class] && [value length] == 11) return value;
            }
        }
    }
    return nil;
}

static id YTMACEFindRollingNumber(id node, int depth) {
    if (node == nil || depth > 6) return nil;
    if ([NSStringFromClass([node class]) isEqualToString:@"YTRollingNumberNode"]) return node;
    for (id child in YTMACEDislikeGet(node, @"yogaChildren")) {
        id found = YTMACEFindRollingNumber(child, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static id YTMACEDislikeLikeNumber(UIView *dislikeView) {
    // YouTube Music: the like half has no id; take the count node from a sibling.
    if ([NSBundle.mainBundle.bundleIdentifier hasPrefix:@"com.google.ios.youtubemusic"]) {
        for (UIView *sibling in dislikeView.superview.subviews) {
            if (sibling == dislikeView) continue;
            id found = YTMACEFindRollingNumber(YTMACEDislikeGet(sibling, @"keepalive_node"), 0);
            if (found != nil) return found;
        }
        static int logged;
        if (logged++ < 2) {
            NSMutableString *tree = [NSMutableString string];
            for (UIView *sibling in dislikeView.superview.subviews) {
                id node = YTMACEDislikeGet(sibling, @"keepalive_node");
                [tree appendFormat:@" [%@ label=%@ node=%@:", NSStringFromClass(sibling.class), sibling.accessibilityLabel,
                    NSStringFromClass([node class])];
                for (id child in YTMACEDislikeGet(node, @"yogaChildren")) {
                    [tree appendFormat:@" %@(", NSStringFromClass([child class])];
                    for (id g in YTMACEDislikeGet(child, @"yogaChildren")) [tree appendFormat:@"%@ ", NSStringFromClass([g class])];
                    [tree appendString:@")"];
                }
                [tree appendString:@"]"];
            }
            YTMACEDebugLog(@"ryd", @"music like tree%@ superview=%@", tree, NSStringFromClass(dislikeView.superview.class));
        }
    }
    for (UIView *sibling in dislikeView.superview.subviews) {
        if (![sibling.accessibilityIdentifier isEqualToString:@"id.video.like.button"]) continue;
        id likeNode = YTMACEDislikeGet(sibling, @"keepalive_node");
        for (id child in YTMACEDislikeGet(likeNode, @"yogaChildren")) {
            if ([NSStringFromClass([child class]) isEqualToString:@"YTRollingNumberNode"]) return child;
        }
    }
    return nil;
}

static void YTMACEDislikeRelayout(id node) {
    for (id current = node; current != nil; current = YTMACEDislikeGet(current, @"supernode")) {
        SEL invalidate = NSSelectorFromString(@"invalidateCalculatedLayout");
        if ([current respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(current, invalidate);
        SEL needs = NSSelectorFromString(@"setNeedsLayout");
        if ([current respondsToSelector:needs]) ((void (*)(id, SEL))objc_msgSend)(current, needs);
    }
}


// Puts our count on one of our number nodes; YouTube's own nodes are untouched.
static BOOL YTMACEDislikeApplyCount(id number) {
    NSNumber *count = objc_getAssociatedObject(number, YTMACEDislikeCountAssociation);
    if (count == nil) return NO;
    UIView *rolling = YTMACEDislikeGet(number, @"rollingNumberView");
    // Match the like count's font and color as they are now; on a video that
    // is already disliked they aren't set yet the first time we get here.
    id likeNumber = [objc_getAssociatedObject(number, YTMACEDislikeStyleAssociation) anyObject];
    UIView *likeRolling = YTMACEDislikeGet(likeNumber, @"rollingNumberView");
    NSMutableDictionary *style = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"font", @"fontAttributes", @"color"]) {
        id value = YTMACEDislikeGet(likeRolling, key);
        if (value != nil) style[key] = value;
    }
    if (style[@"font"] == nil) return YES;
    SEL set = NSSelectorFromString(@"setUpdatedCount:updatedCountNumber:font:fontAttributes:color:skipAnimation:");
    if (rolling == nil || ![rolling respondsToSelector:set]) return YES;
    NSString *text = YTMACEDislikeText(count.longLongValue);
    if ([YTMACEDislikeGet(rolling, @"updatedCount") isEqual:text]) return YES;
    ((void (*)(id, SEL, id, id, id, id, id, BOOL))objc_msgSend)(
        rolling, set, text, count, style[@"font"], style[@"fontAttributes"], style[@"color"], YES);
    return YES;
}

// The likes counter in the line under the title: our dislikes follow its own
// text ("15K likes  230 dislikes"), set again after each update from YouTube.
static const void *YTMACEMetaLikesVideoAssociation = &YTMACEMetaLikesVideoAssociation;

static BOOL YTMACEMetaLikesApply(id number) {
    NSString *videoID = objc_getAssociatedObject(number, YTMACEMetaLikesVideoAssociation);
    if (videoID == nil) return NO;
    NSNumber *count = [YTMACEDislikeCounts objectForKey:videoID];
    UIView *rolling = YTMACEDislikeGet(number, @"rollingNumberView");
    NSString *current = YTMACEDislikeGet(rolling, @"updatedCount");
    SEL set = NSSelectorFromString(@"setUpdatedCount:updatedCountNumber:font:fontAttributes:color:skipAnimation:");
    if (count == nil || !YTMACEFeatureEnabled(YTMACEReturnDislikeKey) || ![current isKindOfClass:NSString.class] ||
        ![rolling respondsToSelector:set]) {
        return NO;
    }
    NSString *suffix = [NSString stringWithFormat:@"  %@", [NSString stringWithFormat:YTMACELocalized(@"%@ dislikes"),
                                                             YTMACEDislikeText(count.longLongValue)]];
    if ([current hasSuffix:suffix]) return YES;
    NSRange old = [current rangeOfString:@"  " options:NSBackwardsSearch];
    if (old.location != NSNotFound && old.location > 0) current = [current substringToIndex:old.location];
    ((void (*)(id, SEL, id, id, id, id, id, BOOL))objc_msgSend)(rolling, set, [current stringByAppendingString:suffix],
        YTMACEDislikeGet(rolling, @"updatedCountNumber"), YTMACEDislikeGet(rolling, @"font"),
        YTMACEDislikeGet(rolling, @"fontAttributes"), YTMACEDislikeGet(rolling, @"color"), YES);
    return YES;
}

// On our node YouTube's update would put the like count back and fight with
// ours, leaving half-rolled digits, so only ours is applied there.
// Description panel ("more"): a Dislikes column after Likes in the stats row
// (number over label, three equal columns). Found by layout, not by text, so
// it works in every language. An empty node holds the space in YouTube's
// layout and our view sits over it, since the row drops subnodes it didn't make.
static NSString *YTMACECurrentWatchVideo;
static NSHashTable<UIView *> *YTMACEStatViews;
static const void *YTMACEStatNodeAssociation = &YTMACEStatNodeAssociation;
static const void *YTMACEStatViewAssociation = &YTMACEStatViewAssociation;
static const void *YTMACEStatVideoAssociation = &YTMACEStatVideoAssociation;
static const NSInteger YTMACEStatValueTag = 0x52595356;
static const NSInteger YTMACEStatLabelTag = 0x5259534c;

static CGSize YTMACEStatSize(id receiver, __unused SEL selector, __unused CGSize constrained) {
    NSValue *size = objc_getAssociatedObject(receiver, YTMACEStatNodeAssociation);
    return size ? size.CGSizeValue : CGSizeMake(60, 38);
}

static Class YTMACEStatNodeClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class base = NSClassFromString(@"ASDisplayNode");
        if (base == Nil) return;
        cls = objc_allocateClassPair(base, "YTMACEDislikeStatNode", 0);
        if (cls == Nil) { cls = NSClassFromString(@"YTMACEDislikeStatNode"); return; }
        class_addMethod(cls, NSSelectorFromString(@"calculateSizeThatFits:"),
                        (IMP)YTMACEStatSize, "{CGSize=dd}32@0:8{CGSize=dd}16");
        objc_registerClassPair(cls);
    });
    return cls;
}

static CGRect YTMACENodeFrame(id node) {
    return node ? ((CGRect (*)(id, SEL))objc_msgSend)(node, @selector(frame)) : CGRectZero;
}

static const void *YTMACEStatFullAssociation = &YTMACEStatFullAssociation;

static void YTMACEStatSetCount(UIView *view) {
    NSNumber *count = [YTMACEDislikeCounts objectForKey:objc_getAssociatedObject(view, YTMACEStatVideoAssociation) ?: @""];
    UILabel *value = [view viewWithTag:YTMACEStatValueTag];
    if (count == nil) {
        value.text = @"-";
    } else if ([objc_getAssociatedObject(view, YTMACEStatFullAssociation) boolValue]) {
        // Likes are written out in full (105,735), so match that.
        value.text = [NSNumberFormatter localizedStringFromNumber:count numberStyle:NSNumberFormatterDecimalStyle];
    } else {
        value.text = YTMACEDislikeText(count.longLongValue);
    }
}

// Puts our view over the space the empty node holds, lined up with Likes.
static void YTMACEStatPlace(id row, id stat, id holder, id labelNode) {
    UIView *view = objc_getAssociatedObject(row, YTMACEStatViewAssociation);
    id node = objc_getAssociatedObject(row, YTMACEStatNodeAssociation);
    UIView *rowView = YTMACEDislikeIvar(row, "_view");
    if (view == nil || node == nil || rowView == nil) return;
    if (view.superview != rowView) [rowView addSubview:view];
    CGRect slot = YTMACENodeFrame(node);
    CGRect statFrame = YTMACENodeFrame(stat);
    if (slot.size.width <= 0) return;
    view.frame = CGRectMake(slot.origin.x, statFrame.origin.y, slot.size.width, statFrame.size.height);
    UILabel *value = [view viewWithTag:YTMACEStatValueTag];
    UILabel *label = [view viewWithTag:YTMACEStatLabelTag];
    CGRect holderFrame = YTMACENodeFrame(holder);
    CGRect labelFrame = YTMACENodeFrame(labelNode);
    value.frame = CGRectMake(0, holderFrame.origin.y, slot.size.width, holderFrame.size.height);
    label.frame = CGRectMake(0, labelFrame.origin.y, slot.size.width, labelFrame.size.height);
}

// The likes stat: a column whose first child holds this number and whose
// second is the label, first of a row of three or more such columns.
static void YTMACEDislikeFetch(NSString *videoID);
static NSString *const YTMACEShortsDislikeKey = @"YTMACE.Preference.Shorts.DislikeCount";

static const void *YTMACEShortsViewVideoAssociation = &YTMACEShortsViewVideoAssociation;
static NSHashTable<UIView *> *YTMACEShortsDislikeViews;

// The Short on screen: the one whose dislike button is nearest the middle.
static NSString *YTMACEVisibleShortVideo(void) {
    NSString *best = nil;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (UIView *view in YTMACEShortsDislikeViews.allObjects) {
        UIWindow *window = view.window;
        if (window == nil || view.hidden) continue;
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (!CGRectIntersectsRect(frame, window.bounds)) continue;
        CGFloat distance = fabs(CGRectGetMidY(frame) - CGRectGetMidY(window.bounds));
        NSString *videoID = objc_getAssociatedObject(view, YTMACEShortsViewVideoAssociation);
        if (videoID.length != 0 && distance < bestDistance) {
            bestDistance = distance;
            best = videoID;
        }
    }
    return best;
}

// The same stats row is in a Short's description. A regular video's
// description panel sits in the watch page; a Short's sits at app level, so
// it belongs to the Short on screen, not the last watched video. A Short's
// row follows the Shorts setting.
static NSString *YTMACEStatVideo(id number) {
    UIView *view = YTMACEDislikeGet(number, @"view");
    BOOL panel = NO;
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        NSString *name = NSStringFromClass(responder.class);
        if ([name hasPrefix:@"YTEngagementPanel"]) panel = YES;
        if ([name isEqualToString:@"YTWatchViewController"]) break;
        if (panel && [name isEqualToString:@"YTAppViewControllerImpl"]) {
            return YTMACEFeatureEnabled(YTMACEShortsDislikeKey) ? YTMACEVisibleShortVideo() : nil;
        }
    }
    if (!YTMACEFeatureEnabled(YTMACEReturnDislikeKey)) return nil;
    return (view != nil ? YTMACEDislikeVideoID(view) : nil) ?: YTMACECurrentWatchVideo;
}

static void YTMACEStatConsider(id number) {
    NSString *videoID = YTMACEStatVideo(number);
    if (videoID.length == 0) return;
    id holder = YTMACEDislikeGet(number, @"supernode");
    id stat = YTMACEDislikeGet(holder, @"supernode");
    id row = YTMACEDislikeGet(stat, @"supernode");
    NSArray *statKids = YTMACEDislikeGet(stat, @"yogaChildren");
    NSArray *rowKids = YTMACEDislikeGet(row, @"yogaChildren");
    if (statKids.count != 2 || statKids[0] != holder || rowKids.count < 3 || rowKids.firstObject != stat) return;
    id labelNode = statKids[1];
    if (![NSStringFromClass([labelNode class]) isEqualToString:@"ELMTextNode"]) return;
    if (objc_getAssociatedObject(row, YTMACEStatNodeAssociation) != nil) {
        YTMACEStatPlace(row, stat, holder, labelNode);
        return;
    }
    for (id other in rowKids) {
        if (other == stat) continue;
        NSArray *kids = YTMACEDislikeGet(other, @"yogaChildren");
        if (kids.count != 2 || ![NSStringFromClass([kids[1] class]) isEqualToString:@"ELMTextNode"]) return;
    }

    // The digits are labels inside the number's view; copy the first one's style.
    UILabel *digit = nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray array];
    UIView *numberView = YTMACEDislikeGet(number, @"rollingNumberView");
    if (numberView != nil) [queue addObject:numberView];
    while (queue.count != 0 && digit == nil) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:UILabel.class]) digit = (UILabel *)view;
        [queue addObjectsFromArray:view.subviews];
    }
    NSAttributedString *likesLabel = YTMACEDislikeGet(labelNode, @"attributedText");
    if (digit.font == nil || ![likesLabel isKindOfClass:NSAttributedString.class] || likesLabel.length == 0) return;

    UIView *view = [UIView new];
    view.userInteractionEnabled = NO;
    UILabel *value = [UILabel new];
    value.tag = YTMACEStatValueTag;
    value.font = digit.font;
    value.textColor = digit.textColor ?: UIColor.labelColor;
    value.textAlignment = NSTextAlignmentCenter;
    UILabel *label = [UILabel new];
    label.tag = YTMACEStatLabelTag;
    NSMutableDictionary *labelAttributes = [[likesLabel attributesAtIndex:0 effectiveRange:NULL] mutableCopy];
    [labelAttributes removeObjectForKey:NSParagraphStyleAttributeName];
    [labelAttributes removeObjectForKey:NSBaselineOffsetAttributeName];
    label.attributedText = [[NSAttributedString alloc] initWithString:YTMACELocalized(@"Dislikes")
                                                           attributes:labelAttributes];
    label.textAlignment = NSTextAlignmentCenter;
    [view addSubview:value];
    [view addSubview:label];
    objc_setAssociatedObject(view, YTMACEStatVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if ([YTMACEDislikeCounts objectForKey:videoID] == nil && YTMACEDislikeWaiting != nil) {
        BOOL first;
        @synchronized (YTMACEDislikeWaiting) {
            first = YTMACEDislikeWaiting[videoID] == nil;
            if (first) YTMACEDislikeWaiting[videoID] = [NSHashTable weakObjectsHashTable];
        }
        if (first) YTMACEDislikeFetch(videoID);
    }
    id likesText = YTMACEDislikeGet(numberView, @"updatedCount");
    BOOL full = [likesText isKindOfClass:NSString.class] && [likesText length] != 0 &&
        [likesText rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound;
    objc_setAssociatedObject(view, YTMACEStatFullAssociation, @(full), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (YTMACEStatViews == nil) YTMACEStatViews = [NSHashTable weakObjectsHashTable];
    [YTMACEStatViews addObject:view];
    YTMACEStatSetCount(view);

    id node = [YTMACEStatNodeClass() new];
    if (node == nil) return;
    CGRect statFrame = YTMACENodeFrame(stat);
    CGFloat width = ceil(MAX([value sizeThatFits:CGSizeZero].width, [label sizeThatFits:CGSizeZero].width));
    objc_setAssociatedObject(node, YTMACEStatNodeAssociation,
        [NSValue valueWithCGSize:CGSizeMake(MAX(width, 40.0), statFrame.size.height > 0 ? statFrame.size.height : 38.0)],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL))objc_msgSend)(node, NSSelectorFromString(@"enableYoga"));
    // Same flex as the likes column, so the row stays evenly spaced.
    id style = YTMACEDislikeGet(node, @"style");
    id statStyle = YTMACEDislikeGet(stat, @"style");
    SEL grow = NSSelectorFromString(@"flexGrow"), shrink = NSSelectorFromString(@"flexShrink");
    if ([statStyle respondsToSelector:grow] && [style respondsToSelector:NSSelectorFromString(@"setFlexGrow:")]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(style, NSSelectorFromString(@"setFlexGrow:"),
            ((CGFloat (*)(id, SEL))objc_msgSend)(statStyle, grow));
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(style, NSSelectorFromString(@"setFlexShrink:"),
            ((CGFloat (*)(id, SEL))objc_msgSend)(statStyle, shrink));
    }
    @try {
        ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(row, NSSelectorFromString(@"insertYogaChild:atIndex:"), node, 1);
    } @catch (NSException *exception) {
        YTMACEDebugLog(@"ryd", @"stat insert threw %@", exception.reason);
        return;
    }
    objc_setAssociatedObject(row, YTMACEStatNodeAssociation, node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(row, YTMACEStatViewAssociation, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEDislikeRelayout(row);
    YTMACEDebugLog(@"ryd", @"stat column added for %@ (watch video %@)", videoID, YTMACECurrentWatchVideo);
}

static void YTMACERollingUpdate(id receiver, SEL selector) {
    if (YTMACEDislikeApplyCount(receiver)) return;
    if (OriginalRollingUpdate != NULL) ((void (*)(id, SEL))OriginalRollingUpdate)(receiver, selector);
    if (YTMACEMetaLikesApply(receiver)) YTMACEDislikeRelayout(receiver);
}

static void YTMACERollingPrepare(id receiver, SEL selector) {
    if (OriginalRollingPrepare != NULL) ((void (*)(id, SEL))OriginalRollingPrepare)(receiver, selector);
    YTMACEDislikeApplyCount(receiver);
    YTMACEMetaLikesApply(receiver);
}

static CGSize YTMACERollingSize(id receiver, SEL selector, CGSize constrained) {
    CGSize size = OriginalRollingSize != NULL
        ? ((CGSize (*)(id, SEL, CGSize))OriginalRollingSize)(receiver, selector, constrained) : CGSizeZero;
    if (YTMACEMetaLikesApply(receiver)) {
        UIView *likes = YTMACEDislikeGet(receiver, @"rollingNumberView");
        CGSize fit = [likes sizeThatFits:constrained];
        return CGSizeMake(MAX(size.width, ceil(fit.width)), MAX(size.height, ceil(fit.height)));
    }
    if (!YTMACEDislikeApplyCount(receiver)) return size;
    UIView *rolling = YTMACEDislikeGet(receiver, @"rollingNumberView");
    if (rolling == nil) return size;
    CGSize fit = [rolling sizeThatFits:constrained];
    return CGSizeMake(ceil(fit.width) + YTMACEDislikeGap, MAX(size.height, ceil(fit.height)));
}

// Same gap between the icon and the number as the like side.
static void YTMACERollingLayout(id receiver, SEL selector) {
    if (OriginalRollingLayout != NULL) ((void (*)(id, SEL))OriginalRollingLayout)(receiver, selector);
    if (objc_getAssociatedObject(receiver, YTMACEDislikeCountAssociation) == nil) {
        __weak id weakNumber = receiver;
        dispatch_async(dispatch_get_main_queue(), ^{ YTMACEStatConsider(weakNumber); });
        return;
    }
    UIView *rolling = YTMACEDislikeGet(receiver, @"rollingNumberView");
    UIView *host = YTMACEDislikeGet(receiver, @"view");
    if (rolling == nil || host == nil) return;
    CGRect frame = rolling.frame;
    frame.origin.x = YTMACEDislikeGap;
    frame.size.width = MAX(0.0, host.bounds.size.width - YTMACEDislikeGap);
    frame.origin.y = round((host.bounds.size.height - frame.size.height) / 2.0);
    rolling.frame = frame;
    rolling.userInteractionEnabled = NO;
}

static NSHashTable<UIView *> *YTMACEWatchDislikeViews;

// iPhone watch layout: the like count isn't on the button but in the line
// under the title ("1.4M likes  149M views  8y ago"), so the dislike count
// goes in that line after the likes.
static const void *YTMACEMetaVideoAssociation = &YTMACEMetaVideoAssociation;
static const void *YTMACEMetaOriginalAssociation = &YTMACEMetaOriginalAssociation;
static const void *YTMACEMetaViewsAssociation = &YTMACEMetaViewsAssociation;

static NSString *const YTMACEMetaGap = @"  ";

// The likes part is the first one with a number that isn't the @handle.
static NSInteger YTMACEMetaLikesIndex(NSArray<NSString *> *parts) {
    for (NSUInteger index = 0; index + 2 < parts.count; index++) {
        NSString *part = parts[index];
        if ([part hasPrefix:@"@"]) continue;
        if ([part rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound) return index;
        return -1;
    }
    return -1;
}

static void YTMACEMetaForget(id node) {
    objc_setAssociatedObject(node, YTMACEMetaVideoAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(node, YTMACEMetaOriginalAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(node, YTMACEMetaViewsAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Called from the ELMTextNode setAttributedText: hook for every text node.
NSAttributedString *YTMACEDislikeMetaText(id node, NSAttributedString *value) {
    NSString *videoID = objc_getAssociatedObject(node, YTMACEMetaVideoAssociation);
    if (videoID == nil || ![value isKindOfClass:NSAttributedString.class] || value.length == 0) return value;
    NSArray<NSString *> *parts = [value.string componentsSeparatedByString:YTMACEMetaGap];
    const NSInteger likes = YTMACEMetaLikesIndex(parts);
    // A different views count means the node now shows another video.
    if (likes < 0 || ![parts[likes + 1] isEqualToString:objc_getAssociatedObject(node, YTMACEMetaViewsAssociation)]) {
        YTMACEMetaForget(node);
        return value;
    }
    objc_setAssociatedObject(node, YTMACEMetaOriginalAssociation, value, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSNumber *count = [YTMACEDislikeCounts objectForKey:videoID];
    if (count == nil || !YTMACEFeatureEnabled(YTMACEReturnDislikeKey)) return value;
    NSString *label = [NSString stringWithFormat:YTMACELocalized(@"%@ dislikes"),
                       YTMACEDislikeText(count.longLongValue)];
    NSDictionary *attributes = [value attributesAtIndex:0 effectiveRange:NULL];
    NSMutableAttributedString *text = [value mutableCopy];
    [text insertAttributedString:[[NSAttributedString alloc]
        initWithString:[YTMACEMetaGap stringByAppendingString:label] attributes:attributes]
                         atIndex:NSMaxRange([value.string rangeOfString:parts[likes]
                                                 options:0
                                                   range:NSMakeRange(0, value.length)])];
    return text;
}

// Newer videos show likes and views as live counters before the rest of the
// line ("  14h ago  more"); the likes counter is the first of the two.
static id YTMACEMetaLikesCounter(UIView *textView) {
    UIView *line = textView.superview.superview;
    NSMutableArray *counters = [NSMutableArray array];
    NSMutableArray<UIView *> *walk = line != nil ? [NSMutableArray arrayWithObject:line] : [NSMutableArray array];
    for (NSUInteger visited = 0; walk.count != 0 && visited < 40; visited++) {
        UIView *each = walk.firstObject;
        [walk removeObjectAtIndex:0];
        id node = YTMACEDislikeGet(each, @"keepalive_node");
        if ([NSStringFromClass([node class]) isEqualToString:@"YTRollingNumberNode"]) {
            [counters addObject:@[@([each convertPoint:CGPointZero toView:line].x), node]];
        }
        [walk addObjectsFromArray:each.subviews];
    }
    if (counters.count < 2) return nil;
    [counters sortUsingComparator:^NSComparisonResult(NSArray *one, NSArray *two) { return [one[0] compare:two[0]]; }];
    return counters.firstObject[1];
}

static void YTMACEDislikeMetaShow(UIView *dislikeView, NSString *videoID) {
    UIView *list = dislikeView.superview;
    while (list != nil && ![list isKindOfClass:UICollectionView.class]) list = list.superview;
    if (list == nil) {
        YTMACEDebugLog(@"ryd", @"meta no list");
        return;
    }
    const CGFloat barY = [dislikeView convertPoint:CGPointZero toView:list].y;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:list];
    NSUInteger visited = 0;
    while (stack.count != 0 && visited++ < 4000) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        id node = YTMACEDislikeGet(view, @"keepalive_node");
        if ([NSStringFromClass([node class]) isEqualToString:@"ELMTextNode"] &&
            [view convertPoint:CGPointZero toView:list].y < barY) {
            NSAttributedString *current = objc_getAssociatedObject(node, YTMACEMetaOriginalAssociation)
                ?: YTMACEDislikeGet(node, @"attributedText");
            NSArray<NSString *> *parts = [current isKindOfClass:NSAttributedString.class]
                ? [current.string componentsSeparatedByString:YTMACEMetaGap] : nil;
            const NSInteger likes = YTMACEMetaLikesIndex(parts);
            id likesCounter = likes < 0 && [current.string hasPrefix:YTMACEMetaGap] ? YTMACEMetaLikesCounter(view) : nil;
            if (likesCounter != nil) {
                objc_setAssociatedObject(likesCounter, YTMACEMetaLikesVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
                YTMACEMetaLikesApply(likesCounter);
                YTMACEDislikeRelayout(likesCounter);
                YTMACEDebugLog(@"ryd", @"meta likes counter set for %@", videoID);
                return;
            }
            if (likes >= 0) {
                objc_setAssociatedObject(node, YTMACEMetaVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
                objc_setAssociatedObject(node, YTMACEMetaViewsAssociation, parts[likes + 1], OBJC_ASSOCIATION_COPY_NONATOMIC);
                SEL set = NSSelectorFromString(@"setAttributedText:");
                if ([node respondsToSelector:set]) ((void (*)(id, SEL, id))objc_msgSend)(node, set, current);
                YTMACEDebugLog(@"ryd", @"meta line set for %@", videoID);
                return;
            }
        }
        for (UIView *sub in view.subviews) [stack addObject:sub];
    }
    YTMACEDebugLog(@"ryd", @"meta line not found");
}

// YouTube Music: the like count is a plain text node, so the dislike count is
// a text node styled like it, added to the dislike half's layout.
typedef struct { NSInteger unit; CGFloat value; } YTMACERYDDimension;
typedef struct { YTMACERYDDimension top, left, bottom, right; } YTMACERYDInsets;
static const void *YTMACEMusicDislikeTextAssociation = &YTMACEMusicDislikeTextAssociation;

static id YTMACEFindTextNode(id node, int depth) {
    if (node == nil || depth > 6) return nil;
    if ([NSStringFromClass([node class]) containsString:@"TextNode"] &&
        [node respondsToSelector:@selector(attributedText)]) return node;
    for (id child in YTMACEDislikeGet(node, @"yogaChildren")) {
        id found = YTMACEFindTextNode(child, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

__attribute__((unused)) static BOOL YTMACEMusicDislikeTextShow(UIView *dislikeView, NSNumber *count) {
    id dislikeNode = YTMACEDislikeGet(dislikeView, @"keepalive_node");
    id likeText = nil;
    for (UIView *sibling in dislikeView.superview.subviews) {
        if (sibling == dislikeView) continue;
        likeText = YTMACEFindTextNode(YTMACEDislikeGet(sibling, @"keepalive_node"), 0);
        if (likeText != nil) break;
    }
    if (dislikeNode == nil || likeText == nil) {
        YTMACEDebugLog(@"ryd", @"music text missing node=%d like=%d", dislikeNode != nil, likeText != nil);
        return NO;
    }
    NSAttributedString *likeString = ((id (*)(id, SEL))objc_msgSend)(likeText, @selector(attributedText));
    YTMACEDebugLog(@"ryd", @"music like text class=%@ string=%@ value=%@ formatted=%@", NSStringFromClass([likeText class]),
                   NSStringFromClass([likeString class]), [likeString description], YTMACEDislikeText(count.longLongValue));
    if (![likeString isKindOfClass:NSAttributedString.class] || likeString.length == 0) return NO;
    NSMutableAttributedString *text = [likeString mutableCopy];
    [text replaceCharactersInRange:NSMakeRange(0, text.length) withString:YTMACEDislikeText(count.longLongValue)];
    id node = objc_getAssociatedObject(dislikeNode, YTMACEMusicDislikeTextAssociation);
    if (node == nil) {
        Class textClass = NSClassFromString(@"ASTextNode");
        if (textClass == Nil) return NO;
        node = [textClass new];
        SEL enable = NSSelectorFromString(@"enableYoga");
        if ([node respondsToSelector:enable]) ((void (*)(id, SEL))objc_msgSend)(node, enable);
        // Same spacing as the like count has from its icon.
        id likeStyle = YTMACEDislikeGet(likeText, @"style");
        id style = YTMACEDislikeGet(node, @"style");
        SEL marginGetter = NSSelectorFromString(@"margin");
        SEL marginSetter = NSSelectorFromString(@"setMargin:");
        if ([likeStyle respondsToSelector:marginGetter] && [style respondsToSelector:marginSetter]) {
            YTMACERYDInsets margin = ((YTMACERYDInsets (*)(id, SEL))objc_msgSend)(likeStyle, marginGetter);
            ((void (*)(id, SEL, YTMACERYDInsets))objc_msgSend)(style, marginSetter, margin);
        }
        SEL add = NSSelectorFromString(@"addYogaChild:");
        @try {
            if ([dislikeNode respondsToSelector:add]) ((void (*)(id, SEL, id))objc_msgSend)(dislikeNode, add, node);
        } @catch (NSException *exception) {
            YTMACEDebugLog(@"ryd", @"music add threw %@", exception.reason);
            return NO;
        }
        objc_setAssociatedObject(dislikeNode, YTMACEMusicDislikeTextAssociation, node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIView *view = YTMACEDislikeGet(node, @"view");
        view.userInteractionEnabled = NO;
        if (view != nil && view.superview == nil) [dislikeView addSubview:view];
    }
    ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setAttributedText:), text);
    YTMACEDislikeRelayout(node);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *view = YTMACEDislikeGet(node, @"view");
        YTMACEDebugLog(@"ryd", @"music show %@ nodeFrame=%@ superview=%@ dislikeFrame=%@ children=%lu",
                       [[node attributedText] string], NSStringFromCGRect(view.frame), NSStringFromClass(view.superview.class),
                       NSStringFromCGRect(dislikeView.frame), (unsigned long)[YTMACEDislikeGet(dislikeNode, @"yogaChildren") count]);
    });
    return YES;
}

static void YTMACEDislikeShow(UIView *dislikeView, NSNumber *count) {
    if ([NSBundle.mainBundle.bundleIdentifier hasPrefix:@"com.google.ios.youtubemusic"]) return;
    if (YTMACEWatchDislikeViews == nil) YTMACEWatchDislikeViews = [NSHashTable weakObjectsHashTable];
    [YTMACEWatchDislikeViews addObject:dislikeView];
    id dislikeNode = YTMACEDislikeGet(dislikeView, @"keepalive_node");
    id likeNumber = YTMACEDislikeLikeNumber(dislikeView);
    if (dislikeNode == nil || likeNumber == nil) {
        if (dislikeNode != nil && likeNumber == nil) {
            YTMACEDislikeMetaShow(dislikeView, objc_getAssociatedObject(dislikeView, YTMACEDislikeVideoAssociation));
            return;
        }
        YTMACEDebugLog(@"ryd", @"show missing node=%d like=%d", dislikeNode != nil, likeNumber != nil);
        return;
    }
    id number = objc_getAssociatedObject(dislikeNode, YTMACEDislikeNumberAssociation);
    if (number == nil) {
        id element = YTMACEDislikeGet(likeNumber, @"element");
        id context = YTMACEDislikeIvar(likeNumber, "_context");
        Class numberClass = NSClassFromString(@"YTRollingNumberNode");
        SEL init = NSSelectorFromString(@"initWithElement:context:");
        if (element == nil || numberClass == Nil) {
            YTMACEDebugLog(@"ryd", @"no element=%d context=%d", element != nil, context != nil);
            return;
        }
        @try {
            number = ((id (*)(id, SEL, id, id))objc_msgSend)([numberClass alloc], init, element, context);
        } @catch (__unused NSException *exception) {
            return;
        }
        if (number == nil) return;
        objc_setAssociatedObject(dislikeNode, YTMACEDislikeNumberAssociation, number,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // A node made outside YouTube's build has no yoga node until this.
        SEL enable = NSSelectorFromString(@"enableYoga");
        if ([number respondsToSelector:enable]) ((void (*)(id, SEL))objc_msgSend)(number, enable);
        SEL add = NSSelectorFromString(@"addYogaChild:");
        @try {
            if ([dislikeNode respondsToSelector:add]) ((void (*)(id, SEL, id))objc_msgSend)(dislikeNode, add, number);
        } @catch (NSException *exception) {
            YTMACEDebugLog(@"ryd", @"add threw %@ %@", exception.name, exception.reason);
            objc_setAssociatedObject(dislikeNode, YTMACEDislikeNumberAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        // Taps on the number go to the dislike button, like on the like side.
        SEL interaction = @selector(setUserInteractionEnabled:);
        if ([number respondsToSelector:interaction]) ((void (*)(id, SEL, BOOL))objc_msgSend)(number, interaction, NO);
        UIView *numberView = YTMACEDislikeGet(number, @"view");
        numberView.userInteractionEnabled = NO;
        if (numberView != nil) [dislikeView addSubview:numberView];
    }
    NSHashTable *likeRef = [NSHashTable weakObjectsHashTable];
    [likeRef addObject:likeNumber];
    objc_setAssociatedObject(number, YTMACEDislikeStyleAssociation, likeRef, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(number, YTMACEDislikeCountAssociation, count, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACEDislikeApplyCount(number);
    SEL invalidate = NSSelectorFromString(@"invalidateCachedCalculatedSize");
    if ([number respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(number, invalidate);
    UIView *rolling = YTMACEDislikeGet(number, @"rollingNumberView");
    YTMACEDislikeRelayout(number);
    YTMACEDebugLog(@"ryd", @"show %@ rolling=%d frame=%@", YTMACEDislikeText(count.longLongValue),
                   rolling != nil, NSStringFromCGRect(dislikeView.frame));
}


// Shorts: YouTube dropped the dislike button, so a node with the count goes in
// the button column right after Like, as part of YouTube's own layout.
static const void *YTMACEShortsDislikeNodeAssociation = &YTMACEShortsDislikeNodeAssociation;
static const NSInteger YTMACEShortsDislikeLabelTag = 0x52594444;

static const NSInteger YTMACEShortsDislikeIconTag = 0x52594449;
static NSMutableSet<NSString *> *YTMACEDislikedVideos;
static void YTMACEShortsDislikeTapped(UIView *view);

@interface YTMACEShortsDislikeTarget : NSObject
@end

@implementation YTMACEShortsDislikeTarget
- (void)tapped:(UITapGestureRecognizer *)recognizer {
    YTMACEShortsDislikeTapped(recognizer.view);
}
@end

static UIImage *YTMACEShortsDislikeIcon(BOOL filled) {
    return [UIImage systemImageNamed:filled ? @"hand.thumbsdown.fill" : @"hand.thumbsdown"
                   withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20.0
                                                                                     weight:UIImageSymbolWeightRegular]];
}

static UIView *YTMACEShortsDislikeMakeView(void) {
    static YTMACEShortsDislikeTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [YTMACEShortsDislikeTarget new]; });
    UIView *view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 64, 60)];
    view.userInteractionEnabled = YES;
    view.accessibilityTraits = UIAccessibilityTraitButton;
    [view addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:target action:@selector(tapped:)]];
    view.isAccessibilityElement = YES;
    view.accessibilityIdentifier = @"id.ytmace_dislike_button";
    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake(20, 9, 24, 24)];
    icon.tag = YTMACEShortsDislikeIconTag;
    icon.image = YTMACEShortsDislikeIcon(NO);
    icon.contentMode = UIViewContentModeCenter;
    icon.tintColor = UIColor.whiteColor;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 36, 64, 16)];
    label.tag = YTMACEShortsDislikeLabelTag;
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    for (UIView *part in @[icon, label]) {
        part.layer.shadowColor = UIColor.blackColor.CGColor;
        part.layer.shadowOpacity = 0.4;
        part.layer.shadowRadius = 2.0;
        part.layer.shadowOffset = CGSizeZero;
        [view addSubview:part];
    }
    return view;
}

static CGSize YTMACEShortsDislikeNodeSize(__unused id receiver, __unused SEL selector, __unused CGSize constrained) {
    return CGSizeMake(64.0, 60.0);
}

// ASDisplayNode subclass sized like the other Shorts buttons.
static Class YTMACEShortsDislikeNodeClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class base = NSClassFromString(@"ASDisplayNode");
        if (base == Nil) return;
        cls = objc_allocateClassPair(base, "YTMACEShortsDislikeNode", 0);
        if (cls == Nil) { cls = NSClassFromString(@"YTMACEShortsDislikeNode"); return; }
        class_addMethod(cls, NSSelectorFromString(@"calculateSizeThatFits:"),
                        (IMP)YTMACEShortsDislikeNodeSize, "{CGSize=dd}32@0:8{CGSize=dd}16");
        objc_registerClassPair(cls);
    });
    return cls;
}

static BOOL YTMACEIsReelLike(id node) {
    return [node respondsToSelector:@selector(accessibilityIdentifier)] &&
        [[node accessibilityIdentifier] isEqualToString:@"id.reel_like_button"];
}

// Puts our node right after Like. Only called once the column is built.
static NSUInteger YTMACEShortsLikeIndex(NSArray *children) {
    for (NSUInteger i = 0; i < children.count; i++) {
        if (YTMACEIsReelLike(children[i])) return i;
    }
    return NSNotFound;
}


static id YTMACEShortsDislikeInsert(id rail) {
    NSArray *children = YTMACEDislikeGet(rail, @"yogaChildren");
    NSUInteger index = YTMACEShortsLikeIndex(children);
    if (index == NSNotFound) return nil;
    id node = objc_getAssociatedObject(rail, YTMACEShortsDislikeNodeAssociation);
    if (node != nil) {
        if ([children indexOfObjectIdenticalTo:node] == NSNotFound)
            ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(rail, NSSelectorFromString(@"insertYogaChild:atIndex:"),
                                                             node, index + 1);
        return node;
    }
    UIView *(^block)(void) = ^UIView *{ return YTMACEShortsDislikeMakeView(); };
    node = ((id (*)(id, SEL, id))objc_msgSend)([YTMACEShortsDislikeNodeClass() alloc],
                                               NSSelectorFromString(@"initWithViewBlock:"), block);
    if (node == nil) return nil;
    ((void (*)(id, SEL))objc_msgSend)(node, NSSelectorFromString(@"enableYoga"));
    objc_setAssociatedObject(rail, YTMACEShortsDislikeNodeAssociation, node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(rail, NSSelectorFromString(@"insertYogaChild:atIndex:"),
                                                     node, index + 1);
    // The column adds subnodes from its layout; adding ours by hand drops the
    // buttons after it.
    SEL managesSelector = NSSelectorFromString(@"automaticallyManagesSubnodes");
    BOOL managed = [rail respondsToSelector:managesSelector] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(rail, managesSelector);
    if (!managed) ((void (*)(id, SEL, id))objc_msgSend)(rail, NSSelectorFromString(@"addSubnode:"), node);
    return node;
}

static IMP OriginalNodeAddYogaChild;
static IMP OriginalNodeInsertYogaChild;
static IMP OriginalNodeSetYogaChildren;

// These hooks see every node YouTube adds, so they check a cached flag first.
static volatile BOOL YTMACEShortsDislikeOn;

static void YTMACEShortsRefreshFlag(void) {
    YTMACEShortsDislikeOn = YTMACEFeatureEnabled(YTMACEShortsDislikeKey);
}

static NSUInteger YTMACEShortsOurIndex(id rail) {
    id node = objc_getAssociatedObject(rail, YTMACEShortsDislikeNodeAssociation);
    return node == nil ? NSNotFound : [YTMACEDislikeGet(rail, @"yogaChildren") indexOfObjectIdenticalTo:node];
}

// Our node goes in while YouTube builds the column, right after Like, so the
// first layout already has it. YouTube's later inserts use its own indexes,
// which are shifted past our node so its order is kept.
static void YTMACEShortsAfterChange(id rail) {
    if (!YTMACEShortsDislikeOn) return;
    if (YTMACEShortsDislikeInsert(rail) != nil) YTMACEDebugLog(@"ryd", @"shorts inserted at build");
}

// YouTube Music: a count node goes after the thumbs-down while Music builds
// the dislike button, so its own layout makes the pill wide enough.
static volatile BOOL YTMACEMusicDislikeOn;
static NSSet<NSString *> *YTMACEMusicDislikeLabelSet;
static NSString *YTMACEMusicDislikeCountText;
static const void *YTMACEMusicDislikeNodeAssociation = &YTMACEMusicDislikeNodeAssociation;
static const NSInteger YTMACEMusicDislikeLabelTag = 0x52594434;

static UIFont *YTMACEMusicDislikeFont(id container) {
    // The like count's font, from the like half next to this one.
    id row = YTMACEDislikeGet(container, @"supernode");
    for (int up = 0; up < 3 && row != nil; up++, row = YTMACEDislikeGet(row, @"supernode")) {
        id text = YTMACEFindTextNode(row, 0);
        if (text != nil && text != container) {
            NSAttributedString *string = ((id (*)(id, SEL))objc_msgSend)(text, @selector(attributedText));
            if ([string isKindOfClass:NSAttributedString.class] && string.length) {
                UIFont *font = [string attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
                if ([font isKindOfClass:UIFont.class]) return font;
            }
        }
    }
    return [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
}

static void YTMACEMusicDislikeSize(id node, UILabel *label) {
    // The gap after the icon lives inside the node; yoga's margin order here
    // doesn't put it on the leading side.
    static const CGFloat lead = 8.0;
    [label sizeToFit];
    id style = YTMACEDislikeGet(node, @"style");
    YTMACERYDDimension width = {1, lead + ceil(CGRectGetWidth(label.bounds))};
    YTMACERYDDimension height = {1, ceil(CGRectGetHeight(label.bounds))};
    YTMACERYDDimension zero = {1, 0.0};
    YTMACERYDDimension gap = {1, 0.0};
    YTMACERYDDimension end = {1, 10.0};
    SEL setWidth = NSSelectorFromString(@"setWidth:"), setHeight = NSSelectorFromString(@"setHeight:");
    SEL setMargin = NSSelectorFromString(@"setMargin:");
    if ([style respondsToSelector:setWidth]) ((void (*)(id, SEL, YTMACERYDDimension))objc_msgSend)(style, setWidth, width);
    if ([style respondsToSelector:setHeight]) ((void (*)(id, SEL, YTMACERYDDimension))objc_msgSend)(style, setHeight, height);
    if ([style respondsToSelector:setMargin]) {
        YTMACERYDInsets margin = {zero, gap, zero, end};
        ((void (*)(id, SEL, YTMACERYDInsets))objc_msgSend)(style, setMargin, margin);
    }
}

static void YTMACEMusicDislikeInsert(id container) {
    NSArray *children = YTMACEDislikeGet(container, @"yogaChildren");
    id node = objc_getAssociatedObject(container, YTMACEMusicDislikeNodeAssociation);
    if (node != nil) {
        if ([children indexOfObjectIdenticalTo:node] == NSNotFound) {
            ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(container, NSSelectorFromString(@"insertYogaChild:atIndex:"),
                                                             node, children.count);
        }
        return;
    }
    NSString *text = YTMACEMusicDislikeCountText;
    if (text.length == 0) return;
    UIFont *font = YTMACEMusicDislikeFont(container);
    UILabel *sizing = [UILabel new];
    sizing.font = font;
    sizing.text = text;
    UIView *(^block)(void) = ^UIView *{
        UILabel *label = [UILabel new];
        label.tag = YTMACEMusicDislikeLabelTag;
        label.font = font;
        label.text = text;
        label.textColor = UIColor.whiteColor;
        label.textAlignment = NSTextAlignmentRight;
        label.userInteractionEnabled = NO;
        return label;
    };
    Class nodeClass = NSClassFromString(@"ASDisplayNode");
    node = ((id (*)(id, SEL, id))objc_msgSend)([nodeClass alloc], NSSelectorFromString(@"initWithViewBlock:"), block);
    if (node == nil) return;
    ((void (*)(id, SEL))objc_msgSend)(node, NSSelectorFromString(@"enableYoga"));
    YTMACEMusicDislikeSize(node, sizing);
    objc_setAssociatedObject(container, YTMACEMusicDislikeNodeAssociation, node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(container, NSSelectorFromString(@"insertYogaChild:atIndex:"),
                                                     node, children.count);
    SEL managesSelector = NSSelectorFromString(@"automaticallyManagesSubnodes");
    BOOL managed = [container respondsToSelector:managesSelector] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(container, managesSelector);
    if (!managed) ((void (*)(id, SEL, id))objc_msgSend)(container, NSSelectorFromString(@"addSubnode:"), node);
    YTMACEDebugLog(@"ryd", @"music inserted %@ into %@", text, NSStringFromClass([container class]));
}

// At build time Music hasn't set the button's accessibility label yet, so the
// label is looked for in the element's data instead (only for containers that
// hold a single icon, and cached per node).
static const void *YTMACEMusicDislikeMatchAssociation = &YTMACEMusicDislikeMatchAssociation;

static BOOL YTMACEIsMusicDislikeContainer(id node) {
    if (!YTMACEMusicDislikeOn || ![NSStringFromClass([node class]) isEqualToString:@"ELMContainerNode"]) return NO;
    NSNumber *cached = objc_getAssociatedObject(node, YTMACEMusicDislikeMatchAssociation);
    if (cached != nil) return cached.boolValue;
    NSString *label = [node respondsToSelector:@selector(accessibilityLabel)]
        ? ((NSString *(*)(id, SEL))objc_msgSend)(node, @selector(accessibilityLabel)) : nil;
    BOOL match = NO;
    if (label.length) {
        match = [YTMACEMusicDislikeLabelSet containsObject:label];
    } else {
        NSArray *kids = YTMACEDislikeGet(node, @"yogaChildren");
        id first = kids.firstObject;
        if (first != nil && [NSStringFromClass([first class]) isEqualToString:@"ELMImageNode"]) {
            id element = YTMACEDislikeGet(node, @"element");
            NSString *text = [element respondsToSelector:NSSelectorFromString(@"protoText")]
                ? ((id (*)(id, SEL))objc_msgSend)(element, NSSelectorFromString(@"protoText")) : nil;
            if ([text isKindOfClass:NSString.class]) {
                for (NSString *candidate in YTMACEMusicDislikeLabelSet) {
                    if ([text containsString:candidate]) { match = YES; break; }
                }
                static int logged;
                if (logged++ < 3) {
                    id childElement = YTMACEDislikeGet(first, @"element");
                    NSString *childText = [childElement respondsToSelector:NSSelectorFromString(@"protoText")]
                        ? ((id (*)(id, SEL))objc_msgSend)(childElement, NSSelectorFromString(@"protoText")) : nil;
                    id image = [first respondsToSelector:@selector(image)] ? [first image] : nil;
                    YTMACEDebugLog(@"ryd", @"build proto match=%d len=%lu child=%@ image=%@ acc=%@", match, (unsigned long)text.length,
                        [[childText substringToIndex:MIN((NSUInteger)400, childText.length)] stringByReplacingOccurrencesOfString:@"\n" withString:@" "],
                        image, [first respondsToSelector:@selector(accessibilityIdentifier)] ? [first accessibilityIdentifier] : @"-");
                }
            } else {
                return NO;
            }
        } else {
            return NO;
        }
    }
    objc_setAssociatedObject(node, YTMACEMusicDislikeMatchAssociation, @(match), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return match;
}

// Music sets the button's label when it applies the element's properties,
// before the first layout; the count node goes in right then.
static IMP OriginalMusicApplyProperties;
static void YTMACEMusicApplyProperties(id self, SEL _cmd) {
    if (OriginalMusicApplyProperties != NULL) ((void (*)(id, SEL))OriginalMusicApplyProperties)(self, _cmd);
    if (!YTMACEMusicDislikeOn) return;
    objc_setAssociatedObject(self, YTMACEMusicDislikeMatchAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!YTMACEIsMusicDislikeContainer(self)) return;
    YTMACEMusicDislikeInsert(self);
    YTMACEDislikeRelayout(self);
}

void YTMACEMusicDislikeSetState(NSSet<NSString *> *labels, NSString *countText) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        YTMACEInstallInstanceHook(@"ELMContainerNode", @"controllerDidApplyProperties",
                                  (IMP)YTMACEMusicApplyProperties, &OriginalMusicApplyProperties);
    });
    YTMACEMusicDislikeLabelSet = [labels copy];
    YTMACEMusicDislikeCountText = [countText copy];
    YTMACEMusicDislikeOn = labels.count > 0 && countText.length > 0;
}

static void YTMACENodeAddYogaChild(id receiver, SEL selector, id child) {
    if (OriginalNodeAddYogaChild != NULL) ((void (*)(id, SEL, id))OriginalNodeAddYogaChild)(receiver, selector, child);
    if (YTMACEShortsDislikeOn && YTMACEIsReelLike(child)) YTMACEShortsAfterChange(receiver);
    if (YTMACEMusicDislikeOn && child != objc_getAssociatedObject(receiver, YTMACEMusicDislikeNodeAssociation) &&
        YTMACEIsMusicDislikeContainer(receiver)) YTMACEMusicDislikeInsert(receiver);
}

static void YTMACENodeInsertYogaChild(id receiver, SEL selector, id child, NSUInteger index) {
    id ours = YTMACEShortsDislikeOn ? objc_getAssociatedObject(receiver, YTMACEShortsDislikeNodeAssociation) : nil;
    if (ours != nil && child != ours) {
        NSUInteger position = YTMACEShortsOurIndex(receiver);
        if (position != NSNotFound && index >= position) index++;
    }
    if (OriginalNodeInsertYogaChild != NULL)
        ((void (*)(id, SEL, id, NSUInteger))OriginalNodeInsertYogaChild)(receiver, selector, child, index);
    if (YTMACEShortsDislikeOn && child != ours && YTMACEIsReelLike(child)) YTMACEShortsAfterChange(receiver);
    if (YTMACEMusicDislikeOn && child != objc_getAssociatedObject(receiver, YTMACEMusicDislikeNodeAssociation) &&
        YTMACEIsMusicDislikeContainer(receiver)) YTMACEMusicDislikeInsert(receiver);
}

static void YTMACENodeSetYogaChildren(id receiver, SEL selector, NSArray *children) {
    if (OriginalNodeSetYogaChildren != NULL) ((void (*)(id, SEL, id))OriginalNodeSetYogaChildren)(receiver, selector, children);
    if (YTMACEMusicDislikeOn && YTMACEIsMusicDislikeContainer(receiver)) YTMACEMusicDislikeInsert(receiver);
    if (!YTMACEShortsDislikeOn) return;
    for (id child in children) {
        if (YTMACEIsReelLike(child)) {
            YTMACEShortsAfterChange(receiver);
            return;
        }
    }
}

static void YTMACEShortsDislikeShow(UIView *likeView, NSNumber *count) {
    id likeNode = YTMACEDislikeGet(likeView, @"keepalive_node");
    id rail = YTMACEDislikeGet(likeNode, @"supernode");
    BOOL late = objc_getAssociatedObject(rail, YTMACEShortsDislikeNodeAssociation) == nil;
    id node = YTMACEShortsDislikeInsert(rail);
    if (node == nil) return;
    UIView *view = YTMACEDislikeGet(node, @"view");
    UILabel *label = [view viewWithTag:YTMACEShortsDislikeLabelTag];
    label.text = count != nil ? YTMACEDislikeText(count.longLongValue) : YTMACELocalized(@"Dislike");
    view.accessibilityLabel = count != nil ? [NSString stringWithFormat:@"%@ dislikes", label.text] : label.text;
    NSString *videoID = objc_getAssociatedObject(likeView, YTMACEDislikeVideoAssociation);
    objc_setAssociatedObject(view, YTMACEShortsViewVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    ((UIImageView *)[view viewWithTag:YTMACEShortsDislikeIconTag]).image =
        YTMACEShortsDislikeIcon(videoID != nil && [YTMACEDislikedVideos containsObject:videoID]);
    if (YTMACEShortsDislikeViews == nil) YTMACEShortsDislikeViews = [NSHashTable weakObjectsHashTable];
    [YTMACEShortsDislikeViews addObject:view];
    if (!late) return;
    // Fallback if the column got past layout without us.
    YTMACEDebugLog(@"ryd", @"shorts inserted late rail=%p", rail);
    YTMACEDislikeRelayout(node);
    for (id current = rail; current != nil; current = YTMACEDislikeGet(current, @"supernode")) {
        [(UIView *)YTMACEDislikeGet(current, @"view") setNeedsLayout];
        SEL layoutIfNeeded = NSSelectorFromString(@"layoutIfNeeded");
        if ([current respondsToSelector:layoutIfNeeded]) ((void (*)(id, SEL))objc_msgSend)(current, layoutIfNeeded);
    }
}

static void YTMACEDislikeFetch(NSString *videoID) {
    NSString *address = [@"https://returnyoutubedislikeapi.com/votes?videoId="
        stringByAppendingString:[videoID stringByAddingPercentEncodingWithAllowedCharacters:
                                 NSCharacterSet.URLQueryAllowedCharacterSet]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
    request.timeoutInterval = 10.0;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id dislikes = [json isKindOfClass:NSDictionary.class] ? json[@"dislikes"] : nil;
        YTMACEDebugLog(@"ryd", @"fetch video=%@ status=%ld dislikes=%@ error=%@", videoID,
                       (long)[(NSHTTPURLResponse *)response statusCode], dislikes, error.localizedDescription ?: @"-");
        if (![dislikes isKindOfClass:NSNumber.class]) return;
        [YTMACEDislikeCounts setObject:dislikes forKey:videoID];
        dispatch_async(dispatch_get_main_queue(), ^{
            for (UIView *stat in YTMACEStatViews.allObjects) YTMACEStatSetCount(stat);
            NSArray<UIView *> *views;
            @synchronized (YTMACEDislikeWaiting) {
                views = YTMACEDislikeWaiting[videoID].allObjects;
                [YTMACEDislikeWaiting removeObjectForKey:videoID];
            }
            for (UIView *view in views) {
                if (view.window != nil &&
                    [objc_getAssociatedObject(view, YTMACEDislikeVideoAssociation) isEqualToString:videoID]) {
                    if ([view.accessibilityIdentifier isEqualToString:@"id.reel_like_button"]) {
                        YTMACEShortsDislikeShow(view, dislikes);
                    } else {
                        YTMACEDislikeShow(view, dislikes);
                    }
                }
            }
        });
    }] resume];
}

// The iPhone bar puts the count in the line under the title, not on a
// button. The dislike button can be moved into ⋯ there, so the like button
// can start it too.
static BOOL YTMACEInFixedActionBar(UIView *view) {
    for (UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview) {
        if ([ancestor.accessibilityIdentifier containsString:@"non_scrollable_action_bar"]) return YES;
    }
    return NO;
}

void YTMACEReturnDislikeConsiderView(UIView *view) {
    if (view.window == nil) return;
    NSString *identifier = view.accessibilityIdentifier;
    BOOL shorts = [identifier isEqualToString:@"id.reel_like_button"];
    const BOOL fixedLike = [identifier isEqualToString:@"id.video.like.button"] && YTMACEInFixedActionBar(view);
    if (shorts) {
        if (!YTMACEFeatureEnabled(YTMACEShortsDislikeKey)) return;
    } else if ((![identifier isEqualToString:@"id.video.dislike.button"] && !fixedLike) ||
               !YTMACEFeatureEnabled(YTMACEReturnDislikeKey) ||
               YTMACEFeatureEnabled(@"YTMACE.Preference.ActionBar.DislikeHidden")) {
        return;
    }
    NSString *videoID = YTMACEDislikeVideoID(view);
    if (videoID.length == 0) return;
    if (!shorts) YTMACECurrentWatchVideo = [videoID copy];
    objc_setAssociatedObject(view, YTMACEDislikeVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    // Shorts: make room right away so the button doesn't pop in after the fetch.
    if (shorts) YTMACEShortsDislikeShow(view, nil);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        YTMACEDislikeCounts = [NSCache new];
        YTMACEDislikeCounts.countLimit = 200;
        YTMACEDislikeWaiting = [NSMutableDictionary dictionary];
    });
    NSNumber *cached = [YTMACEDislikeCounts objectForKey:videoID];
    if (cached != nil) {
        if (shorts) YTMACEShortsDislikeShow(view, cached);
        else YTMACEDislikeShow(view, cached);
        return;
    }
    BOOL first;
    @synchronized (YTMACEDislikeWaiting) {
        NSHashTable *views = YTMACEDislikeWaiting[videoID];
        first = views == nil;
        if (first) views = YTMACEDislikeWaiting[videoID] = [NSHashTable weakObjectsHashTable];
        [views addObject:view];
    }
    if (first) YTMACEDislikeFetch(videoID);
}

// Every like, dislike and removal goes through YouTube's like service, from
// the watch page, fullscreen and Shorts.
static __weak id YTMACELikeService;
static IMP OriginalLikeRequest;
static IMP OriginalLikeRequestDispatch;
static IMP OriginalLikeServiceInit;

static id YTMACELikeServiceInit(id receiver, SEL selector, id account) {
    id service = ((id (*)(id, SEL, id))OriginalLikeServiceInit)(receiver, selector, account);
    YTMACELikeService = service;
    return service;
}

static NSString *YTMACELikeTargetVideoID(id target) {
    for (NSString *name in @[@"videoId", @"videoID"]) {
        id value = YTMACEDislikeGet(target, name);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) return value;
    }
    return nil;
}

// ---- Vote submission (off by default). Only a random ID, the video ID and the
// vote are sent. The API asks for a small proof of work before it takes votes.
static NSString *const YTMACEVotesKey = @"YTMACE.Preference.ActionBar.ReturnDislikeVotes";
static NSString *const YTMACERYDUserKey = @"YTMACE.Cache.RYDUserID";
static NSString *const YTMACERYDRegisteredKey = @"YTMACE.Cache.RYDRegistered";

static dispatch_queue_t YTMACEVoteQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.ytmace.ryd-votes", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSString *YTMACERYDUserID(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *user = [defaults stringForKey:YTMACERYDUserKey];
    if (user.length == 36) return user;
    static const char letters[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    char buffer[37] = {0};
    for (int i = 0; i < 36; i++) buffer[i] = letters[arc4random_uniform((uint32_t)(sizeof letters - 1))];
    user = @(buffer);
    [defaults setObject:user forKey:YTMACERYDUserKey];
    [defaults setBool:NO forKey:YTMACERYDRegisteredKey];
    return user;
}

static id YTMACERYDRequest(NSString *method, NSString *path, NSDictionary *body, NSInteger *status) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[@"https://returnyoutubedislikeapi.com" stringByAppendingString:path]]];
    request.HTTPMethod = method;
    request.timeoutInterval = 15.0;
    if (body != nil) {
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    }
    __block id result = nil;
    __block NSInteger code = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
        code = [(NSHTTPURLResponse *)response statusCode];
        if (data.length != 0) result = [NSJSONSerialization JSONObjectWithData:data
                                                                       options:NSJSONReadingFragmentsAllowed error:nil];
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)));
    if (status != NULL) *status = code;
    return result;
}

// Finds a 4-byte prefix whose SHA-512 with the challenge starts with enough zero bits.
static NSString *YTMACERYDSolve(NSDictionary *puzzle) {
    if (![puzzle isKindOfClass:NSDictionary.class]) return nil;
    NSData *challenge = [[NSData alloc] initWithBase64EncodedString:puzzle[@"challenge"] ?: @"" options:0];
    NSInteger difficulty = [puzzle[@"difficulty"] integerValue];
    if (challenge.length == 0 || difficulty <= 0 || difficulty > 30) return nil;
    uint8_t buffer[20] = {0};
    memcpy(buffer + 4, challenge.bytes, MIN((NSUInteger)16, challenge.length));
    uint64_t limit = ((uint64_t)1 << difficulty) * 5;
    uint8_t hash[CC_SHA512_DIGEST_LENGTH];
    for (uint64_t attempt = 0; attempt < limit && attempt <= UINT32_MAX; attempt++) {
        uint32_t value = (uint32_t)attempt;
        buffer[0] = value & 0xff; buffer[1] = (value >> 8) & 0xff;
        buffer[2] = (value >> 16) & 0xff; buffer[3] = (value >> 24) & 0xff;
        CC_SHA512(buffer, sizeof buffer, hash);
        NSInteger zeros = 0;
        for (int i = 0; i < CC_SHA512_DIGEST_LENGTH; i++) {
            if (hash[i] == 0) { zeros += 8; continue; }
            zeros += __builtin_clz((unsigned int)hash[i]) - 24;
            break;
        }
        if (zeros >= difficulty) return [[NSData dataWithBytes:buffer length:4] base64EncodedStringWithOptions:0];
    }
    return nil;
}

static BOOL YTMACERYDRegister(NSString *user) {
    NSString *path = [@"/puzzle/registration?userId=" stringByAppendingString:user];
    NSString *solution = YTMACERYDSolve(YTMACERYDRequest(@"GET", path, nil, NULL));
    if (solution == nil) return NO;
    id result = YTMACERYDRequest(@"POST", path, @{@"solution": solution}, NULL);
    BOOL ok = [result isKindOfClass:NSNumber.class] && [result boolValue];
    [NSUserDefaults.standardUserDefaults setBool:ok forKey:YTMACERYDRegisteredKey];
    YTMACEDebugLog(@"ryd", @"vote register ok=%d", ok);
    return ok;
}

static void YTMACERYDSubmitVote(NSString *videoID, NSInteger value) {
    dispatch_async(YTMACEVoteQueue(), ^{
        NSString *user = YTMACERYDUserID();
        if (![NSUserDefaults.standardUserDefaults boolForKey:YTMACERYDRegisteredKey] && !YTMACERYDRegister(user)) return;
        for (int attempt = 0; attempt < 2; attempt++) {
            NSInteger code = 0;
            id puzzle = YTMACERYDRequest(@"POST", @"/interact/vote",
                                         @{@"userId": user, @"videoId": videoID, @"value": @(value)}, &code);
            if (code == 401 && attempt == 0 && YTMACERYDRegister(user)) continue;
            NSString *solution = YTMACERYDSolve(puzzle);
            if (solution == nil) {
                YTMACEDebugLog(@"ryd", @"vote video=%@ value=%ld status=%ld no puzzle", videoID, (long)value, (long)code);
                return;
            }
            id result = YTMACERYDRequest(@"POST", @"/interact/confirmVote",
                                         @{@"userId": user, @"videoId": videoID, @"solution": solution}, &code);
            YTMACEDebugLog(@"ryd", @"vote video=%@ value=%ld confirmed=%@ status=%ld", videoID, (long)value,
                           result, (long)code);
            return;
        }
    });
}

// ---- Count and Shorts state follow the user's own like, dislike or removal.
static NSMutableDictionary<NSString *, NSNumber *> *YTMACELastLikeStatus;

static void YTMACEDislikeAdjust(NSString *videoID, NSInteger delta) {
    NSNumber *cached = [YTMACEDislikeCounts objectForKey:videoID];
    if (cached == nil || delta == 0) return;
    NSNumber *updated = @(MAX(0LL, cached.longLongValue + delta));
    [YTMACEDislikeCounts setObject:updated forKey:videoID];
    for (UIView *stat in YTMACEStatViews.allObjects) YTMACEStatSetCount(stat);
    for (UIView *view in YTMACEWatchDislikeViews.allObjects) {
        if (view.window != nil && [objc_getAssociatedObject(view, YTMACEDislikeVideoAssociation) isEqualToString:videoID]) {
            YTMACEDislikeShow(view, updated);
        }
    }
    for (UIView *view in YTMACEShortsDislikeViews.allObjects) {
        if (![objc_getAssociatedObject(view, YTMACEShortsViewVideoAssociation) isEqualToString:videoID]) continue;
        UILabel *label = [view viewWithTag:YTMACEShortsDislikeLabelTag];
        label.text = YTMACEDislikeText(updated.longLongValue);
    }
}

static void YTMACELikeRequested(id service, int status, id target) {
    YTMACELikeService = service;
    NSString *videoID = YTMACELikeTargetVideoID(target);
    YTMACEDebugLog(@"ryd", @"like request status=%d video=%@", status, videoID ?: @"-");
    if (videoID.length == 0 || status < 0 || status > 2) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (YTMACELastLikeStatus == nil) YTMACELastLikeStatus = [NSMutableDictionary dictionary];
        if (YTMACEDislikedVideos == nil) YTMACEDislikedVideos = [NSMutableSet set];
        BOOL wasDisliked = [YTMACEDislikedVideos containsObject:videoID] ||
            [YTMACELastLikeStatus[videoID] intValue] == 1;
        if (YTMACELastLikeStatus[videoID] != nil && [YTMACELastLikeStatus[videoID] intValue] == status) return;
        YTMACELastLikeStatus[videoID] = @(status);
        BOOL disliked = status == 1;
        if (disliked) [YTMACEDislikedVideos addObject:videoID];
        else [YTMACEDislikedVideos removeObject:videoID];
        YTMACEDislikeAdjust(videoID, disliked && !wasDisliked ? 1 : (!disliked && wasDisliked ? -1 : 0));
        for (UIView *view in YTMACEShortsDislikeViews.allObjects) {
            if ([objc_getAssociatedObject(view, YTMACEShortsViewVideoAssociation) isEqualToString:videoID])
                ((UIImageView *)[view viewWithTag:YTMACEShortsDislikeIconTag]).image = YTMACEShortsDislikeIcon(disliked);
        }
        if (YTMACEFeatureEnabled(YTMACEVotesKey)) YTMACERYDSubmitVote(videoID, status == 0 ? 1 : (status == 1 ? -1 : 0));
    });
}

// Tapping the Shorts count dislikes the Short through YouTube's like service.
static void YTMACEShortsDislikeTapped(UIView *view) {
    NSString *videoID = objc_getAssociatedObject(view, YTMACEShortsViewVideoAssociation);
    id service = YTMACELikeService;
    Class targetClass = NSClassFromString(@"YTILikeTarget");
    if (videoID.length == 0 || service == nil || targetClass == Nil) {
        YTMACEDebugLog(@"ryd", @"shorts tap video=%@ service=%d", videoID ?: @"-", service != nil);
        return;
    }
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    id target = [targetClass new];
    ((void (*)(id, SEL, id))objc_msgSend)(target, NSSelectorFromString(@"setVideoId:"), videoID);
    int status = [YTMACEDislikedVideos containsObject:videoID] ? 2 : 1;
    void (^response)(id) = ^(__unused id result) {};
    void (^failure)(id) = ^(id error) { YTMACEDebugLog(@"ryd", @"shorts dislike failed %@", error); };
    SEL request = NSSelectorFromString(
        @"makeRequestWithStatus:target:clickTrackingParams:queueContextParams:requestParams:responseBlock:errorBlock:");
    ((void (*)(id, SEL, int, id, id, id, id, id, id))objc_msgSend)(service, request, status, target, nil, nil, nil,
                                                                  response, failure);
}

static void YTMACELikeRequest(id receiver, SEL selector, int status, id target, id tracking, id queue, id params,
                              id response, id error) {
    YTMACELikeService = receiver;
    ((void (*)(id, SEL, int, id, id, id, id, id, id))OriginalLikeRequest)(receiver, selector, status, target, tracking,
                                                                         queue, params, response, error);
}

static void YTMACELikeRequestDispatch(id receiver, SEL selector, int status, id target, id tracking, id queue,
                                      id params, int dispatch, id response, id error) {
    YTMACELikeRequested(receiver, status, target);
    ((void (*)(id, SEL, int, id, id, id, id, int, id, id))OriginalLikeRequestDispatch)(
        receiver, selector, status, target, tracking, queue, params, dispatch, response, error);
}

void YTMACEInstallReturnDislikeHooks(void) {
    YTMACEShortsRefreshFlag();
    [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil
                                                     queue:nil usingBlock:^(__unused NSNotification *note) {
        YTMACEShortsRefreshFlag();
    }];
    YTMACEInstallInstanceHook(@"YTLikeServiceImpl", @"initWithAccountID:",
                              (IMP)YTMACELikeServiceInit, &OriginalLikeServiceInit);
    YTMACEInstallInstanceHook(@"YTLikeServiceImpl",
        @"makeRequestWithStatus:target:clickTrackingParams:queueContextParams:requestParams:responseBlock:errorBlock:",
        (IMP)YTMACELikeRequest, &OriginalLikeRequest);
    YTMACEInstallInstanceHook(@"YTLikeServiceImpl",
        @"makeRequestWithStatus:target:clickTrackingParams:queueContextParams:requestParams:requestDispatchType:responseBlock:errorBlock:",
        (IMP)YTMACELikeRequestDispatch, &OriginalLikeRequestDispatch);
    YTMACEInstallInstanceHook(@"YTRollingNumberNode", @"updateRollingNumberView",
                              (IMP)YTMACERollingUpdate, &OriginalRollingUpdate);
    YTMACEInstallInstanceHook(@"YTRollingNumberNode", @"prepareInitialRollingNumberView",
                              (IMP)YTMACERollingPrepare, &OriginalRollingPrepare);
    YTMACEInstallInstanceHook(@"YTRollingNumberNode", @"layout",
                              (IMP)YTMACERollingLayout, &OriginalRollingLayout);
    YTMACEInstallInstanceHook(@"YTRollingNumberNode", @"calculateSizeThatFits:",
                              (IMP)YTMACERollingSize, &OriginalRollingSize);
    YTMACEInstallInstanceHook(@"ASDisplayNode", @"addYogaChild:",
                              (IMP)YTMACENodeAddYogaChild, &OriginalNodeAddYogaChild);
    YTMACEInstallInstanceHook(@"ASDisplayNode", @"insertYogaChild:atIndex:",
                              (IMP)YTMACENodeInsertYogaChild, &OriginalNodeInsertYogaChild);
    YTMACEInstallInstanceHook(@"ASDisplayNode", @"setYogaChildren:",
                              (IMP)YTMACENodeSetYogaChildren, &OriginalNodeSetYogaChildren);
}

// YouTube Music: the dislike half has no id, so MusicActionBar finds it by its
// accessibility label and passes the count it fetched.
void YTMACEMusicDislikeShow(UIView *dislikeView, NSString *videoID, NSNumber *count) {
    if (dislikeView == nil || videoID.length == 0 || count == nil) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (YTMACEDislikeCounts == nil) {
            YTMACEDislikeCounts = [NSCache new];
            YTMACEDislikeCounts.countLimit = 200;
        }
    });
    [YTMACEDislikeCounts setObject:count forKey:videoID];
    objc_setAssociatedObject(dislikeView, YTMACEDislikeVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    YTMACEDislikeShow(dislikeView, count);
}
