// Desk (laptop) posture on the iPhone Duo: the video on the half above the
// crease and the controls on the half below, the way Netflix and the TV app
// lay out. YouTube centers its full-screen video on the whole screen, which
// puts the picture and the play controls across the crease.
//
// After YouTube lays out its player, the video container stops at the crease
// and the half below shows a mirrored, slightly soft live copy of the picture
// (DuoKit's DUOUpdateDeskReflectionBelowPicture), with the glass control panel
// of DuoDeskPanel.mm on top of it. While the panel steps aside (during an ad),
// YouTube's own controls stay: after it lays them out, the top row moves to just
// below the crease and the play row to the middle of the space between the
// crease and the progress bar. Only a player that spans the crease changes; book
// posture, flat and closed keep YouTube's layout.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "DuoKit.h"
#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

NSString * const YTMACEDuoDeskSplitKey = @"YTMACE.Preference.Player.DuoDeskSplit";
// Declared in YTMACE.h, because DuoDeskPanel.mm reads it too.
NSString * const YTMACEDuoDeskFillKey = @"YTMACE.Preference.Player.DuoDeskFill";

// The frame this code last gave the video container, while the split is on.
static const void *YTMACEDeskFrameKey = &YTMACEDeskFrameKey;

// The crease in `view`'s coordinates when the split applies to it: desk
// posture, the setting on, and the view spanning the crease.
static CGRect YTMACEDeskFold(UIView *view) {
    if (!YTMACEFeatureEnabled(YTMACEDuoDeskSplitKey)) return CGRectNull;
    CGRect fold = DUODeskPostureFold(view);
    if (CGRectIsNull(fold)) return CGRectNull;
    CGRect bounds = view.bounds;
    BOOL spans = CGRectGetMinY(fold) > CGRectGetMinY(bounds) + 100.0 &&
                 CGRectGetMaxY(fold) < CGRectGetMaxY(bounds) - 100.0;
    return spans ? fold : CGRectNull;
}

#pragma mark - Views

static UIView *YTMACEEnclosingPlayer(UIView *view) {
    static Class playerClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        playerClass = NSClassFromString(@"YTPlayerView");
    });
    while (view != nil && ![view isKindOfClass:playerClass]) view = view.superview;
    return view;
}

// The first descendant within `depth` levels that `match` accepts, nearest
// levels first.
static UIView *YTMACEFindDescendant(UIView *root, NSInteger depth, BOOL (^match)(UIView *)) {
    if (root == nil || depth < 0) return nil;
    for (UIView *subview in root.subviews) {
        if (match(subview)) return subview;
    }
    for (UIView *subview in root.subviews) {
        UIView *found = YTMACEFindDescendant(subview, depth - 1, match);
        if (found != nil) return found;
    }
    return nil;
}

static UIView *YTMACEFindView(UIView *root, NSString *className, NSInteger depth) {
    return YTMACEFindDescendant(root, depth, ^BOOL(UIView *view) {
        return [NSStringFromClass(view.class) isEqualToString:className];
    });
}

// The first responder up the chain from `responder` that is a `className`.
static UIResponder *YTMACEResponderOfClass(UIResponder *responder, NSString *className) {
    Class cls = NSClassFromString(className);
    while (responder != nil && ![responder isKindOfClass:cls]) responder = responder.nextResponder;
    return responder;
}

#pragma mark - Video

// The first layer in the tree under `layer` (itself included) that `match` accepts.
static CALayer *YTMACEFindLayer(CALayer *layer, BOOL (^match)(CALayer *)) {
    if (match(layer)) return layer;
    for (CALayer *sublayer in layer.sublayers) {
        CALayer *found = YTMACEFindLayer(sublayer, match);
        if (found != nil) return found;
    }
    return nil;
}

// The empty strips (letterbox bars) above and below the picture inside the video
// container, from where the video layer draws the picture. 0 for both when the
// picture fills the container or is not known.
static void YTMACEPictureInsets(UIView *container, CGFloat *top, CGFloat *bottom) {
    *top = 0.0;
    *bottom = 0.0;
    AVPlayerLayer *playerLayer = (AVPlayerLayer *)YTMACEFindLayer(container.layer, ^BOOL(CALayer *layer) {
        return [layer isKindOfClass:AVPlayerLayer.class];
    });
    const CGRect picture = playerLayer.videoRect;
    if (CGRectGetHeight(picture) < 1.0) return;
    *top = MAX(0.0, CGRectGetMinY(picture));
    *bottom = MAX(0.0, CGRectGetHeight(container.bounds) - CGRectGetMaxY(picture));
}

static const void *YTMACEDeskGravityKey = &YTMACEDeskGravityKey;

// Fill crops the picture to the container; otherwise the gravity YouTube had
// is put back, so a zoom of its own is not undone.
static void YTMACEDeskApplyFill(UIView *container, BOOL fill) {
    // The layer that draws the picture takes a videoGravity (AVPlayerLayer and
    // AVSampleBufferDisplayLayer both do).
    CALayer *layer = YTMACEFindLayer(container.layer, ^BOOL(CALayer *candidate) {
        return [candidate respondsToSelector:@selector(setVideoGravity:)];
    });
    if (layer == nil) return;
    NSString *original = objc_getAssociatedObject(layer, YTMACEDeskGravityKey);
    NSString *current = [layer valueForKey:@"videoGravity"];
    if (fill) {
        if (original == nil) objc_setAssociatedObject(layer, YTMACEDeskGravityKey, current, OBJC_ASSOCIATION_COPY_NONATOMIC);
        if (![current isEqualToString:AVLayerVideoGravityResizeAspectFill]) {
            [layer setValue:AVLayerVideoGravityResizeAspectFill forKey:@"videoGravity"];
        }
    } else if (original != nil) {
        [layer setValue:original forKey:@"videoGravity"];
        objc_setAssociatedObject(layer, YTMACEDeskGravityKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
}

static const void *YTMACEDeskBackdropKey = &YTMACEDeskBackdropKey;

// The renderer paints black behind and around the picture (the letterbox bars),
// which hides YouTube's Ambient mode, a full-screen layer under the player, in
// the half above the crease. While the split is on that black is cleared so the
// ambient glow reaches the top of the screen too; the original colors are put
// back afterwards. The player's own black behind it stays, so with Ambient mode
// off nothing changes.
static void YTMACEDeskClearBackdrop(UIView *container, BOOL clear) {
    // Layer to its original color. The layers are held weakly: YouTube can free
    // one while the split is on, and a freed layer is simply not restored.
    NSMapTable<CALayer *, id> *saved = objc_getAssociatedObject(container, YTMACEDeskBackdropKey);
    if (!clear) {
        for (CALayer *layer in saved.keyEnumerator.allObjects) {
            layer.backgroundColor = (__bridge CGColorRef)[saved objectForKey:layer];
        }
        objc_setAssociatedObject(container, YTMACEDeskBackdropKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (saved == nil) {
        saved = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(container, YTMACEDeskBackdropKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableArray<CALayer *> *layers = [NSMutableArray arrayWithObject:container.layer];
    while (layers.count > 0) {
        CALayer *layer = layers.lastObject;
        [layers removeLastObject];
        if (layer.backgroundColor != NULL) {
            if ([saved objectForKey:layer] == nil) [saved setObject:(__bridge id)layer.backgroundColor forKey:layer];
            layer.backgroundColor = NULL;
        }
        [layers addObjectsFromArray:layer.sublayers ?: @[]];
    }
}

static BOOL YTMACEIsRenderer(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    return [name containsString:@"RenderingView"] || [name containsString:@"PlayerLayerView"];
}

// The player's subview that holds the video renderer; the controls overlay is
// a later sibling. YouTube's renderingView first (the class and how deep it
// sits change between versions), else a search by class name.
static UIView *YTMACEVideoContainer(UIView *player) {
    UIView *renderer = nil;
    static SEL renderingView;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        renderingView = NSSelectorFromString(@"renderingView");
    });
    if ([player respondsToSelector:renderingView]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(player, renderingView);
        if ([value isKindOfClass:UIView.class]) renderer = value;
    }
    if (renderer == nil || ![renderer isDescendantOfView:player]) renderer = YTMACEFindDescendant(player, 4, ^BOOL(UIView *view) { return YTMACEIsRenderer(view); });
    for (UIView *view = renderer; view != nil; view = view.superview) {
        if (view.superview == player) return view;
    }
    return nil;
}

// Swiping down on full-screen video leaves full screen. YouTube's own swipe
// drags the video with the finger and animates it back into the watch page,
// which fights the split in the laptop posture (the picture jumped around on
// release). In that posture a downward swipe anywhere on the player presses
// YouTube's exit-full-screen button instead, and YouTube's drag is held back:
// every other pan on the player waits for this one to fail, and it fails at
// once unless the swipe is downward and the split applies.
static UIControl *YTMACEExitFullscreenButton(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTEnterExitFullscreenButtonView"]) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:view];
        while (queue.count) {
            UIView *current = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([current isKindOfClass:UIControl.class]) return (UIControl *)current;
            [queue addObjectsFromArray:current.subviews];
        }
        return nil;
    }
    for (UIView *subview in view.subviews) {
        UIControl *button = YTMACEExitFullscreenButton(subview);
        if (button != nil) return button;
    }
    return nil;
}

@interface YTMACEDeskSwipe : NSObject <UIGestureRecognizerDelegate>
@end

@implementation YTMACEDeskSwipe
// Leave drags on the glass panel, its tiles and the scrubber alone.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    for (UIView *view = touch.view; view != nil && view != recognizer.view; view = view.superview) {
        if ([view isKindOfClass:UIControl.class] ||
            [NSStringFromClass(view.class) isEqualToString:@"YTMACEDeskPanel"]) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)recognizer;
    if (CGRectIsNull(YTMACEDeskFold(pan.view))) return NO;
    CGPoint velocity = [pan velocityInView:pan.view];
    return velocity.y > 0.0 && velocity.y > fabs(velocity.x);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UIPanGestureRecognizer.class];
}

- (void)swiped:(UIPanGestureRecognizer *)pan {
    if (pan.state != UIGestureRecognizerStateBegan) return;
    UIControl *button = YTMACEExitFullscreenButton(pan.view);
    YTMACEDebugLog(@"duo-desk", @"swipe down: exit button %@", button != nil ? @"pressed" : @"not found");
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
}
@end

static const void *YTMACEDeskSwipeKey = &YTMACEDeskSwipeKey;

static void YTMACEInstallDeskSwipe(UIView *player) {
    if (objc_getAssociatedObject(player, YTMACEDeskSwipeKey) != nil) return;
    static YTMACEDeskSwipe *handler;
    if (handler == nil) handler = [YTMACEDeskSwipe new];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:handler action:@selector(swiped:)];
    pan.delegate = handler;
    pan.maximumNumberOfTouches = 1;
    [player addGestureRecognizer:pan];
    objc_setAssociatedObject(player, YTMACEDeskSwipeKey, pan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void YTMACESetVideoFrame(UIView *container, CGRect frame) {
    if (!CGRectEqualToRect(container.frame, frame)) container.frame = frame;
    // The renderer itself, when YouTube puts it straight in the player.
    if (YTMACEIsRenderer(container)) return;
    for (UIView *renderer in container.subviews) {
        if (!CGRectEqualToRect(renderer.frame, container.bounds)) renderer.frame = container.bounds;
    }
}

// Logs the decision when it changes, so a layout that does not split can be
// diagnosed from the debug log.
static void YTMACELogDesk(UIView *player, UIView *container, NSString *decision) {
    if (!YTMACEDebugLogsEnabled()) return;
    static NSString *last;
    NSString *line = [NSString stringWithFormat:@"%@ player=%@ container=%@ %@ inner=%@",
        decision, NSStringFromCGRect(player.bounds),
        container != nil ? NSStringFromClass(container.class) : @"nil",
        container != nil ? NSStringFromCGRect(container.frame) : @"",
        container.subviews.count ? NSStringFromClass(container.subviews.firstObject.class) : @"-"];
    if ([line isEqualToString:last]) return;
    last = line;
    YTMACEDebugLog(@"duo-desk", @"%@", line);
}

// The division regions UIKit reports for `view`, for the debug log.
static NSString *YTMACEDescribeDivisions(UIView *view) {
    Class kindClass = NSClassFromString(@"UIViewReservedRegionKind");
    SEL kindSelector = NSSelectorFromString(@"divisionRegionKind");
    SEL regionsSelector = NSSelectorFromString(@"reservedRegionsOfKind:");
    if (kindClass == Nil || ![kindClass respondsToSelector:kindSelector] ||
        ![view respondsToSelector:regionsSelector]) {
        return @"division regions unavailable";
    }
    id kind = ((id (*)(id, SEL))objc_msgSend)(kindClass, kindSelector);
    NSArray *regions = ((NSArray *(*)(id, SEL, id))objc_msgSend)(view, regionsSelector, kind);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (id region in regions) {
        BOOL active = ((BOOL (*)(id, SEL))objc_msgSend)(region, NSSelectorFromString(@"isActive"));
        CGRect frame = ((CGRect (*)(id, SEL))objc_msgSend)(region, NSSelectorFromString(@"frame"));
        [parts addObject:[NSString stringWithFormat:@"%@ active=%d", NSStringFromCGRect(frame), active]];
    }
    return [NSString stringWithFormat:@"%lu regions [%@]", (unsigned long)regions.count,
            [parts componentsJoinedByString:@", "]];
}

void YTMACEDuoStatusBarPlayerLayout(UIView *player);
static void YTMACEDuoDeskFitCaptions(UIView *view);
static void YTMACEDeskShowControls(UIView *player);
static void YTMACEDeskFitScrim(UIView *player, BOOL split);

// Takes the reflection and the control panel away.
static void YTMACEDeskHideLowerHalf(UIView *player, UIView *container) {
    DUOUpdateDeskReflection(player, container, CGRectNull);
    YTMACEDuoDeskPanelUpdate(player, CGRectNull);
}

// Called last from NotchSafeVideo.mm's layoutSubviews hook on YTPlayerView
// (YTMACE hooks a method once), after YouTube has laid out the player.
// Shorts use YTPlayerView too, but keep their own layout.
static BOOL YTMACEDeskInShorts(UIView *view) {
    for (UIView *walker = view.superview; walker != nil; walker = walker.superview) {
        NSString *name = NSStringFromClass(walker.class);
        if ([name hasPrefix:@"YTReel"] || [name hasPrefix:@"YTShorts"]) return YES;
    }
    return NO;
}

void YTMACEDuoPlayerLayout(UIView *self) {
    if (!DUOIsDuo()) return;
    YTMACEDuoStatusBarPlayerLayout(self);
    if (YTMACEDeskInShorts(self)) {
        YTMACEDuoDeskPanelUpdate(self, CGRectNull);
        return;
    }
    DUOObserveHinge(self);
    UIView *container = YTMACEVideoContainer(self);
    CGRect fold = YTMACEDeskFold(self);
    YTMACEDeskFitScrim(self, !CGRectIsNull(fold));
    if (CGRectIsNull(fold) && YTMACEDebugLogsEnabled() && self.window != nil &&
        YTMACEFeatureEnabled(YTMACEDuoDeskSplitKey)) {
        YTMACELogDesk(self, container, [NSString stringWithFormat:@"no crease: %@",
                                        YTMACEDescribeDivisions(self)]);
    }
    if (container == nil) {
        if (!CGRectIsNull(fold)) YTMACELogDesk(self, nil, @"no video container");
        YTMACEDuoDeskPanelUpdate(self, CGRectNull);
        return;
    }
    NSValue *ours = objc_getAssociatedObject(container, YTMACEDeskFrameKey);
    if (CGRectIsNull(fold)) {
        if (ours != nil) {
            YTMACESetVideoFrame(container, self.bounds);
            objc_setAssociatedObject(container, YTMACEDeskFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        YTMACEDeskApplyFill(container, NO);
        YTMACEDeskClearBackdrop(container, NO);
        YTMACEDeskHideLowerHalf(self, container);
        YTMACEDuoDeskFitCaptions(self);
        return;
    }
    YTMACEInstallDeskSwipe(self);
    if (ours == nil) YTMACEDeskShowControls(self);
    CGRect bounds = self.bounds;
    CGRect top = CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), CGRectGetMinY(fold));
    CGRect frame = container.frame;
    // YouTube either fills the player with the container (the renderer
    // letterboxes inside it) or sizes the container to the picture and centers
    // it. Either way the video goes in the half above the crease.
    BOOL fills = fabs(CGRectGetMinX(frame)) < 0.5 && fabs(CGRectGetMinY(frame)) < 0.5;
    BOOL centered = fabs(CGRectGetMidY(frame) - CGRectGetMidY(bounds)) < 1.0 &&
                    fabs(CGRectGetMidX(frame) - CGRectGetMidX(bounds)) < 1.0;
    BOOL unchanged = ours != nil && CGRectEqualToRect(frame, ours.CGRectValue);
    if (!fills && !centered && !unchanged) {
        // YouTube is moving the video (leaving full screen): leave it.
        YTMACELogDesk(self, container, @"youtube moving");
        YTMACEDeskHideLowerHalf(self, container);
        return;
    }
    CGRect target = top;
    if (!fills && CGRectGetWidth(frame) > 0.0 && CGRectGetHeight(frame) > 0.0) {
        // Picture-sized container: keep its shape, fit it into the top half.
        CGFloat scale = MIN(1.0, MIN(CGRectGetWidth(top) / CGRectGetWidth(frame),
                                     CGRectGetHeight(top) / CGRectGetHeight(frame)));
        CGSize size = CGSizeMake(CGRectGetWidth(frame) * scale, CGRectGetHeight(frame) * scale);
        target = CGRectMake(CGRectGetMidX(top) - size.width * 0.5, CGRectGetMidY(top) - size.height * 0.5,
                            size.width, size.height);
    }
    YTMACESetVideoFrame(container, target);
    YTMACEDeskApplyFill(container, YTMACEFeatureEnabled(YTMACEDuoDeskFillKey));
    YTMACEDeskClearBackdrop(container, YES);
    objc_setAssociatedObject(container, YTMACEDeskFrameKey, [NSValue valueWithCGRect:container.frame],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTMACELogDesk(self, container, fills ? @"split (filled)" : @"split (fitted)");
    CGFloat pictureTop, pictureBottom;
    YTMACEPictureInsets(container, &pictureTop, &pictureBottom);
    DUOUpdateDeskReflectionBelowPicture(self, container, fold, pictureTop, pictureBottom);
    YTMACEDuoDeskPanelUpdate(self, fold);
    YTMACEDuoDeskFitCaptions(self);
}

#pragma mark - Captions

static const void *YTMACEDeskCaptionsKey = &YTMACEDeskCaptionsKey;

// YouTube places captions a padding above the bottom of the whole player,
// which in the laptop posture is below the crease. While the split applies,
// the padding YouTube sets on its caption overlay (view or controller, it
// uses both) is raised to clear the half below the crease; otherwise
// YouTube's value goes through unchanged.
static double YTMACEDeskCaptionPadding(id target, double requested) {
    UIView *overlay = [target isKindOfClass:UIView.class] ? target
        : ([target isKindOfClass:UIViewController.class] && [target isViewLoaded]) ? [target view] : nil;
    UIView *player = YTMACEEnclosingPlayer(overlay);
    CGRect fold = player != nil ? YTMACEDeskFold(player) : CGRectNull;
    if (CGRectIsNull(fold)) return requested;
    const CGFloat below = CGRectGetMaxY(overlay.bounds) - CGRectGetMinY([player convertRect:fold toView:overlay]);
    return below > 0.0 ? MAX(requested, below + 12.0) : requested;
}

// The view's original setter is at 0, the controller's at 1.
static IMP YTMACEOrigSetCaptionPadding[2];

static NSUInteger YTMACECaptionIndex(id target) {
    return [target isKindOfClass:UIViewController.class] ? 1 : 0;
}

static void YTMACESetCaptionPadding(id self, SEL _cmd, double requested) {
    IMP original = YTMACEOrigSetCaptionPadding[YTMACECaptionIndex(self)];
    if (original == NULL) return;
    objc_setAssociatedObject(self, YTMACEDeskCaptionsKey, @(requested), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, double))original)(self, _cmd, YTMACEDeskCaptionPadding(self, requested));
}

// The posture changes without YouTube setting the padding again, so the
// player's and the controls' layout send YouTube's last value back through
// the setter above.
static void YTMACEFitCaptionPadding(id target) {
    if (YTMACEOrigSetCaptionPadding[YTMACECaptionIndex(target)] == NULL ||
        ![target respondsToSelector:NSSelectorFromString(@"captionsBottomPadding")]) {
        return;
    }
    const double current = [[target valueForKey:@"captionsBottomPadding"] doubleValue];
    NSNumber *requested = objc_getAssociatedObject(target, YTMACEDeskCaptionsKey);
    const double base = requested != nil ? requested.doubleValue : current;
    const double wanted = YTMACEDeskCaptionPadding(target, base);
    if (fabs(current - wanted) < 0.5) return;
    YTMACEDebugLog(@"duo-desk", @"captions padding %@ %.0f -> %.0f", NSStringFromClass([target class]), current, wanted);
    [target setValue:@(base) forKey:@"captionsBottomPadding"];
}

static void YTMACEDuoDeskFitCaptions(UIView *view) {
    if (!DUOIsDuo()) return;
    UIView *overlay = YTMACEFindView(YTMACEEnclosingPlayer(view), @"YTVRCaptionOverlayView", 3);
    if (overlay == nil) return;
    YTMACEFitCaptionPadding(overlay);
    UIResponder *controller = YTMACEResponderOfClass(overlay.nextResponder, @"YTVRCaptionOverlayViewController");
    if (controller != nil) YTMACEFitCaptionPadding(controller);
}

#pragma mark - Scrub preview

// While scrubbing, YouTube shows the frame under the finger in a big board
// overlay the size of the whole player, which centers it across the crease.
// While the split applies, a full-player frame becomes the half above the
// crease, where the video is.
static CGRect YTMACEBigBoardFrame(UIView *view, CGRect frame) {
    UIView *player = YTMACEEnclosingPlayer(view.superview);
    if (player == nil) return frame;
    CGRect fold = YTMACEDeskFold(player);
    if (CGRectIsNull(fold)) return frame;
    CGRect full = [player convertRect:player.bounds toView:view.superview];
    if (CGRectGetHeight(frame) < CGRectGetHeight(full) - 1.0) return frame;
    return [player convertRect:CGRectMake(0.0, 0.0, CGRectGetWidth(player.bounds), CGRectGetMinY(fold))
                        toView:view.superview];
}

static IMP YTMACEOrigBigBoardSetFrame;
static IMP YTMACEOrigBigBoardLayout;

static void YTMACEBigBoardSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    ((void (*)(id, SEL, CGRect))YTMACEOrigBigBoardSetFrame)(self, _cmd, YTMACEBigBoardFrame(self, frame));
}

static void YTMACEBigBoardLayout(UIView *self, SEL _cmd) {
    // The posture can change without YouTube setting the frame again.
    CGRect frame = YTMACEBigBoardFrame(self, self.frame);
    if (!CGRectEqualToRect(frame, self.frame)) {
        ((void (*)(id, SEL, CGRect))YTMACEOrigBigBoardSetFrame)(self, @selector(setFrame:), frame);
    }
    ((void (*)(id, SEL))YTMACEOrigBigBoardLayout)(self, _cmd);
}

#pragma mark - Controls

static const void *YTMACEDeskScrimKey = &YTMACEDeskScrimKey;

// YouTube darkens the video under its controls with a gradient scrim the size
// of the whole player (the overlay's _backgroundView), dark at the top where
// its top row sits. In the laptop layout that row is below the crease and the
// controls stay up, so the scrim would dim the picture for good. It is hidden
// while the split applies (YouTube only animates its alpha) and shown again
// after.
static void YTMACEDeskFitScrim(UIView *player, BOOL split) {
    if (!split && objc_getAssociatedObject(player, YTMACEDeskScrimKey) == nil) return;
    UIView *overlay = YTMACEFindView(player, @"YTMainAppVideoPlayerOverlayView", 3);
    Ivar ivar = overlay != nil ? class_getInstanceVariable(object_getClass(overlay), "_backgroundView") : NULL;
    id scrim = ivar != NULL && ivar_getTypeEncoding(ivar)[0] == '@' ? object_getIvar(overlay, ivar) : nil;
    if (![scrim isKindOfClass:UIView.class]) return;
    [scrim setHidden:split];
    YTMACEDebugLog(@"duo-desk", @"controls scrim %@", split ? @"hidden" : @"restored");
    objc_setAssociatedObject(player, YTMACEDeskScrimKey, split ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The controls stay up while the split applies (the panel replaces them, and
// YouTube's own stay up for the cases where it steps aside, such as an ad).
// YouTube's overlay controller hides them with a timed action it
// starts whenever it shows them (and restarts on interaction), and a tap on
// the video toggles them. While the split applies the timed action is
// stopped as soon as it starts, and a tap only shows them.
static IMP YTMACEOrigShowPlayerControls;
static IMP YTMACEOrigResetAutoHide;
static IMP YTMACEOrigResetAutoHideAfterDelay;
static IMP YTMACEOrigBackgroundTap;

static BOOL YTMACEDeskControllerSplit(UIViewController *controller) {
    if (!YTMACEFeatureEnabled(YTMACEDuoDeskSplitKey)) return NO;
    UIView *player = YTMACEEnclosingPlayer(controller.isViewLoaded ? controller.view : nil);
    return player != nil && !CGRectIsNull(YTMACEDeskFold(player));
}

static void YTMACEStopAutoHide(id controller) {
    SEL stop = NSSelectorFromString(@"stopPlayerControlsAutohideTimedAction");
    if ([controller respondsToSelector:stop]) ((void (*)(id, SEL))objc_msgSend)(controller, stop);
}

static void YTMACEShowPlayerControls(UIViewController *self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))YTMACEOrigShowPlayerControls)(self, _cmd, animated);
    if (YTMACEDeskControllerSplit(self)) YTMACEStopAutoHide(self);
}

static void YTMACEResetAutoHide(UIViewController *self, SEL _cmd) {
    if (YTMACEDeskControllerSplit(self)) {
        YTMACEStopAutoHide(self);
        return;
    }
    ((void (*)(id, SEL))YTMACEOrigResetAutoHide)(self, _cmd);
}

static void YTMACEResetAutoHideAfterDelay(UIViewController *self, SEL _cmd, double delay) {
    if (YTMACEDeskControllerSplit(self)) {
        YTMACEStopAutoHide(self);
        return;
    }
    ((void (*)(id, SEL, double))YTMACEOrigResetAutoHideAfterDelay)(self, _cmd, delay);
}

static void YTMACEBackgroundTap(UIViewController *self, SEL _cmd) {
    if (YTMACEDeskControllerSplit(self)) {
        SEL show = NSSelectorFromString(@"showPlayerControlsAnimated:");
        ((void (*)(id, SEL, BOOL))objc_msgSend)(self, show, YES);
        return;
    }
    ((void (*)(id, SEL))YTMACEOrigBackgroundTap)(self, _cmd);
}

// Shows the controls when the split starts, if YouTube had already hidden
// them; the hook above then stops the auto-hide.
static void YTMACEDeskShowControls(UIView *player) {
    UIView *overlay = YTMACEFindView(player, @"YTMainAppVideoPlayerOverlayView", 3);
    UIResponder *controller = YTMACEResponderOfClass(overlay, @"YTMainAppVideoPlayerOverlayViewController");
    SEL show = NSSelectorFromString(@"showPlayerControlsAnimated:");
    if (YTMACEOrigShowPlayerControls == NULL || ![controller respondsToSelector:show]) return;
    YTMACEDebugLog(@"duo-desk", @"controls shown for the split");
    ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, show, YES);
}

// Top of YouTube's progress bar in `view`'s coordinates, or the view's bottom.
static CGFloat YTMACEPlayerBarTop(UIView *view) {
    UIView *overlay = view.superview;
    for (UIView *sibling in overlay.subviews) {
        if ([NSStringFromClass(sibling.class) isEqualToString:@"YTInlinePlayerBarContainerView"] && !sibling.hidden) {
            return CGRectGetMinY([overlay convertRect:sibling.frame toView:view]);
        }
    }
    return CGRectGetMaxY(view.bounds);
}

// Called last from OverlayButtonHost.mm's layoutSubviews hook on the controls
// overlay (YTMACE hooks a method once).
void YTMACEDuoDeskControlsLayout(UIView *self) {
    if (!DUOIsDuo()) return;
    DUOObserveHinge(self);
    YTMACEDuoDeskFitCaptions(self);
    CGRect fold = YTMACEDeskFold(self);
    if (CGRectIsNull(fold)) return;
    // YouTube lays these out again on its next pass, so they are moved on
    // every pass while the posture lasts.
    CGFloat lowerTop = CGRectGetMaxY(fold);
    CGFloat lowerBottom = MAX(lowerTop + 60.0, YTMACEPlayerBarTop(self));
    CGFloat middle = CGRectGetMidY(self.bounds);
    // The top row and title move just below the crease; the play row is then
    // centered in the space left between them and the progress bar.
    CGFloat contentTop = lowerTop;
    NSMutableArray<UIView *> *playRow = [NSMutableArray array];
    for (UIView *subview in self.subviews) {
        CGRect frame = subview.frame;
        BOOL fullSize = CGRectGetWidth(frame) >= CGRectGetWidth(self.bounds) &&
                        CGRectGetHeight(frame) >= CGRectGetHeight(self.bounds);
        if (CGRectIsEmpty(frame) || fullSize) {
            continue;
        }
        if (CGRectGetMinY(frame) >= lowerTop) continue;
        if (fabs(CGRectGetMidY(frame) - middle) < 80.0) {
            [playRow addObject:subview];
        } else if (CGRectGetMaxY(frame) <= CGRectGetMinY(fold)) {
            frame.origin.y += lowerTop;
            subview.frame = frame;
            if (!subview.hidden && subview.alpha > 0.01) {
                contentTop = MAX(contentTop, CGRectGetMaxY(frame));
            }
        }
    }
    if (contentTop > lowerBottom - 60.0) contentTop = lowerTop;
    for (UIView *subview in playRow) {
        CGRect frame = subview.frame;
        frame.origin.y = (contentTop + lowerBottom - CGRectGetHeight(frame)) * 0.5;
        subview.frame = frame;
    }
}

void YTMACEInstallDuoDeskPlayerHooks(void) {
    if (!DUOIsDuo()) return;
    YTMACEInstallDuoDeskPanelHooks();
    NSString *overlayController = @"YTMainAppVideoPlayerOverlayViewController";
    if ([NSClassFromString(overlayController)
            instancesRespondToSelector:NSSelectorFromString(@"stopPlayerControlsAutohideTimedAction")]) {
        YTMACEInstallInstanceHook(overlayController, @"showPlayerControlsAnimated:",
                                  (IMP)YTMACEShowPlayerControls, &YTMACEOrigShowPlayerControls);
        YTMACEInstallInstanceHook(overlayController, @"resetAutoHideTimer",
                                  (IMP)YTMACEResetAutoHide, &YTMACEOrigResetAutoHide);
        YTMACEInstallInstanceHook(overlayController, @"resetAutoHideTimerAfterDelay:",
                                  (IMP)YTMACEResetAutoHideAfterDelay, &YTMACEOrigResetAutoHideAfterDelay);
        YTMACEInstallInstanceHook(overlayController, @"updateControlsVisibilityOnBackgroundTap",
                                  (IMP)YTMACEBackgroundTap, &YTMACEOrigBackgroundTap);
    }
    YTMACEInstallInstanceHook(@"YTBigBoardOverlayView", @"setFrame:",
                              (IMP)YTMACEBigBoardSetFrame, &YTMACEOrigBigBoardSetFrame);
    if (YTMACEOrigBigBoardSetFrame != NULL) {
        YTMACEInstallInstanceHook(@"YTBigBoardOverlayView", @"layoutSubviews",
                                  (IMP)YTMACEBigBoardLayout, &YTMACEOrigBigBoardLayout);
    }
    NSArray<NSString *> *captionClasses = @[@"YTVRCaptionOverlayView", @"YTVRCaptionOverlayViewController"];
    for (NSUInteger index = 0; index < captionClasses.count; index++) {
        Method method = class_getInstanceMethod(NSClassFromString(captionClasses[index]),
                                                NSSelectorFromString(@"setCaptionsBottomPadding:"));
        char type[8] = {0};
        if (method != NULL) method_getArgumentType(method, 2, type, sizeof(type));
        // Only a double setter is handled, as on the YouTube versions checked.
        if (type[0] != 'd') continue;
        const BOOL hooked = YTMACEInstallInstanceHook(captionClasses[index], @"setCaptionsBottomPadding:",
                                                      (IMP)YTMACESetCaptionPadding, &YTMACEOrigSetCaptionPadding[index]);
        YTMACEDebugLog(@"duo-desk", @"captions hook %@ %@", captionClasses[index], hooked ? @"installed" : @"failed");
    }
}
