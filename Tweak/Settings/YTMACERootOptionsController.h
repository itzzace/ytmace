#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface YTMACERootOptionsController : UIViewController
@end

FOUNDATION_EXPORT UINavigationController *YTMACEMakeSettingsNavigationController(void);
// The Quick Setup page on its own, as a sheet, for first launch.
FOUNDATION_EXPORT UINavigationController *_Nullable YTMACEMakeSetupNavigationController(void);
FOUNDATION_EXPORT void YTMACEApplyAppearance(UIViewController *controller);
FOUNDATION_EXPORT UIViewController *YTMACEMakeDownloadLogController(void);
FOUNDATION_EXPORT NSString *YTMACEDeviceInformationText(void);
FOUNDATION_EXPORT BOOL YTMACEOwnsNavigationController(
    UINavigationController *_Nullable navigation);

NS_ASSUME_NONNULL_END
