#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "DuoKit.h"

// In landscape fullscreen, YouTube sizes the video to the whole screen, so a
// wide video (about 2:1 and up) runs under the notch or Dynamic Island. This
// narrows the video view to the safe area while it would be covered. On the
// iPhone Duo's outer screen the camera is inside the picture instead, and the
// video moves clear of it. Zooming to fill still fills the whole screen.

static NSString *const YTMACENotchSafeKey = @"YTMACE.Preference.Player.NotchSafeVideo";

// iPhone Duo: on the outer screen the camera sits inside a fullscreen picture,
// whatever the video's shape (measured in landscape: 37 x 37 pt, 29 pt from
// two edges of a 678 x 466 player). With this on, a picture the camera would
// cover moves clear of it, and shrinks only when moving is not enough. The
// inner screen's camera is under the display, so nothing changes there: this
// acts only where UIKit reports the camera over the player.
static NSString *const YTMACECameraHoleKey = @"YTMACE.Preference.Player.DuoAvoidCameraHole";

static BOOL YTMACEAvoidsCameraHole(void) {
    return DUOIsDuo() && YTMACEFeatureEnabled(YTMACECameraHoleKey);
}

// Whether either setting that moves the video is on.
static BOOL YTMACEFitsVideo(void) {
    return YTMACEFeatureEnabled(YTMACENotchSafeKey) || YTMACEAvoidsCameraHole();
}

// The safe area is wider than the notch itself; this much of it is still
// clear of the Dynamic Island, so the video can use it.
static const CGFloat YTMACENotchSlack = 21.5;

static IMP OriginalPlayerLayout;
static IMP OriginalPlayerSetAspectRatio;
static IMP OriginalFreeZoomPinch;
static IMP OriginalFreeZoomSnapLabel;
static IMP OriginalHAMPinchBegan;
static IMP OriginalAVPinchBegan;

static char YTMACEAspectKey;
static char YTMACEBaseFrameKey;
static char YTMACEFittedKey;

// Set while the user has zoomed with a pinch. Cleared when YouTube snaps back
// to the original size or a new video starts.
static BOOL YTMACEUserZoomed;
static __weak UIView *YTMACEActivePlayer;

static id YTMACENotchValue(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static BOOL YTMACENotchBool(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTMACEFramesMatch(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) < 0.5 && fabs(a.origin.y - b.origin.y) < 0.5 &&
        fabs(a.size.width - b.size.width) < 0.5 && fabs(a.size.height - b.size.height) < 0.5;
}

static UIView *YTMACEPlayerForVideo(UIView *video) {
    UIView *view = video.superview;
    for (int depth = 0; view != nil && depth < 3; depth++, view = view.superview) {
        if ([NSStringFromClass(view.class) isEqualToString:@"YTPlayerView"]) return view;
    }
    return nil;
}

// The camera's area in `view`'s coordinates, from the occlusion regions UIKit
// reports (iOS 27.1, reached by name), or CGRectNull where there is none over
// `view`. A region's frame takes in the touch margin around the camera; its
// margins give the camera itself. With several regions the smallest is the
// camera: the others are the status items, which fullscreen hides.
static CGRect YTMACECameraHole(UIView *view) {
    Class kindClass = NSClassFromString(@"UIViewReservedRegionKind");
    SEL kindSelector = NSSelectorFromString(@"occlusionRegionKind");
    SEL regionsSelector = NSSelectorFromString(@"reservedRegionsOfKind:");
    SEL marginsSelector = NSSelectorFromString(@"margins");
    if (view == nil || kindClass == Nil || ![kindClass respondsToSelector:kindSelector] ||
        ![view respondsToSelector:regionsSelector]) {
        return CGRectNull;
    }
    id kind = ((id (*)(id, SEL))objc_msgSend)(kindClass, kindSelector);
    NSArray *regions = ((NSArray *(*)(id, SEL, id))objc_msgSend)(view, regionsSelector, kind);
    CGRect hole = CGRectNull;
    for (id region in regions) {
        if (![region respondsToSelector:@selector(frame)]) continue;
        CGRect frame = ((CGRect (*)(id, SEL))objc_msgSend)(region, @selector(frame));
        if ([region respondsToSelector:marginsSelector]) {
            UIEdgeInsets margins = ((UIEdgeInsets (*)(id, SEL))objc_msgSend)(region, marginsSelector);
            CGRect camera = UIEdgeInsetsInsetRect(frame, margins);
            if (!CGRectIsEmpty(camera)) frame = camera;
        }
        if (CGRectIsEmpty(frame) || !CGRectIntersectsRect(frame, view.bounds)) continue;
        if (CGRectIsNull(hole) || frame.size.width * frame.size.height < hole.size.width * hole.size.height) {
            hole = frame;
        }
    }
    return hole;
}

// The largest picture of `aspect` that fits in `bounds`, in the middle.
static CGRect YTMACEPictureIn(CGRect bounds, double aspect) {
    CGFloat width = MIN(bounds.size.width, bounds.size.height * aspect);
    CGFloat height = width / aspect;
    return CGRectMake(CGRectGetMidX(bounds) - width / 2.0, CGRectGetMidY(bounds) - height / 2.0, width, height);
}

// Where the picture goes so that `hole` is not over it: `bounds` when the
// picture in the middle is already clear, otherwise the largest picture that
// fits beside, above or below the hole, as near the middle as that part of
// the screen lets it be. Pure geometry, in one coordinate space.
static CGRect YTMACEFrameClearOfHole(CGRect bounds, CGRect hole, double aspect) {
    if (CGRectIsNull(hole) || aspect <= 0.0 || CGRectIsEmpty(bounds)) return bounds;
    CGRect middle = YTMACEPictureIn(bounds, aspect);
    if (!CGRectIntersectsRect(middle, hole)) return bounds;
    const CGFloat left = CGRectGetMinX(bounds), right = CGRectGetMaxX(bounds);
    const CGFloat top = CGRectGetMinY(bounds), bottom = CGRectGetMaxY(bounds);
    const CGRect parts[4] = {
        CGRectMake(left, top, CGRectGetMinX(hole) - left, bounds.size.height),
        CGRectMake(CGRectGetMaxX(hole), top, right - CGRectGetMaxX(hole), bounds.size.height),
        CGRectMake(left, top, bounds.size.width, CGRectGetMinY(hole) - top),
        CGRectMake(left, CGRectGetMaxY(hole), bounds.size.width, bottom - CGRectGetMaxY(hole)),
    };
    CGRect best = CGRectZero;
    for (int index = 0; index < 4; index++) {
        CGRect part = parts[index];
        if (part.size.width <= 0.0 || part.size.height <= 0.0) continue;
        CGRect picture = YTMACEPictureIn(part, aspect);
        if (picture.size.width <= best.size.width) continue;
        // As near the screen's middle as this part allows.
        picture.origin.x = MIN(MAX(CGRectGetMidX(bounds) - picture.size.width / 2.0, CGRectGetMinX(part)),
                               CGRectGetMaxX(part) - picture.size.width);
        picture.origin.y = MIN(MAX(CGRectGetMidY(bounds) - picture.size.height / 2.0, CGRectGetMinY(part)),
                               CGRectGetMaxY(part) - picture.size.height);
        best = picture;
    }
    return CGRectIsEmpty(best) ? bounds : best;
}

// The frame to use instead of the one YouTube gives the video, or the same
// frame when the video isn't covered.
static CGRect YTMACENotchFrame(UIView *player, UIView *video, CGRect base) {
    const BOOL notch = YTMACEFeatureEnabled(YTMACENotchSafeKey);
    const BOOL camera = YTMACEAvoidsCameraHole();
    if (player == nil || (!notch && !camera)) return base;
    UIWindow *window = player.window;
    if (window == nil || YTMACEUserZoomed || YTMACENotchBool(player, @"zoomToFill") ||
        !CGAffineTransformIsIdentity(video.transform)) {
        return base;
    }
    CGRect inWindow = [player convertRect:player.bounds toView:nil];
    double aspect = [objc_getAssociatedObject(player, &YTMACEAspectKey) doubleValue];
    // Fullscreen only: with a side panel open the player is narrower.
    if (!YTMACEFramesMatch(inWindow, window.bounds) || aspect <= 0.0 || base.size.height <= 0.0) {
        return base;
    }
    // YouTube zooms by growing this frame; only the normal, unzoomed frame
    // fills the player exactly.
    UIView *container = video.superview;
    if (container == nil || !YTMACEFramesMatch(base, container.bounds)) return base;
    if (camera) {
        // The Duo's camera, whichever way the phone is held: the picture moves
        // clear of it.
        CGRect hole = YTMACECameraHole(player);
        if (!CGRectIsNull(hole)) {
            hole = [container convertRect:hole fromView:player];
            CGRect clear = YTMACEFrameClearOfHole(base, hole, aspect);
            static CGRect logged;
            if (!YTMACEFramesMatch(clear, logged)) {
                logged = clear;
                YTMACEDebugLog(@"notch", @"camera hole=%@ in %@ aspect=%.3f video=%@",
                               NSStringFromCGRect(hole), NSStringFromCGRect(base), aspect,
                               NSStringFromCGRect(clear));
            }
            return clear;
        }
    }
    UIEdgeInsets safe = player.safeAreaInsets;
    CGFloat side = MAX(safe.left, safe.right);
    // The notch is beside the picture in landscape only.
    if (!notch || player.bounds.size.width <= player.bounds.size.height || side <= 0.0) return base;
    CGFloat width = base.size.width - 2.0 * side + YTMACENotchSlack;
    CGFloat shown = MIN(base.size.width, aspect * base.size.height);
    if (shown <= width + 0.5) return base;
    return CGRectMake(CGRectGetMidX(base) - width / 2.0, base.origin.y, width, base.size.height);
}

static NSMapTable<Class, NSValue *> *YTMACEVideoSetFrameOriginals;

static void YTMACEVideoSetFrame(UIView *video, SEL selector, CGRect frame) {
    IMP original = NULL;
    for (Class cls = object_getClass(video); cls != Nil && original == NULL; cls = class_getSuperclass(cls)) {
        original = (IMP)[[YTMACEVideoSetFrameOriginals objectForKey:cls] pointerValue];
    }
    if (original == NULL) return;
    UIView *player = YTMACEPlayerForVideo(video);
    CGRect adjusted = YTMACENotchFrame(player, video, frame);
    BOOL fitted = !YTMACEFramesMatch(adjusted, frame);
    BOOL wasFitted = objc_getAssociatedObject(video, &YTMACEFittedKey) != nil;
    objc_setAssociatedObject(video, &YTMACEBaseFrameKey, [NSValue valueWithCGRect:frame],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(video, &YTMACEFittedKey, fitted ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (fitted) YTMACEActivePlayer = player;
    if (fitted != wasFitted) {
        YTMACEDebugLog(@"notch", @"%@ video frame=%@ base=%@", fitted ? @"fitted" : @"restored",
                       NSStringFromCGRect(adjusted), NSStringFromCGRect(frame));
    }
    ((void (*)(id, SEL, CGRect))original)(video, selector, adjusted);
}

// Hooks setFrame: on the class YouTube uses for the video, the first time it
// shows up. YouTube sets that frame from more than one place.
static void YTMACEHookVideoClass(Class cls) {
    if (cls == Nil) return;
    if (YTMACEVideoSetFrameOriginals == nil) {
        YTMACEVideoSetFrameOriginals = [NSMapTable strongToStrongObjectsMapTable];
    }
    if ([YTMACEVideoSetFrameOriginals objectForKey:cls] != nil) return;
    SEL selector = @selector(setFrame:);
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL) return;
    IMP original = method_getImplementation(method);
    if (!class_addMethod(cls, selector, (IMP)YTMACEVideoSetFrame, method_getTypeEncoding(method))) {
        Method own = class_getInstanceMethod(cls, selector);
        if (method_getImplementation(own) == (IMP)YTMACEVideoSetFrame) return;
        method_setImplementation(own, (IMP)YTMACEVideoSetFrame);
    }
    [YTMACEVideoSetFrameOriginals setObject:[NSValue valueWithPointer:(const void *)original] forKey:cls];
    YTMACEDebugLog(@"notch", @"hooked %@", NSStringFromClass(cls));
}

// Runs the video's frame through the check again, from the frame YouTube
// last gave it.
static void YTMACERefitVideo(UIView *player) {
    UIView *video = YTMACENotchValue(player, @"renderingView");
    if (![video isKindOfClass:UIView.class]) return;
    YTMACEHookVideoClass(object_getClass(video));
    NSValue *base = objc_getAssociatedObject(video, &YTMACEBaseFrameKey);
    video.frame = base != nil ? base.CGRectValue : video.frame;
}

// iPhone Duo player layout (DuoDeskPlayer.mm). It shares this hook because
// YTMACE hooks a method once, and runs last so the laptop-posture split sets
// the final video frame.
void YTMACEDuoPlayerLayout(UIView *player);

static NSString *const YTMACEAmbientOffKey = @"YTMACE.Preference.Player.AmbientDisabled";
static char YTMACEAmbientOffAppliedKey;

// Ambient mode: YouTube tints the space around the video to match it. Painting
// the player's views black covers that tint. Undone once when turned off.
static void YTMACEApplyAmbientOff(UIView *player) {
    const BOOL off = YTMACEFeatureEnabled(YTMACEAmbientOffKey);
    const BOOL applied = objc_getAssociatedObject(player, &YTMACEAmbientOffAppliedKey) != nil;
    if (!off && !applied) return;
    UIView *container = nil;
    @try {
        container = [player valueForKey:@"renderingViewContainer"];
    } @catch (__unused NSException *exception) {
    }
    UIView *video = YTMACENotchValue(player, @"renderingView");
    UIColor *color = off ? UIColor.blackColor : nil;
    player.backgroundColor = UIColor.blackColor;
    if ([container isKindOfClass:UIView.class]) container.backgroundColor = color;
    if ([video isKindOfClass:UIView.class]) video.backgroundColor = color;
    if (off != applied) {
        objc_setAssociatedObject(player, &YTMACEAmbientOffAppliedKey, off ? @YES : nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        YTMACEDebugLog(@"ambient", @"%@ container=%@ video=%@", off ? @"off" : @"restored",
                       NSStringFromClass(container.class), NSStringFromClass(video.class));
    }
}

static void YTMACEPlayerLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalPlayerLayout)(receiver, selector);
    YTMACEApplyAmbientOff(receiver);
    if (YTMACEFitsVideo() || YTMACEVideoSetFrameOriginals.count != 0) {
        YTMACERefitVideo(receiver);
    }
    YTMACEDuoPlayerLayout(receiver);
}

static void YTMACEPlayerSetAspectRatio(UIView *receiver, SEL selector, CGFloat aspectRatio) {
    ((void (*)(id, SEL, CGFloat))OriginalPlayerSetAspectRatio)(receiver, selector, aspectRatio);
    NSNumber *previous = objc_getAssociatedObject(receiver, &YTMACEAspectKey);
    if (previous == nil || fabs(previous.doubleValue - aspectRatio) > 0.001) {
        // A new video starts at its normal size.
        YTMACEUserZoomed = NO;
    }
    objc_setAssociatedObject(receiver, &YTMACEAspectKey, @(aspectRatio),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [receiver setNeedsLayout];
}

static void YTMACEStartUserZoom(void) {
    if (YTMACEUserZoomed) return;
    YTMACEUserZoomed = YES;
    UIView *player = YTMACEActivePlayer;
    if (player != nil) YTMACERefitVideo(player);
}

static void YTMACEFreeZoomPinch(id receiver, SEL selector, id recognizer) {
    if (YTMACEFitsVideo()) YTMACEStartUserZoom();
    ((void (*)(id, SEL, id))OriginalFreeZoomPinch)(receiver, selector, recognizer);
}

static void YTMACEFreeZoomSnapLabel(id receiver, SEL selector, NSInteger state) {
    if (state == 0 && YTMACEUserZoomed) {
        // Back to the original size.
        YTMACEUserZoomed = NO;
        UIView *player = YTMACEActivePlayer;
        if (player != nil) YTMACERefitVideo(player);
    }
    ((void (*)(id, SEL, NSInteger))OriginalFreeZoomSnapLabel)(receiver, selector, state);
}

static void YTMACEHAMPinchBegan(id receiver, SEL selector) {
    if (YTMACEFitsVideo()) YTMACEStartUserZoom();
    ((void (*)(id, SEL))OriginalHAMPinchBegan)(receiver, selector);
}

static void YTMACEAVPinchBegan(id receiver, SEL selector) {
    if (YTMACEFitsVideo()) YTMACEStartUserZoom();
    ((void (*)(id, SEL))OriginalAVPinchBegan)(receiver, selector);
}

__attribute__((constructor)) static void YTMACEInstallNotchSafeVideo(void) {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPhone) return;
    YTMACEInstallInstanceHook(@"YTPlayerView", @"layoutSubviews",
                              (IMP)YTMACEPlayerLayout, &OriginalPlayerLayout);
    YTMACEInstallInstanceHook(@"YTPlayerView", @"setAspectRatio:",
                              (IMP)YTMACEPlayerSetAspectRatio, &OriginalPlayerSetAspectRatio);
    YTMACEInstallInstanceHook(@"YTVideoFreeZoomOverlayView", @"didRecognizePinch:",
                              (IMP)YTMACEFreeZoomPinch, &OriginalFreeZoomPinch);
    YTMACEInstallInstanceHook(@"YTVideoFreeZoomOverlayView", @"showLabelForSnapState:",
                              (IMP)YTMACEFreeZoomSnapLabel, &OriginalFreeZoomSnapLabel);
    YTMACEInstallInstanceHook(@"MLHAMSBDLSampleBufferRenderingView", @"handlePinchBegan",
                              (IMP)YTMACEHAMPinchBegan, &OriginalHAMPinchBegan);
    YTMACEInstallInstanceHook(@"MLAVPlayerLayerView", @"handlePinchBegan",
                              (IMP)YTMACEAVPinchBegan, &OriginalAVPinchBegan);
}
