#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT UIViewController *YTMACEMakeSettingsPage(NSString *pageID);
// Clear table and rows, so whatever is behind the page shows through.
FOUNDATION_EXPORT void YTMACESetSettingsPageClear(UIViewController *controller);
FOUNDATION_EXPORT NSArray<NSDictionary *> *YTMACESettingsMenu(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakePlayerControlsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeSponsorBlockController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeTabBarOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeOverlayOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeStreamingOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeNavigationOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeShortsOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeGlassOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeMiscOptionsController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeGestureOptionsController(void);
FOUNDATION_EXPORT void YTMACEStartupDestinations(
    NSArray<NSString *> * _Nullable * _Nullable titles,
    NSArray<NSString *> * _Nullable * _Nullable values);
FOUNDATION_EXPORT UIViewController *YTMACEMakeStartupPickerController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeWiFiQualityController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeCellularQualityController(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeCreditsController(void);
FOUNDATION_EXPORT NSString *YTMACEPickerSummary(NSString *key,
                                                NSArray<NSString *> *titles,
                                                NSArray *values,
                                                NSUInteger defaultIndex);
FOUNDATION_EXPORT void YTMACEShowRestartNotice(UIViewController *controller);
FOUNDATION_EXPORT BOOL YTMACEPreferenceNeedsRestart(NSString *key);
typedef void (^YTMACEChoiceHandler)(NSUInteger index);
FOUNDATION_EXPORT void YTMACEPresentSelectionMenu(UIViewController *presenter,
                                                  UIView *sourceView,
                                                  NSString *title,
                                                  NSArray<NSString *> *titles,
                                                  NSUInteger selectedIndex,
                                                  YTMACEChoiceHandler handler);
FOUNDATION_EXPORT void YTMACEPresentChoiceMenu(UIViewController *presenter,
                                               UIView *sourceView,
                                               NSString *title,
                                               NSArray<NSString *> *titles,
                                               NSArray *values,
                                               NSString *key,
                                               NSUInteger defaultIndex,
                                               YTMACEChoiceHandler handler);

FOUNDATION_EXPORT NSArray<NSDictionary *> *YTMACEAllPageDefinitions(void);
FOUNDATION_EXPORT UIViewController *YTMACEMakeSettingsResultsController(
    NSArray<NSArray<NSDictionary *> *> *sections,
    NSArray<NSString *> *sectionTitles);
FOUNDATION_EXPORT void YTMACEUpdateSettingsResultsController(
    UIViewController *controller,
    NSArray<NSArray<NSDictionary *> *> *sections,
    NSArray<NSString *> *sectionTitles);

NS_ASSUME_NONNULL_END
