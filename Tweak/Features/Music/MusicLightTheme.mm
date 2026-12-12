#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Light Theme for YouTube Music. Music still has YouTube's page style
// controller (and its light palette), just locked to dark; the rest is
// Music's near-black backgrounds, swapped for light ones as they're set.

static NSString * const YTMACEThemeKey = @"YTMACE.Preference.Music.Theme";

// Theme: 0 Dark, 1 Light, 2 Follow System. Decided once at launch, since
// Music doesn't redraw its own colors when iOS switches appearance.
BOOL YTMACEMusicLightThemeOn(void) {
    static BOOL light;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!YTMACEMasterEnabled()) return;
        NSInteger theme = [YTMACEPreferenceObject(YTMACEThemeKey) integerValue];
        if (theme == 1) light = YES;
        else if (theme == 2) light = UIScreen.mainScreen.traitCollection.userInterfaceStyle != UIUserInterfaceStyleDark;
    });
    return light;
}

#pragma mark - Page style

static IMP OriginalPageStyle;
static long long YTMACEPageStyle(id self, SEL _cmd) {
    if (YTMACEMusicLightThemeOn()) return 0;
    return ((long long (*)(id, SEL))OriginalPageStyle)(self, _cmd);
}

static IMP OriginalEffectivePageStyle;
static long long YTMACEEffectivePageStyle(id self, SEL _cmd, long long setting) {
    if (YTMACEMusicLightThemeOn()) return 0;
    return ((long long (*)(id, SEL, long long))OriginalEffectivePageStyle)(self, _cmd, setting);
}

#pragma mark - Colors

static BOOL YTMACEIsGray(UIColor *color, CGFloat *white, CGFloat *alpha) {
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) return NO;
    if (fabs(r - g) > 0.02 || fabs(g - b) > 0.02) return NO;
    if (white) *white = r;
    if (alpha) *alpha = a;
    return YES;
}

// Music's near-black surfaces become near-white, keeping their steps apart;
// faint white washes (chips, pressed states) become faint black ones.
UIColor *YTMACELightSurface(UIColor *color) {
    CGFloat white = 0, alpha = 0;
    if (!YTMACEIsGray(color, &white, &alpha)) return color;
    if (alpha >= 0.5 && white <= 0.25) return [UIColor colorWithWhite:1.0 - white * 0.6 alpha:alpha];
    if (alpha < 0.5 && alpha > 0.01 && white >= 0.8) return [UIColor colorWithWhite:0.0 alpha:alpha * 0.7];
    return color;
}

// White text and icons become near-black.
static UIColor *YTMACELightInk(UIColor *color) {
    CGFloat white = 0, alpha = 0;
    if (!YTMACEIsGray(color, &white, &alpha) || white < 0.6 || alpha < 0.05) return color;
    return [UIColor colorWithWhite:0.06 alpha:alpha];
}

// The Music logo: its red icon stays, the white wordmark after it turns black.
static UIImage *YTMACELightImage(UIImage *image) {
    static NSMapTable<UIImage *, UIImage *> *cache;
    static NSHashTable<UIImage *> *made;
    if (cache == nil) { cache = [NSMapTable weakToStrongObjectsMapTable]; made = [NSHashTable weakObjectsHashTable]; }
    if (image == nil || image.CGImage == NULL || [made containsObject:image]) return image;
    UIImage *done = [cache objectForKey:image];
    if (done != nil) return done;
    CGImageRef cg = image.CGImage;
    size_t width = CGImageGetWidth(cg), height = CGImageGetHeight(cg);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (ctx == NULL) return image;
    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cg);
    uint8_t *px = (uint8_t *)CGBitmapContextGetData(ctx);
    for (size_t y = 0; y < height; y++) {
        // The icon is the square at the start; only the wordmark after it changes.
        for (size_t x = height; x < width; x++) {
            uint8_t *p = px + (y * width + x) * 4;
            uint8_t a = p[3];
            if (a == 0) continue;
            int r = p[0], g = p[1], b = p[2];
            if (abs(r - g) < 24 && abs(g - b) < 24 && r > a * 6 / 10) { p[0] = p[1] = p[2] = (uint8_t)(a * 0.06); }
        }
    }
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (out == NULL) return image;
    done = [UIImage imageWithCGImage:out scale:image.scale orientation:image.imageOrientation];
    CGImageRelease(out);
    [cache setObject:done forKey:image];
    [made addObject:done];
    return done;
}

// Small icons drawn white in the image itself (cast, play): only when every
// visible pixel is a light gray, so artwork and avatars are left alone.
static BOOL YTMACEImageIsLightMono(UIImage *image) {
    static NSMapTable<UIImage *, NSNumber *> *cache;
    if (cache == nil) cache = [NSMapTable weakToStrongObjectsMapTable];
    NSNumber *known = [cache objectForKey:image];
    if (known != nil) return known.boolValue;
    BOOL mono = NO;
    CGImageRef cg = image.CGImage;
    if (cg != NULL) {
        const size_t side = 12;
        uint8_t px[side * side * 4];
        memset(px, 0, sizeof(px));
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(px, side, side, 8, side * 4, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(space);
        if (ctx != NULL) {
            CGContextDrawImage(ctx, CGRectMake(0, 0, side, side), cg);
            CGContextRelease(ctx);
            NSUInteger visible = 0, light = 0;
            for (size_t i = 0; i < side * side; i++) {
                uint8_t *p = px + i * 4;
                if (p[3] < 40) continue;
                visible++;
                int r = p[0] * 255 / p[3], g = p[1] * 255 / p[3], b = p[2] * 255 / p[3];
                if (abs(r - g) < 20 && abs(g - b) < 20 && r > 170) light++;
            }
            mono = visible > 0 && light == visible;
        }
    }
    [cache setObject:@(mono) forKey:image];
    return mono;
}

// Music's small icons are gray+alpha images; they show white on screen whatever
// their pixels say, so draw them again as dark RGBA images.
// An icon shape needs see-through pixels around it; opaque images are pictures.
static BOOL YTMACEImageHasClearPixels(CGImageRef cg) {
    const size_t side = 12;
    uint8_t px[side * side * 4];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, side, side, 8, side * 4, space,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (ctx == NULL) return NO;
    CGContextDrawImage(ctx, CGRectMake(0, 0, side, side), cg);
    CGContextRelease(ctx);
    NSUInteger clear = 0;
    for (size_t i = 0; i < side * side; i++) if (px[i * 4 + 3] < 40) clear++;
    return clear >= side * side / 4;
}

static UIImage *YTMACEDarkIconUnlocked(UIImage *image);
static UIImage *YTMACEDarkIcon(UIImage *image) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    @synchronized (lock) { return YTMACEDarkIconUnlocked(image); }
}

static const void *YTMACEKeepIconKey = &YTMACEKeepIconKey;

static UIImage *YTMACEDarkIconUnlocked(UIImage *image) {
    if (image != nil && objc_getAssociatedObject(image, YTMACEKeepIconKey) != nil) return nil;
    static NSMapTable<UIImage *, UIImage *> *cache;
    static NSHashTable<UIImage *> *made;
    if (cache == nil) { cache = [NSMapTable weakToStrongObjectsMapTable]; made = [NSHashTable weakObjectsHashTable]; }
    if (image == nil || [made containsObject:image]) return nil;
    UIImage *done = [cache objectForKey:image];
    if (done != nil) return done;
    CGImageRef cg = image.CGImage;
    // SF Symbols drawn white as-is (seek ±10): their bitmap is the bare black
    // glyph, so draw a copy to see the real color, and keep the symbol by tinting it.
    if (image.isSymbolImage && image.renderingMode == UIImageRenderingModeAlwaysOriginal &&
        image.size.width <= 48.0 && image.size.height <= 48.0) {
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        UIImage *drawn = [[[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format]
            imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) { [image drawInRect:(CGRect){CGPointZero, image.size}]; }];
        if (!YTMACEImageIsLightMono(drawn)) return nil;
        done = [image imageWithTintColor:[UIColor colorWithWhite:0.06 alpha:1.0] renderingMode:UIImageRenderingModeAlwaysOriginal];
        [cache setObject:done forKey:image];
        [made addObject:done];
        return done;
    }
    if (cg == NULL || image.size.width > 40.0 || image.size.height > 40.0) return nil;
    CGColorSpaceRef space = CGImageGetColorSpace(cg);
    CGImageAlphaInfo alphaInfo = CGImageGetAlphaInfo(cg);
    BOOL realAlpha = alphaInfo == kCGImageAlphaPremultipliedLast || alphaInfo == kCGImageAlphaPremultipliedFirst ||
                     alphaInfo == kCGImageAlphaLast || alphaInfo == kCGImageAlphaFirst || alphaInfo == kCGImageAlphaOnly;
    BOOL gray = space != NULL && CGColorSpaceGetModel(space) == kCGColorSpaceModelMonochrome && realAlpha;
    if (!gray && !YTMACEImageIsLightMono(image)) return nil;
    if (!YTMACEImageHasClearPixels(cg)) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = image.scale;
    UIImage *shape = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    done = [[[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format] imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0.06 alpha:1.0] setFill];
        [shape drawInRect:(CGRect){CGPointZero, image.size}];
        UIRectFillUsingBlendMode((CGRect){CGPointZero, image.size}, kCGBlendModeSourceIn);
    }];
    done = [done imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    [cache setObject:done forKey:image];
    [made addObject:done];
    return done;
}

static void YTMACELightInkTree(UIView *root) {
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        if ([v isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)v;
            for (NSNumber *state in @[@(UIControlStateNormal), @(UIControlStateHighlighted), @(UIControlStateSelected)]) {
                UIControlState value = state.unsignedIntegerValue;
                UIColor *title = [button titleColorForState:value];
                UIColor *ink = YTMACELightInk(title);
                if (title != nil && ink != title) [button setTitleColor:ink forState:value];
                // White icons set per state (bell, cast, play) come back on every layout.
                UIImage *image = [button imageForState:value];
                UIImage *dark = image.renderingMode == UIImageRenderingModeAlwaysTemplate ? nil : YTMACEDarkIcon(image);
                if (dark != nil) {
                    [button setImage:dark forState:value];
                } else if (image.renderingMode == UIImageRenderingModeAlwaysTemplate) {
                    UIColor *tint = YTMACELightInk(button.tintColor);
                    if (tint != button.tintColor) button.tintColor = tint;
                }
            }
        }
        if ([v isKindOfClass:UIView.class] && ![v isKindOfClass:UILabel.class] && v.tintColor != nil &&
            [v isKindOfClass:UIControl.class]) {
            UIColor *ink = YTMACELightInk(v.tintColor);
            if (ink != v.tintColor) v.tintColor = ink;
        }
        if ([v isKindOfClass:UILabel.class]) {
            UILabel *label = (UILabel *)v;
            UIColor *ink = YTMACELightInk(label.textColor);
            if (ink != label.textColor) label.textColor = ink;
            // Music's formatted labels carry their color in the string itself.
            NSAttributedString *text = label.attributedText;
            if (text.length != 0) {
                __block NSMutableAttributedString *changed = nil;
                [text enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, text.length) options:0
                              usingBlock:^(UIColor *color, NSRange range, __unused BOOL *stop) {
                    UIColor *dark = color ? YTMACELightInk(color) : nil;
                    if (dark == nil || dark == color) return;
                    if (changed == nil) changed = [text mutableCopy];
                    [changed addAttribute:NSForegroundColorAttributeName value:dark range:range];
                }];
                if (changed != nil) label.attributedText = changed;
            }
        } else if ([v isKindOfClass:UIImageView.class]) {
            UIImageView *imageView = (UIImageView *)v;
            if (imageView.image.renderingMode == UIImageRenderingModeAlwaysTemplate) {
                UIColor *ink = YTMACELightInk(imageView.tintColor);
                if (ink != imageView.tintColor) imageView.tintColor = ink;
            } else if (imageView.image != nil && imageView.bounds.size.width <= 32.0 && YTMACEDarkIcon(imageView.image) != nil) {
                imageView.image = YTMACEDarkIcon(imageView.image);
            } else if (imageView.image != nil && imageView.bounds.size.width > imageView.bounds.size.height * 2.0 &&
                       imageView.bounds.size.width < 200.0) {
                UIImage *light = YTMACELightImage(imageView.image);
                if (light != imageView.image) imageView.image = light;
            }
        }
    }
}

// Inline icons drawn light on a black square (the Auto playlist pin) with no
// alpha: brightness becomes alpha, drawn in near-black.
static UIImage *YTMACEMaskFromBrightness(UIImage *image) {
    static NSMapTable<UIImage *, UIImage *> *cache;
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMapTable weakToStrongObjectsMapTable]; lock = [NSObject new]; });
    CGImageRef cg = image.CGImage;
    if (cg == NULL || image.size.width > 40.0 || image.size.height > 40.0) return nil;
    CGColorSpaceRef space = CGImageGetColorSpace(cg);
    if (space == NULL || CGColorSpaceGetModel(space) != kCGColorSpaceModelMonochrome) return nil;
    CGImageAlphaInfo alphaInfo = CGImageGetAlphaInfo(cg);
    if (alphaInfo != kCGImageAlphaNone && alphaInfo != kCGImageAlphaNoneSkipLast && alphaInfo != kCGImageAlphaNoneSkipFirst) return nil;
    @synchronized (lock) {
        UIImage *done = [cache objectForKey:image];
        if (done != nil) return done;
        size_t width = CGImageGetWidth(cg), height = CGImageGetHeight(cg);
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, width, gray, kCGImageAlphaNone);
        CGColorSpaceRelease(gray);
        if (ctx == NULL) return nil;
        CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cg);
        // Stretch the dim gray pin so its brightest pixel is full ink.
        uint8_t *px = (uint8_t *)CGBitmapContextGetData(ctx);
        uint8_t peak = 0;
        for (size_t i = 0; i < width * height; i++) if (px[i] > peak) peak = px[i];
        if (peak > 0) for (size_t i = 0; i < width * height; i++) px[i] = (uint8_t)MIN(255, px[i] * 255 / peak);
        CGImageRef mask = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        if (mask == NULL) return nil;
        // Brightness as a mask: CGImageMaskCreate paints where the mask is dark, so invert.
        CGFloat decode[] = {1.0, 0.0};
        CGImageRef inverted = CGImageMaskCreate(width, height, 8, 8, width, CGImageGetDataProvider(mask), decode, false);
        CGImageRelease(mask);
        if (inverted == NULL) return nil;
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = image.scale;
        format.opaque = NO;
        done = [[[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format] imageWithActions:^(UIGraphicsImageRendererContext *rc) {
            CGContextRef c = rc.CGContext;
            CGContextTranslateCTM(c, 0, image.size.height);
            CGContextScaleCTM(c, 1, -1);
            CGContextClipToMask(c, (CGRect){CGPointZero, image.size}, inverted);
            CGContextSetFillColorWithColor(c, [UIColor colorWithWhite:0.38 alpha:1.0].CGColor);
            CGContextFillRect(c, (CGRect){CGPointZero, image.size});
        }];
        CGImageRelease(inverted);
        done = [done imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        [cache setObject:done forKey:image];
        return done;
    }
}

#pragma mark - Elements (Texture nodes)

// Search, Library and Home cards are Texture nodes, not UIKit views: their
// text, icons and fills are set on the nodes, often off the main thread.
static NSAttributedString *YTMACELightText(NSAttributedString *text) {
    if (text.length == 0) return text;
    __block NSMutableAttributedString *changed = nil;
    [text enumerateAttribute:NSForegroundColorAttributeName inRange:NSMakeRange(0, text.length) options:0
                  usingBlock:^(UIColor *color, NSRange range, __unused BOOL *stop) {
        if (![color isKindOfClass:UIColor.class]) return;
        // Inline icons (the pin) take this color as a tint; leave them be.
        if ([text attribute:NSAttachmentAttributeName atIndex:range.location effectiveRange:NULL] != nil) return;
        UIColor *dark = YTMACELightInk(color);
        if (dark == color) return;
        if (changed == nil) changed = [text mutableCopy];
        [changed addAttribute:NSForegroundColorAttributeName value:dark range:range];
    }];
    [text enumerateAttribute:NSAttachmentAttributeName inRange:NSMakeRange(0, text.length) options:0
                  usingBlock:^(NSTextAttachment *attachment, NSRange range, __unused BOOL *stop) {
        if (![attachment isKindOfClass:NSTextAttachment.class] || attachment.image == nil) return;
        UIImage *clear = YTMACEMaskFromBrightness(attachment.image);
        if (clear == nil) return;
        NSTextAttachment *copy = [NSTextAttachment new];
        copy.image = clear;
        copy.bounds = attachment.bounds;
        if (changed == nil) changed = [text mutableCopy];
        [changed addAttribute:NSAttachmentAttributeName value:copy range:range];
    }];
    return changed ?: text;
}

static IMP OriginalImageNodeSetImage;
static void YTMACEImageNodeSetImage(id self, SEL _cmd, UIImage *image) {
    if (YTMACEMusicLightThemeOn() && [image isKindOfClass:UIImage.class]) {
        UIImage *dark = YTMACEDarkIcon(image);
        if (dark != nil) image = dark;
    }
    ((void (*)(id, SEL, id))OriginalImageNodeSetImage)(self, _cmd, image);
}

static IMP OriginalNodeSetBackground;
static void YTMACENodeSetBackground(id self, SEL _cmd, UIColor *color) {
    if (color != nil && YTMACEMusicLightThemeOn()) color = YTMACELightSurface(color);
    ((void (*)(id, SEL, id))OriginalNodeSetBackground)(self, _cmd, color);
}

#pragma mark - Player top bar

// The player's top bar sits on the artwork under a dark scrim, so it keeps
// its white icons and text.
static BOOL YTMACELightSkips(UIView *view) {
    static Class header;
    if (header == Nil) header = NSClassFromString(@"YTMPlayerHeaderView");
    for (UIView *v = view; v != nil; v = v.superview) {
        if (header != Nil && [v isKindOfClass:header]) return YES;
        if ([v.accessibilityIdentifier isEqualToString:@"ytmace.keepColors"]) return YES;
    }
    return NO;
}

static const void *YTMACELightOriginalsKey = &YTMACELightOriginalsKey;

// The value a setter gets: the light one, or the original inside the top bar.
// Originals are kept so views moved into the top bar later get them back.
static id YTMACELightPick(id view, SEL selector, id original, id light) {
    if (light == original || ![view isKindOfClass:UIView.class]) return light;
    if (YTMACELightSkips((UIView *)view)) return original;
    NSMutableDictionary *saved = objc_getAssociatedObject(view, YTMACELightOriginalsKey);
    if (saved == nil) {
        saved = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(view, YTMACELightOriginalsKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    saved[NSStringFromSelector(selector)] = original ?: NSNull.null;
    return light;
}

static void YTMACELightRestore(UIView *root) {
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        NSMutableDictionary *saved = objc_getAssociatedObject(v, YTMACELightOriginalsKey);
        if (saved.count == 0) continue;
        objc_setAssociatedObject(v, YTMACELightOriginalsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [saved enumerateKeysAndObjectsUsingBlock:^(NSString *name, id value, __unused BOOL *stop) {
            ((void (*)(id, SEL, id))objc_msgSend)(v, NSSelectorFromString(name), value == NSNull.null ? nil : value);
        }];
    }
}

static IMP OriginalHeaderLayoutLayer;
static void YTMACEHeaderLayoutLayer(UIView *self, SEL _cmd, CALayer *layer) {
    ((void (*)(id, SEL, id))OriginalHeaderLayoutLayer)(self, _cmd, layer);
    if (layer != self.layer || !YTMACEMusicLightThemeOn()) return;
    YTMACELightRestore(self);
    // The top bar lays out as the player opens and closes: refresh the clock color.
    UIViewController *root = self.window.rootViewController;
    [root setNeedsStatusBarAppearanceUpdate];
}

// The clock color follows the player opening and closing.
static BOOL YTMACEPlayerExpanded(UIView *root);
static IMP OriginalWatchLayoutLayer;
static void YTMACERefreshClock(UIWindow *window) {
    if (window == nil || !YTMACEMusicLightThemeOn()) return;
    static int last = -1;
    int expanded = YTMACEPlayerExpanded(window) ? 1 : 0;
    if (expanded == last) return;
    last = expanded;
    [window.rootViewController setNeedsStatusBarAppearanceUpdate];
}

static void YTMACEWatchLayoutLayer(UIView *self, SEL _cmd, CALayer *layer) {
    ((void (*)(id, SEL, id))OriginalWatchLayoutLayer)(self, _cmd, layer);
    if (layer != self.layer) return;
    YTMACERefreshClock(self.window);
    // The fade runs after layout; check again once it settles.
    __weak UIView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        YTMACERefreshClock(weakSelf.window);
    });
}

// Lyrics are drawn by Elements in fixed dark-theme colors (white lines, black
// fades). Inverting the lyrics view gives black lines and white fades on the
// light panel; its Share and Translate buttons are inverted back.
static id YTMACEInvertFilter(void) {
    Class filterClass = NSClassFromString(@"CAFilter");
    return filterClass ? ((id (*)(id, SEL, id))objc_msgSend)(filterClass, NSSelectorFromString(@"filterWithType:"), @"colorInvert") : nil;
}

static const void *YTMACEInvertedKey = &YTMACEInvertedKey;

static void YTMACESetInverted(UIView *view, BOOL inverted) {
    BOOL was = objc_getAssociatedObject(view, YTMACEInvertedKey) != nil;
    if (was == inverted) return;
    id filter = inverted ? YTMACEInvertFilter() : nil;
    if (inverted && filter == nil) return;
    view.layer.filters = inverted ? @[filter] : nil;
    objc_setAssociatedObject(view, YTMACEInvertedKey, inverted ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void YTMACELightLyrics(UIView *panel) {
    if (!YTMACEMusicLightThemeOn() || panel.window == nil) return;
    UIView *root = nil;
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSMutableArray<UIView *> *inverted = [NSMutableArray array];
    BOOL lyrics = NO;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:panel];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        [stack addObjectsFromArray:v.subviews];
        if (objc_getAssociatedObject(v, YTMACEInvertedKey) != nil) [inverted addObject:v];
        // Texture's views print as "<ELMCellNode-View: ...>"; their class is Texture's.
        if (![NSStringFromClass(v.class) hasPrefix:@"_AS"]) continue;
        NSString *text = v.description;
        if (root == nil && [text hasPrefix:@"<ELMCellNode-View"] && v.bounds.size.width >= panel.bounds.size.width - 1.0 &&
            v.bounds.size.height >= 300.0) root = v;
        if ([text containsString:@"timed_lyrics"]) lyrics = YES;
        if ([text containsString:@"_button>"] || [text containsString:@"elements.button>"]) [buttons addObject:v];
    }
    if (!lyrics || root == nil) {
        for (UIView *v in inverted) YTMACESetInverted(v, NO);
        return;
    }
    YTMACESetInverted(root, YES);
    for (UIView *button in buttons) YTMACESetInverted(button, YES);
}

static IMP OriginalPanelLayoutLayer;
static void YTMACEPanelLayoutLayer(UIView *self, SEL _cmd, CALayer *layer) {
    ((void (*)(id, SEL, id))OriginalPanelLayoutLayer)(self, _cmd, layer);
    if (layer != self.layer || !YTMACEMusicLightThemeOn()) return;
    YTMACELightLyrics(self);
    // Lyrics load after the panel lays out.
    __weak UIView *weakSelf = self;
    for (NSNumber *delay in @[@0.3, @1.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakSelf) YTMACELightLyrics(weakSelf);
        });
    }
}

// The "now playing" bars are a white Lottie. On a plain light row they're
// inverted to black; over a thumbnail (queue rows) they stay white.
static BOOL YTMACEOverImage(UIView *view) {
    UIView *row = view.superview;
    for (int depth = 0; depth < 3 && row != nil; depth++, row = row.superview) {
        for (UIView *sibling in row.subviews) {
            if (sibling == view || [view isDescendantOfView:sibling]) continue;
            if ([sibling isKindOfClass:UIImageView.class] && CGRectIntersectsRect([sibling convertRect:sibling.bounds toView:nil], [view convertRect:view.bounds toView:nil]) &&
                sibling.bounds.size.width >= 30.0) return YES;
        }
    }
    return NO;
}

static IMP OriginalIndicatorLayout;
static void YTMACEIndicatorLayout(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalIndicatorLayout)(self, _cmd);
    if (!YTMACEMusicLightThemeOn() || self.window == nil) return;
    YTMACESetInverted(self, !YTMACEOverImage(self));
}

// Elements' animated icons (the like thumb, the "now playing" dots) are white
// Lottie drawings; an invert filter turns them black and keeps their
// transparency. Over a thumbnail they stay white.
static void YTMACEInvertVector(UIView *view) {
    if (!YTMACEMusicLightThemeOn() || view.window == nil) return;
    YTMACESetInverted(view, !YTMACEOverImage(view));
}

static IMP OriginalVectorLayout;
static void YTMACEVectorLayout(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalVectorLayout)(self, _cmd);
    YTMACEInvertVector(self);
}

static IMP OriginalSwiftVectorLayout;
static void YTMACESwiftVectorLayout(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))OriginalSwiftVectorLayout)(self, _cmd);
    YTMACEInvertVector(self);
}

#pragma mark - UIKit text and icons

// UILabel setTextColor: is hooked by the tab bar code, which calls this.
UIColor *YTMACEMusicLightText(UILabel *label, UIColor *color) {
    if (color == nil || !YTMACEMusicLightThemeOn()) return color;
    return YTMACELightPick(label, @selector(setTextColor:), color, YTMACELightInk(color));
}

static IMP OriginalLabelSetAttributedText;
static void YTMACELabelSetAttributedText(UILabel *self, SEL _cmd, NSAttributedString *text) {
    if (YTMACEMusicLightThemeOn()) text = YTMACELightPick(self, _cmd, text, YTMACELightText(text));
    ((void (*)(id, SEL, id))OriginalLabelSetAttributedText)(self, _cmd, text);
}

static UIImage *YTMACEWhiteIcon(UIImage *image);
static BOOL YTMACEIsBigPlayButton(UIView *button);

static IMP OriginalImageViewSetImage;
static void YTMACEImageViewSetImage(UIImageView *self, SEL _cmd, UIImage *image) {
    if (YTMACEMusicLightThemeOn() && image != nil && YTMACEIsBigPlayButton(self.superview)) {
        ((void (*)(id, SEL, id))OriginalImageViewSetImage)(self, _cmd, YTMACEWhiteIcon(image));
        return;
    }
    if (YTMACEMusicLightThemeOn() && image != nil && image.renderingMode != UIImageRenderingModeAlwaysTemplate) {
        UIImage *dark = YTMACEDarkIcon(image);
        if (dark != nil) image = YTMACELightPick(self, _cmd, image, dark);
    }
    ((void (*)(id, SEL, id))OriginalImageViewSetImage)(self, _cmd, image);
}

static IMP OriginalImageViewSetTint;
static void YTMACEImageViewSetTint(UIView *self, SEL _cmd, UIColor *color) {
    if (color != nil && YTMACEMusicLightThemeOn()) color = YTMACELightPick(self, _cmd, color, YTMACELightInk(color));
    ((void (*)(id, SEL, id))OriginalImageViewSetTint)(self, _cmd, color);
}

// Subclasses that override the setters (Nimbus labels, Music's formatted
// labels) get their own hooks, each keeping its own original.
static void YTMACEHookColorSetter(NSString *cls, NSString *selector) {
    IMP *original = (IMP *)calloc(1, sizeof(IMP));
    SEL sel = NSSelectorFromString(selector);
    IMP imp = imp_implementationWithBlock(^(id self, UIColor *color) {
        if (color != nil && YTMACEMusicLightThemeOn()) color = YTMACELightPick(self, sel, color, YTMACELightInk(color));
        if (*original) ((void (*)(id, SEL, id))*original)(self, sel, color);
    });
    YTMACEInstallInstanceHook(cls, selector, imp, original);
}

static void YTMACEHookSurfaceSetter(NSString *cls, NSString *selector) {
    IMP *original = (IMP *)calloc(1, sizeof(IMP));
    SEL sel = NSSelectorFromString(selector);
    IMP imp = imp_implementationWithBlock(^(id self, UIColor *color) {
        // Elements already gives the light page's near-black (#0F0F0F, the
        // selected chip); only its dark-theme grays stay behind.
        CGFloat white = 0, alpha = 0;
        if ([color isKindOfClass:UIColor.class] && YTMACEMusicLightThemeOn() && YTMACEIsGray(color, &white, &alpha) && white >= 0.1)
            color = YTMACELightSurface(color);
        if (*original) ((void (*)(id, SEL, id))*original)(self, sel, color);
    });
    YTMACEInstallInstanceHook(cls, selector, imp, original);
}

static void YTMACEHookTextSetter(NSString *cls, NSString *selector) {
    IMP *original = (IMP *)calloc(1, sizeof(IMP));
    SEL sel = NSSelectorFromString(selector);
    IMP imp = imp_implementationWithBlock(^(id self, NSAttributedString *text) {
        if (YTMACEMusicLightThemeOn() && [text isKindOfClass:NSAttributedString.class])
            text = YTMACELightPick(self, sel, text, YTMACELightText(text));
        if (*original) ((void (*)(id, SEL, id))*original)(self, sel, text);
    });
    YTMACEInstallInstanceHook(cls, selector, imp, original);
}

// Album and playlist track numbers are Elements text in fixed white. Only
// bare numbers are recolored: other white node text sits on dark badges.
static IMP OriginalTextNodeSetText;
static void YTMACETextNodeSetText(id self, SEL _cmd, NSAttributedString *text) {
    if (YTMACEMusicLightThemeOn() && [text isKindOfClass:NSAttributedString.class] && text.length > 0 && text.length <= 3) {
        NSCharacterSet *nonDigits = NSCharacterSet.decimalDigitCharacterSet.invertedSet;
        if ([text.string rangeOfCharacterFromSet:nonDigits].location == NSNotFound) text = YTMACELightText(text);
    }
    ((void (*)(id, SEL, id))OriginalTextNodeSetText)(self, _cmd, text);
}

// Scrims over artwork (Speed dial titles) are pure black in dark and come out
// pure white with the light page style; fades into the page use the page
// color instead, so only pure white stops go back to black.
static IMP OriginalLinearColors;
static CFArrayRef YTMACELinearColors(id self, SEL _cmd) {
    CFArrayRef colors = ((CFArrayRef (*)(id, SEL))OriginalLinearColors)(self, _cmd);
    if (colors == NULL || !YTMACEMusicLightThemeOn()) return colors;
    CFIndex count = CFArrayGetCount(colors);
    NSMutableArray *changed = nil;
    // Playlist headers fade from a faint white haze to solid black; in light
    // they fade into the white page instead.
    if (count == 2) {
        CGFloat w0 = 0, a0 = 0, w1 = 0, a1 = 0;
        UIColor *top = [UIColor colorWithCGColor:(CGColorRef)CFArrayGetValueAtIndex(colors, 0)];
        UIColor *bottom = [UIColor colorWithCGColor:(CGColorRef)CFArrayGetValueAtIndex(colors, 1)];
        if (YTMACEIsGray(top, &w0, &a0) && YTMACEIsGray(bottom, &w1, &a1)
            && w0 >= 0.995 && a0 < 0.3 && w1 <= 0.005 && a1 >= 0.99) {
            NSArray *light = @[(__bridge id)top.CGColor,
                (__bridge id)[UIColor colorWithWhite:0.992941 alpha:1.0].CGColor];
            CFRelease(colors);
            return (CFArrayRef)CFBridgingRetain(light);
        }
    }
    for (CFIndex i = 0; i < count; i++) {
        CGColorRef color = (CGColorRef)CFArrayGetValueAtIndex(colors, i);
        UIColor *ui = [UIColor colorWithCGColor:color];
        CGFloat white = 0, alpha = 0;
        // Page fades on album and playlist headers: many stops of pure black
        // (a thumbnail's scrim has two); they fade to the white page instead.
        BOOL pageFade = count >= 8 && YTMACEIsGray(ui, &white, &alpha) && white <= 0.005;
        if (pageFade) {
            if (changed == nil) changed = [(__bridge NSArray *)colors mutableCopy];
            changed[i] = (__bridge id)[UIColor colorWithWhite:1.0 alpha:alpha].CGColor;
            continue;
        }
        if (YTMACEIsGray(ui, &white, &alpha) && white >= 0.995) {
            if (changed == nil) changed = [(__bridge NSArray *)colors mutableCopy];
            changed[i] = (__bridge id)[UIColor colorWithWhite:0.0 alpha:alpha].CGColor;
        }
    }
    if (changed == nil) return colors;
    // Music's caller releases the array it gets back (+1), so swap ownership.
    CFRelease(colors);
    return (CFArrayRef)CFBridgingRetain([changed copy]);
}

// Player and header fades use Music's page black (#030303); real scrims over
// video use pure black, so only the page color follows the light theme.
static IMP OriginalGradientSetColors;
static void YTMACEGradientSetColors(CAGradientLayer *self, SEL _cmd, NSArray *colors) {
    static Class scrim;
    if (scrim == Nil) scrim = NSClassFromString(@"YTMGradientScrimView");
    // The player's top scrim keeps its dark shade behind the white top bar.
    BOOL keep = scrim != Nil && [(NSObject *)self.delegate isKindOfClass:scrim];
    if (YTMACEMusicLightThemeOn() && colors.count != 0 && !keep) {
        NSMutableArray *changed = nil;
        for (NSUInteger i = 0; i < colors.count; i++) {
            CGColorRef color = (__bridge CGColorRef)colors[i];
            CGFloat white = 0, alpha = 0;
            if (!YTMACEIsGray([UIColor colorWithCGColor:color], &white, &alpha) || white < 0.005 || white > 0.2) continue;
            if (changed == nil) changed = [colors mutableCopy];
            changed[i] = (__bridge id)[UIColor colorWithWhite:1.0 - white * 0.6 alpha:alpha].CGColor;
        }
        if (changed != nil) {
            // Clear black stops fading into a now-white stop would leave a gray
            // band over the artwork; make them clear white instead.
            for (NSUInteger i = 0; i < changed.count; i++) {
                CGFloat white = 0, alpha = 0;
                if (YTMACEIsGray([UIColor colorWithCGColor:(__bridge CGColorRef)changed[i]], &white, &alpha) && alpha < 0.01)
                    changed[i] = (__bridge id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor;
            }
            colors = changed;
        }
    }
    ((void (*)(id, SEL, id))OriginalGradientSetColors)(self, _cmd, colors);
}

// The big play button is a white circle with a dark icon; on a white page it
// becomes a dark circle with a white icon.
static UIImage *YTMACEWhiteIcon(UIImage *image) {
    static NSMapTable<UIImage *, UIImage *> *cache;
    static NSHashTable<UIImage *> *made;
    if (cache == nil) { cache = [NSMapTable weakToStrongObjectsMapTable]; made = [NSHashTable weakObjectsHashTable]; }
    if (image == nil || [made containsObject:image]) return image;
    UIImage *done = [cache objectForKey:image];
    if (done != nil) return done;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = image.scale;
    format.opaque = NO;
    UIImage *shape = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    done = [[[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format] imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
        [UIColor.whiteColor setFill];
        [shape drawInRect:(CGRect){CGPointZero, image.size}];
        UIRectFillUsingBlendMode((CGRect){CGPointZero, image.size}, kCGBlendModeSourceIn);
    }];
    done = [done imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
    // Our white icon must not be darkened again by the image view hook.
    objc_setAssociatedObject(done, YTMACEKeepIconKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [cache setObject:done forKey:image];
    [made addObject:done];
    return done;
}

static void YTMACELightPlayButton(UIView *controls) {
    for (UIView *button in controls.subviews) {
        if (![button isKindOfClass:UIButton.class] || button.hidden) continue;
        if (button.bounds.size.width < 64.0) {
            // Seek ±10: white symbols set per state.
            UIButton *small = (UIButton *)button;
            for (NSNumber *state in @[@(UIControlStateNormal), @(UIControlStateHighlighted), @(UIControlStateSelected)]) {
                UIImage *image = [small imageForState:state.unsignedIntegerValue];
                UIImage *dark = image.renderingMode == UIImageRenderingModeAlwaysTemplate ? nil : YTMACEDarkIcon(image);
                if (dark != nil) [small setImage:dark forState:state.unsignedIntegerValue];
            }
            continue;
        }
        CGFloat white = 0, alpha = 0;
        BOOL light = YTMACEIsGray(button.backgroundColor, &white, &alpha) && white >= 0.9 && alpha >= 0.9;
        BOOL ours = objc_getAssociatedObject(button, @selector(YTMACELightPlayButton)) != nil;
        if (!light && !ours) continue;
        objc_setAssociatedObject(button, @selector(YTMACELightPlayButton), @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIColor *dark = [UIColor colorWithWhite:0.06 alpha:1.0];
        if (![button.backgroundColor isEqual:dark]) button.backgroundColor = dark;
        UIImageView *icon = ((UIButton *)button).imageView;
        UIImage *whiteIcon = YTMACEWhiteIcon(icon.image);
        if (icon.image != nil && icon.image != whiteIcon) icon.image = whiteIcon;
    }
}

static BOOL YTMACEIsBigPlayButton(UIView *button) {
    static Class controls;
    if (controls == Nil) controls = NSClassFromString(@"YTMPlayerControlsView");
    return controls != Nil && [button.superview isKindOfClass:controls] && button.bounds.size.width >= 64.0;
}

static IMP OriginalFloatingSetBackground;
static void YTMACEFloatingSetBackground(UIView *self, SEL _cmd, UIColor *color) {
    CGFloat white = 0, alpha = 0;
    if (YTMACEMusicLightThemeOn() && YTMACEIsBigPlayButton(self) && YTMACEIsGray(color, &white, &alpha) && white >= 0.9)
        color = [UIColor colorWithWhite:0.06 alpha:alpha];
    ((void (*)(id, SEL, id))OriginalFloatingSetBackground)(self, _cmd, color);
}

static IMP OriginalControlsLayoutLayer;
static void YTMACEControlsLayoutLayer(UIView *self, SEL _cmd, CALayer *layer) {
    ((void (*)(id, SEL, id))OriginalControlsLayoutLayer)(self, _cmd, layer);
    if (layer != self.layer || !YTMACEMusicLightThemeOn()) return;
    YTMACELightPlayButton(self);
    __weak UIView *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ if (weakSelf) YTMACELightPlayButton(weakSelf); });
}

// On layoutSublayersOfLayer: (layoutSubviews is already hooked for these by
// other features, and the hook helper keeps one hook per method).
static void YTMACEHookLightLayout(NSString *cls) {
    IMP *original = (IMP *)calloc(1, sizeof(IMP));
    SEL sel = @selector(layoutSublayersOfLayer:);
    IMP imp = imp_implementationWithBlock(^(UIView *self, CALayer *layer) {
        if (*original) ((void (*)(id, SEL, id))*original)(self, sel, layer);
        if (layer != self.layer) return;
        YTMACELightInkTree(self);
        // Buttons set their own colors again as they lay out; catch those too.
        __weak UIView *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ if (weakSelf) YTMACELightInkTree(weakSelf); });
    });
    BOOL ok = YTMACEInstallInstanceHook(cls, @"layoutSublayersOfLayer:", imp, original);
    YTMACEDebugLog(@"music", @"light ink %@ hook=%d", cls, ok);
}

static IMP OriginalSetBackground;
static void YTMACESetBackground(UIView *self, SEL _cmd, UIColor *color) {
    if (color != nil && YTMACEMusicLightThemeOn()) color = YTMACELightPick(self, _cmd, color, YTMACELightSurface(color));
    ((void (*)(id, SEL, id))OriginalSetBackground)(self, _cmd, color);
}

// The page header fades in a translucent black as it collapses under a held
// finger; white in light. Its class sets the color itself, so it's hooked directly.
static IMP OriginalHeaderSetBackground;
static void YTMACEHeaderSetBackground(UIView *self, SEL _cmd, UIColor *color) {
    CGFloat white = 0, alpha = 0;
    if (YTMACEMusicLightThemeOn() && YTMACEIsGray(color, &white, &alpha) && white <= 0.25)
        color = [UIColor colorWithWhite:1.0 - white * 0.6 alpha:alpha];
    ((void (*)(id, SEL, id))OriginalHeaderSetBackground)(self, _cmd, color);
}

// It also reaches the layer directly, so catch it there too.
static IMP OriginalLayerSetBackground;
static void YTMACELayerSetBackground(CALayer *self, SEL _cmd, CGColorRef color) {
    static Class flexibleHeader;
    if (flexibleHeader == Nil) flexibleHeader = NSClassFromString(@"MDCFlexibleHeaderView");
    UIColor *light = nil;
    if (color != NULL && flexibleHeader != Nil && YTMACEMusicLightThemeOn() &&
        [(NSObject *)self.delegate isKindOfClass:flexibleHeader]) {
        CGFloat white = 0, alpha = 0;
        if (YTMACEIsGray([UIColor colorWithCGColor:color], &white, &alpha) && white <= 0.25)
            light = [UIColor colorWithWhite:1.0 - white * 0.6 alpha:alpha];
    }
    ((void (*)(id, SEL, CGColorRef))OriginalLayerSetBackground)(self, _cmd, light ? light.CGColor : color);
}

// The header's scrolled shade (a dark translucent bevel) stays white in light.
static IMP OriginalBevelWithColor;
static id YTMACEBevelWithColor(id self, SEL _cmd, UIColor *color) {
    CGFloat white = 0, alpha = 0;
    if (YTMACEMusicLightThemeOn() && YTMACEIsGray(color, &white, &alpha) && white <= 0.3)
        color = [UIColor colorWithWhite:1.0 - white * 0.6 alpha:alpha];
    return ((id (*)(id, SEL, id))OriginalBevelWithColor)(self, _cmd, color);
}

#pragma mark - Window

// The open player keeps a dark scrim at the top, so its clock stays light.
static BOOL YTMACEPlayerExpanded(UIView *root) {
    // Closed, the watch view still fills the screen; the now playing view fades out.
    static Class nowPlaying;
    if (nowPlaying == Nil) nowPlaying = NSClassFromString(@"YTMNowPlayingView");
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:nowPlaying]) {
            for (UIView *a = v; a != nil; a = a.superview) if (a.hidden || a.alpha < 0.5) return NO;
            CGRect frame = [v convertRect:v.bounds toView:nil];
            return CGRectIntersectsRect(frame, root.bounds);
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return NO;
}

// Dark clock and battery on the light pages.
static IMP OriginalStatusBarStyle;
static UIStatusBarStyle YTMACEStatusBarStyle(UIViewController *self, __unused SEL _cmd) {
    if (self.isViewLoaded && YTMACEPlayerExpanded(self.view)) return UIStatusBarStyleLightContent;
    return UIStatusBarStyleDarkContent;
}
static IMP OriginalStatusBarChild;
static UIViewController *YTMACEStatusBarChild(__unused UIViewController *self, __unused SEL _cmd) {
    return nil;
}

static void YTMACELightWindow(NSNotification *note) {
    UIWindow *window = note.object;
    if (![window isKindOfClass:UIWindow.class] || !YTMACEMusicLightThemeOn()) return;
    window.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
}

void YTMACEInstallMusicLightThemeHooks(void) {
    if (!YTMACEMusicLightThemeOn()) return;
    YTMACEInstallInstanceHook(@"YTPageStyleControllerImpl", @"pageStyle", (IMP)YTMACEPageStyle, &OriginalPageStyle);
    YTMACEInstallInstanceHook(@"CALayer", @"setBackgroundColor:", (IMP)YTMACELayerSetBackground, &OriginalLayerSetBackground);
    YTMACEInstallInstanceHook(@"MDCFlexibleHeaderView", @"setBackgroundColor:", (IMP)YTMACEHeaderSetBackground, &OriginalHeaderSetBackground);
    YTMACEInstallClassHook(@"YTMBevelView", @"bevelWithColor:", (IMP)YTMACEBevelWithColor, &OriginalBevelWithColor);
    YTMACEInstallClassHook(@"YTPageStyleControllerImpl", @"effectivePageStyleForAppThemeSetting:",
                           (IMP)YTMACEEffectivePageStyle, &OriginalEffectivePageStyle);
    YTMACEInstallInstanceHook(@"UIView", @"setBackgroundColor:", (IMP)YTMACESetBackground, &OriginalSetBackground);
    for (NSString *name in @[UIWindowDidBecomeVisibleNotification, UIWindowDidBecomeKeyNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) { YTMACELightWindow(note); }];
    }
    YTMACEInstallInstanceHook(@"YTMContentViewController", @"preferredStatusBarStyle", (IMP)YTMACEStatusBarStyle, &OriginalStatusBarStyle);
    YTMACEInstallInstanceHook(@"YTMContentViewController", @"childViewControllerForStatusBarStyle", (IMP)YTMACEStatusBarChild, &OriginalStatusBarChild);
    BOOL image = YTMACEInstallInstanceHook(@"ELMImageNode", @"setImage:", (IMP)YTMACEImageNodeSetImage, &OriginalImageNodeSetImage);
    BOOL fill = YTMACEInstallInstanceHook(@"ASDisplayNode", @"setBackgroundColor:", (IMP)YTMACENodeSetBackground, &OriginalNodeSetBackground);
    YTMACEDebugLog(@"music", @"light nodes image=%d fill=%d", image, fill);
    YTMACEInstallInstanceHook(@"UILabel", @"setAttributedText:", (IMP)YTMACELabelSetAttributedText, &OriginalLabelSetAttributedText);
    YTMACEInstallInstanceHook(@"UIImageView", @"setImage:", (IMP)YTMACEImageViewSetImage, &OriginalImageViewSetImage);
    YTMACEInstallInstanceHook(@"UIImageView", @"setTintColor:", (IMP)YTMACEImageViewSetTint, &OriginalImageViewSetTint);
    YTMACEInstallInstanceHook(@"ELMLinearGradient", @"colors", (IMP)YTMACELinearColors, &OriginalLinearColors);
    YTMACEInstallInstanceHook(@"ASTextNode", @"setAttributedText:", (IMP)YTMACETextNodeSetText, &OriginalTextNodeSetText);
    YTMACEInstallInstanceHook(@"CAGradientLayer", @"setColors:", (IMP)YTMACEGradientSetColors, &OriginalGradientSetColors);
    YTMACEInstallInstanceHook(@"MDCFloatingButton", @"setBackgroundColor:", (IMP)YTMACEFloatingSetBackground, &OriginalFloatingSetBackground);
    YTMACEInstallInstanceHook(@"YTMPlayerControlsView", @"layoutSublayersOfLayer:", (IMP)YTMACEControlsLayoutLayer, &OriginalControlsLayoutLayer);
    YTMACEHookColorSetter(@"UIButton", @"setTintColor:");
    YTMACEHookColorSetter(@"UITextField", @"setTextColor:");
    // Elements' containers paint their own fills (the comment box).
    YTMACEHookSurfaceSetter(@"ELMContainerNode", @"setBackgroundColor:");
    YTMACEInstallInstanceHook(@"YTEngagementPanelView", @"layoutSublayersOfLayer:", (IMP)YTMACEPanelLayoutLayer, &OriginalPanelLayoutLayer);
    YTMACEInstallInstanceHook(@"YTMWatchView", @"layoutSublayersOfLayer:", (IMP)YTMACEWatchLayoutLayer, &OriginalWatchLayoutLayer);
    YTMACEInstallInstanceHook(@"YTMNowPlayingIndicatorView", @"layoutSubviews", (IMP)YTMACEIndicatorLayout, &OriginalIndicatorLayout);
    YTMACEInstallInstanceHook(@"ELMAnimatedVectorViewObjC", @"layoutSubviews", (IMP)YTMACEVectorLayout, &OriginalVectorLayout);
    YTMACEInstallInstanceHook(@"ELMAnimatedVectorViewSwift", @"layoutSubviews", (IMP)YTMACESwiftVectorLayout, &OriginalSwiftVectorLayout);
    YTMACEInstallInstanceHook(@"YTMPlayerHeaderView", @"layoutSublayersOfLayer:", (IMP)YTMACEHeaderLayoutLayer, &OriginalHeaderLayoutLayer);
    for (NSString *cls in @[@"NIAttributedLabel", @"YTFormattedStringLabel", @"UITextView"]) {
        YTMACEHookColorSetter(cls, @"setTextColor:");
        YTMACEHookColorSetter(cls, @"setLinkColor:");
        YTMACEHookTextSetter(cls, @"setAttributedText:");
    }
    for (NSString *cls in @[@"YTMNavigationBarView", @"YTMChipCloudView", @"YTMMiniPlayerView"]) YTMACEHookLightLayout(cls);
    YTMACEDownloadLog(@"music", @"light theme on");
}
