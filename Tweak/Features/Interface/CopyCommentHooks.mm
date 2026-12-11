#import "../../YTMACE.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>



static IMP OriginalCommentNodeDidLoad;
static IMP OriginalCommentViewSetNode;
static IMP OriginalCommentUIViewDidMove;
static IMP OriginalCommentNodeSetFrame;
static const void *YTMACEStoredCommentAssociation = &YTMACEStoredCommentAssociation;
static const void *YTMACECommentTextAssociation = &YTMACECommentTextAssociation;
static const void *YTMACECommentNodeAssociation = &YTMACECommentNodeAssociation;
static const void *YTMACECommentGestureAssociation = &YTMACECommentGestureAssociation;

static id YTMACEObjectMessage(id receiver, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    return receiver != nil && [receiver respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, selector) : nil;
}

static NSString *YTMACECleanCommentText(NSString *text) {
    if (![text isKindOfClass:NSString.class]) {
        return nil;
    }
    NSString *cleaned = [text stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return cleaned.length == 0 ? nil : cleaned;
}

static BOOL YTMACEIsCommentToken(NSString *token) {
    NSString *lower = token.lowercaseString;
    return [lower containsString:@"comment"] ||
           [lower containsString:@"id_ui_comment_cell"];
}

static BOOL YTMACEIsCommentTextToken(NSString *token) {
    NSString *lower = token.lowercaseString;
    return [lower containsString:@"comment_content"] ||
           [lower containsString:@"comment_text"] ||
           [lower containsString:@"comment_body"];
}

static NSString *YTMACECommentTextInNode(id node, NSUInteger depth) {
    if (node == nil || depth > 16) {
        return nil;
    }
    NSString *stored = YTMACECleanCommentText(
        objc_getAssociatedObject(node, YTMACECommentTextAssociation)
    );
    if (stored.length != 0) {
        return stored;
    }
    NSString *identifier = YTMACEObjectMessage(node, @"accessibilityIdentifier");
    NSString *description = [node description];
    id attributedText = YTMACEObjectMessage(node, @"attributedText");
    NSString *text = YTMACECleanCommentText(
        YTMACEObjectMessage(attributedText, @"string")
    );
    if (text.length != 0 && YTMACEIsCommentTextToken(
        [NSString stringWithFormat:@"%@ %@", identifier ?: @"", description ?: @""])) {
        return text;
    }
    NSArray *children = YTMACEObjectMessage(node, @"subnodes");
    if (![children isKindOfClass:NSArray.class]) {
        children = YTMACEObjectMessage(node, @"children");
    }
    for (id child in children) {
        NSString *candidate = YTMACECommentTextInNode(child, depth + 1);
        if (candidate.length != 0) {
            return candidate;
        }
    }
    return nil;
}

static NSString *YTMACETextFromView(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) {
        return YTMACECleanCommentText(((UILabel *)view).text);
    }
    if ([view isKindOfClass:UITextView.class]) {
        return YTMACECleanCommentText(((UITextView *)view).text);
    }
    NSString *label = YTMACECleanCommentText(view.accessibilityLabel);
    return [view isKindOfClass:UIControl.class] ? nil : label;
}

static NSString *YTMACECommentTextInView(UIView *view, BOOL exact,
                                         NSUInteger depth) {
    if (view == nil || depth > 16) {
        return nil;
    }
    NSString *stored = YTMACECleanCommentText(
        objc_getAssociatedObject(view, YTMACECommentTextAssociation)
    );
    if (stored.length != 0) {
        return stored;
    }
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        view.accessibilityIdentifier ?: @"",
        NSStringFromClass(view.class) ?: @"",
        [view description] ?: @""];
    NSString *ownText = YTMACETextFromView(view);
    if (ownText.length != 0 && (!exact || YTMACEIsCommentTextToken(token))) {
        return ownText;
    }
    id node = objc_getAssociatedObject(view, YTMACECommentNodeAssociation);
    if (node == nil) {
        node = YTMACEObjectMessage(view, @"keepalive_node");
    }
    NSString *nodeText = YTMACECommentTextInNode(node, 0);
    if (nodeText.length != 0) {
        return nodeText;
    }
    NSString *best = nil;
    for (UIView *subview in view.subviews) {
        NSString *candidate = YTMACECommentTextInView(subview, exact, depth + 1);
        if (candidate.length > best.length) {
            best = candidate;
        }
    }
    NSArray *elements = view.accessibilityElements;
    for (id element in elements) {
        NSString *identifier = YTMACEObjectMessage(element, @"accessibilityIdentifier");
        NSString *label = YTMACECleanCommentText(
            YTMACEObjectMessage(element, @"accessibilityLabel")
        );
        if (label.length != 0 &&
            (!exact || YTMACEIsCommentTextToken(identifier ?: @"")) &&
            label.length > best.length) {
            best = label;
        }
    }
    return best;
}

static UIViewController *YTMACEControllerForView(UIView *view) {
    UIResponder *responder = view;
    while (responder != nil) {
        if ([responder isKindOfClass:UIViewController.class]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
    }
    UIViewController *controller = view.window.rootViewController;
    while (controller.presentedViewController != nil) {
        controller = controller.presentedViewController;
    }
    return controller;
}

static NSString *YTMACEStoredCommentForView(UIView *view) {
    for (UIView *candidate = view; candidate != nil;
         candidate = candidate.superview) {
        NSString *direct = objc_getAssociatedObject(
            candidate, YTMACEStoredCommentAssociation);
        if ([direct isKindOfClass:NSString.class] && direct.length != 0) {
            return direct;
        }
        id node = objc_getAssociatedObject(candidate, YTMACECommentNodeAssociation);
        if (node == nil) node = YTMACEObjectMessage(candidate, @"keepalive_node");
        for (NSUInteger depth = 0; node != nil && depth < 14; depth++) {
            NSString *stored = objc_getAssociatedObject(
                node, YTMACEStoredCommentAssociation);
            if ([stored isKindOfClass:NSString.class] && stored.length != 0) {
                return stored;
            }
            node = YTMACEObjectMessage(node, @"supernode");
        }
    }
    return nil;
}

static NSString *YTMACECommentTextForView(UIView *view) {
    NSString *stored = YTMACEStoredCommentForView(view);
    if (stored.length != 0) return stored;
    UIView *candidate = view;
    for (NSUInteger depth = 0; candidate != nil && depth < 8; depth++) {
        NSString *text = YTMACECommentTextInView(candidate, YES, 0);
        if (text.length != 0) {
            return text;
        }
        candidate = candidate.superview;
    }
    return nil;
}

@interface YTMACECopyCommentTarget : NSObject
+ (instancetype)sharedTarget;
- (void)handleCopyComment:(UILongPressGestureRecognizer *)gesture;
@end

@implementation YTMACECopyCommentTarget
+ (instancetype)sharedTarget {
    static YTMACECopyCommentTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [YTMACECopyCommentTarget new]; });
    return target;
}

- (void)handleCopyComment:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || !YTMACEMasterEnabled()) {
        return;
    }
    UIView *view = gesture.view;
    NSString *text = YTMACECommentTextForView(view);
    if (text.length == 0) {
        return;
    }
    UIImpactFeedbackGenerator *feedback =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:nil
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Copy Comment")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            UIPasteboard.generalPasteboard.string = text;
            UINotificationFeedbackGenerator *confirmation =
                [UINotificationFeedbackGenerator new];
            [confirmation notificationOccurred:UINotificationFeedbackTypeSuccess];
        }]];
    [menu addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView = view;
    menu.popoverPresentationController.sourceRect = view.bounds;
    UIViewController *controller = YTMACEControllerForView(view);
    if (controller.presentedViewController == nil) {
        [controller presentViewController:menu animated:YES completion:nil];
    }
}
@end

static void YTMACEAttachCommentGesture(UIView *view, id node) {
    if (view == nil) {
        return;
    }
    if (node != nil) {
        objc_setAssociatedObject(view, YTMACECommentNodeAssociation,
                                 node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(view, YTMACECommentGestureAssociation) != nil) {
        return;
    }
    UILongPressGestureRecognizer *gesture = [[UILongPressGestureRecognizer alloc]
        initWithTarget:YTMACECopyCommentTarget.sharedTarget
                action:@selector(handleCopyComment:)];
    gesture.minimumPressDuration = 0.25;
    gesture.cancelsTouchesInView = NO;
    [view addGestureRecognizer:gesture];
    view.userInteractionEnabled = YES;
    objc_setAssociatedObject(view, YTMACECommentGestureAssociation,
                             gesture, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL YTMACEIsCommentContainer(id node) {
    NSString *description = [node description];
    return [description containsString:@"id.ui.comment_cell"] ||
           [description containsString:@"id.ui.comment_thread"] ||
           [description containsString:@"comment_reply"];
}

static NSString *YTMACENodeIdentifier(id node) {
    NSString *identifier = YTMACEObjectMessage(node, @"accessibilityIdentifier");
    if ([identifier isKindOfClass:NSString.class] && identifier.length != 0) {
        return identifier;
    }
    @try {
        id value = [node valueForKey:@"_accessibilityIdentifier"];
        return [value isKindOfClass:NSString.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void YTMACEStoreCommentOnContainers(id node, NSString *text) {
    id supernodes = YTMACEObjectMessage(node, @"supernodes");
    NSArray *all = nil;
    if ([supernodes respondsToSelector:@selector(allObjects)]) {
        all = [supernodes allObjects];
    } else if ([supernodes isKindOfClass:NSArray.class]) {
        all = supernodes;
    }
    for (id container in all) {
        if (!YTMACEIsCommentContainer(container)) continue;
        objc_setAssociatedObject(container, YTMACEStoredCommentAssociation,
                                 text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        UIView *rendered = YTMACEObjectMessage(container, @"view");
        if ([rendered isKindOfClass:UIView.class]) {
            objc_setAssociatedObject(rendered, YTMACEStoredCommentAssociation,
                                     text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        return;
    }
}

static void YTMACECommentNodeSetFrame(id receiver, SEL selector, CGRect frame) {
    if (OriginalCommentNodeSetFrame != NULL) {
        ((void (*)(id, SEL, CGRect))OriginalCommentNodeSetFrame)(receiver, selector,
                                                                 frame);
    }
    NSString *identifier = YTMACENodeIdentifier(receiver);
    if (identifier.length == 0) return;
    if (![identifier isEqualToString:@"id.comment.content.label"]) return;
    id attributed = YTMACEObjectMessage(receiver, @"attributedText");
    NSString *text = YTMACECleanCommentText(
        YTMACEObjectMessage(attributed, @"string"));
    if (text.length == 0) return;
    YTMACEStoreCommentOnContainers(receiver, text);
}

static void YTMACECommentNodeDidLoad(id receiver, SEL selector) {
    if (OriginalCommentNodeDidLoad != NULL) {
        ((void (*)(id, SEL))OriginalCommentNodeDidLoad)(receiver, selector);
    }
    NSString *identifier = YTMACEObjectMessage(receiver, @"accessibilityIdentifier");
    NSString *token = [NSString stringWithFormat:@"%@ %@",
        identifier ?: @"", [receiver description] ?: @""];
    if (!YTMACEIsCommentTextToken(token)) {
        return;
    }
    id attributedText = YTMACEObjectMessage(receiver, @"attributedText");
    NSString *text = YTMACECleanCommentText(
        YTMACEObjectMessage(attributedText, @"string")
    );
    if (text.length == 0) {
        return;
    }
    objc_setAssociatedObject(receiver, YTMACECommentTextAssociation,
                             text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    UIView *renderedView = YTMACEObjectMessage(receiver, @"view");
    if ([renderedView isKindOfClass:UIView.class]) {
        objc_setAssociatedObject(renderedView, YTMACECommentTextAssociation,
                                 text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        YTMACEAttachCommentGesture(renderedView, receiver);
    }
    id parent = YTMACEObjectMessage(receiver, @"yogaParent");
    for (NSUInteger depth = 0; parent != nil && depth < 16; depth++) {
        if (YTMACEIsCommentToken([parent description])) {
            objc_setAssociatedObject(parent, YTMACECommentTextAssociation,
                                     text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        parent = YTMACEObjectMessage(parent, @"yogaParent");
    }
}

static void YTMACECommentViewSetNode(UIView *receiver, SEL selector, id node) {
    if (OriginalCommentViewSetNode != NULL) {
        ((void (*)(id, SEL, id))OriginalCommentViewSetNode)(receiver, selector, node);
    }
    YTMACEProfileConsiderDisplayView(receiver, node);
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        NSStringFromClass(receiver.class) ?: @"",
        [receiver description] ?: @"", [node description] ?: @""];
    NSString *text = YTMACECommentTextInNode(node, 0);
    BOOL tokenMatch = YTMACEIsCommentToken(token);
    if (tokenMatch || text.length != 0) {
        YTMACEAttachCommentGesture(receiver, node);
    }
}

static void YTMACECommentUIViewDidMove(UIView *receiver, SEL selector) {
    if (OriginalCommentUIViewDidMove != NULL) {
        ((void (*)(id, SEL))OriginalCommentUIViewDidMove)(receiver, selector);
    }
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        NSStringFromClass(receiver.class) ?: @"",
        receiver.accessibilityIdentifier ?: @"",
        [receiver description] ?: @""];
    if (YTMACEIsCommentToken(token)) {
        YTMACEAttachCommentGesture(receiver,
            YTMACEObjectMessage(receiver, @"keepalive_node"));
    }
}

void YTMACEInstallCopyCommentHooks(void) {
    YTMACEInstallInstanceHook(@"ASDisplayNode", @"didLoad",
        (IMP)YTMACECommentNodeDidLoad, &OriginalCommentNodeDidLoad);
    YTMACEInstallInstanceHook(@"_ASDisplayView", @"setKeepalive_node:",
        (IMP)YTMACECommentViewSetNode, &OriginalCommentViewSetNode);
    YTMACEInstallInstanceHook(@"UIView", @"didMoveToWindow",
        (IMP)YTMACECommentUIViewDidMove, &OriginalCommentUIViewDidMove);
    YTMACEInstallInstanceHook(@"ASDisplayNode", @"setFrame:",
        (IMP)YTMACECommentNodeSetFrame, &OriginalCommentNodeSetFrame);
}
