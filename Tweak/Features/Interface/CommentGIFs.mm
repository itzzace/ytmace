// Remove Comment GIFs: hides the GIF attached to a comment or reply.
//
// The GIF is an Elements image node (id "id.comment_image_attachment-…") laid
// out with Yoga. Hiding it alone would leave its 128pt box, so its height and
// margins are set to zero as well and the comment closes up around it.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

NSString * const YTMACECommentGIFsHiddenKey = @"YTMACE.Preference.Overlay.CommentGIFsHidden";

// ASDimension and ASEdgeInsets from Texture.
typedef struct { NSInteger unit; CGFloat value; } YTMACEDimension;
typedef struct { YTMACEDimension top, left, bottom, right; } YTMACEDimensionInsets;
static const NSInteger YTMACEDimensionPoints = 1;

static IMP YTMACEOrigImageSetElement;

static void YTMACEImageSetElement(id self, SEL _cmd, id element) {
    ((void (*)(id, SEL, id))YTMACEOrigImageSetElement)(self, _cmd, element);
    if (!YTMACEFeatureEnabled(YTMACECommentGIFsHiddenKey)) return;
    SEL identifierSelector = @selector(accessibilityIdentifier);
    if (![self respondsToSelector:identifierSelector]) return;
    NSString *identifier = ((NSString *(*)(id, SEL))objc_msgSend)(self, identifierSelector);
    if (![identifier isKindOfClass:NSString.class] ||
        ![identifier hasPrefix:@"id.comment_image_attachment"]) return;
    SEL styleSelector = NSSelectorFromString(@"style");
    id style = [self respondsToSelector:styleSelector] ? ((id (*)(id, SEL))objc_msgSend)(self, styleSelector) : nil;
    SEL setHeight = NSSelectorFromString(@"setHeight:");
    SEL setWidth = NSSelectorFromString(@"setWidth:");
    SEL setMargin = NSSelectorFromString(@"setMargin:");
    YTMACEDimension zero = {YTMACEDimensionPoints, 0.0};
    if ([style respondsToSelector:setHeight]) {
        ((void (*)(id, SEL, YTMACEDimension))objc_msgSend)(style, setHeight, zero);
    }
    if ([style respondsToSelector:setWidth]) {
        ((void (*)(id, SEL, YTMACEDimension))objc_msgSend)(style, setWidth, zero);
    }
    if ([style respondsToSelector:setMargin]) {
        YTMACEDimensionInsets none = {zero, zero, zero, zero};
        ((void (*)(id, SEL, YTMACEDimensionInsets))objc_msgSend)(style, setMargin, none);
    }
    SEL setHidden = NSSelectorFromString(@"setHidden:");
    if ([self respondsToSelector:setHidden]) ((void (*)(id, SEL, BOOL))objc_msgSend)(self, setHidden, YES);
}

void YTMACEInstallCommentGIFHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class node = NSClassFromString(@"ELMImageNode");
        Method method = node == Nil ? NULL : class_getInstanceMethod(node, @selector(setElement:));
        // Only the shape this was written for: -(void)setElement:(id).
        if (method == NULL || strcmp(method_getTypeEncoding(method), "v24@0:8@16") != 0) return;
        YTMACEInstallInstanceHook(@"ELMImageNode", @"setElement:", (IMP)YTMACEImageSetElement,
                                  &YTMACEOrigImageSetElement);
    });
}
