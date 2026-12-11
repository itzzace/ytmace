#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class UIView;

FOUNDATION_EXPORT void YTMACEShowNotice(NSString *message);
FOUNDATION_EXPORT BOOL YTMACEApplyGlassBackground(UIView *view, BOOL dark);
FOUNDATION_EXPORT BOOL YTMACEShowYouTubeDialog(NSString *title,
                                                NSString *message);
FOUNDATION_EXPORT BOOL YTMACEShowYouTubeConfirmation(
    NSString *title,
    NSString *message,
    NSString *actionTitle,
    dispatch_block_t action
);

NS_ASSUME_NONNULL_END
