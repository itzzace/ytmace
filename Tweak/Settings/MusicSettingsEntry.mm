#import "../YTMACE.h"
#import "../Runtime/Hooking.h"
#import "../UI/Assets.h"
#import "../Features/Downloads/DownloadLog.h"
#import "YTMACERootOptionsController.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>

// Adds a YTMACE row to the account menu (tap your avatar).

static IMP OriginalSetAccountButtons;

static UIViewController *YTMACEOwningController(UIView *view) {
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]]) return (UIViewController *)responder;
    }
    return nil;
}

static void YTMACEPresentSettings(UIView *source) {
    UIViewController *presenter = YTMACEOwningController(source);
    while (presenter.presentedViewController != nil) presenter = presenter.presentedViewController;
    if (presenter == nil) return;
    [presenter presentViewController:YTMACEMakeSettingsNavigationController() animated:YES completion:nil];
}

static void YTMACESetAccountButtons(UIView *self, SEL _cmd, NSArray *upper, NSArray *lower) {
    NSMutableArray *buttons = [NSMutableArray arrayWithArray:upper ?: @[]];
    Class buttonClass = NSClassFromString(@"YTMAccountButton");
    SEL init = NSSelectorFromString(@"initWithTitle:identifier:icon:actionBlock:");
    if (buttonClass != Nil && [buttonClass instancesRespondToSelector:init]) {
        __weak UIView *weakSelf = self;
        void (^action)(BOOL) = ^(__unused BOOL finished) {
            UIView *strongSelf = weakSelf;
            if (strongSelf != nil) YTMACEPresentSettings(strongSelf);
        };
        // Pre-colored so the menu's blue default tint can't recolor it.
        UIImage *icon = [YTMACEGearImage() imageWithTintColor:UIColor.whiteColor
                                                 renderingMode:UIImageRenderingModeAlwaysOriginal];
        id button = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
            [buttonClass alloc], init, @"YTMACE", @"ytmace", icon, action);
        if (button != nil) {
            // Match Music's own rows instead of the default blue tint.
            UIView *sample = [upper.firstObject isKindOfClass:UIView.class] ? upper.firstObject : nil;
            ((UIView *)button).tintColor = sample.tintColor ?: UIColor.labelColor;
            [buttons insertObject:button atIndex:0];
        }
    }
    ((void (*)(id, SEL, NSArray *, NSArray *))OriginalSetAccountButtons)(self, _cmd, buttons, lower);
}

void YTMACEInstallMusicSettingsEntryHooks(void) {
    BOOL ok = YTMACEInstallInstanceHook(@"YTMAvatarAccountView",
                                        @"setAccountMenuUpperButtons:lowerButtons:",
                                        (IMP)YTMACESetAccountButtons,
                                        &OriginalSetAccountButtons);
    YTMACEDownloadLog(@"music", @"settings entry hook=%d", ok);
}
