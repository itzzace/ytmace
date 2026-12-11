#import <Foundation/Foundation.h>

@class UIColor, UITraitCollection;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const YTMACEMasterEnabledKey;
FOUNDATION_EXPORT NSString * const YTMACEOLEDKey;
FOUNDATION_EXPORT NSString * const YTMACENoAdsKey;
FOUNDATION_EXPORT NSString * const YTMACESponsorBlockKey;
FOUNDATION_EXPORT NSString * const YTMACEDownloadKey;
FOUNDATION_EXPORT NSString * const YTMACEBackgroundPlaybackKey;
FOUNDATION_EXPORT NSString * const YTMACEPiPKey;
FOUNDATION_EXPORT NSString * const YTMACEPiPButtonOnlyKey;
FOUNDATION_EXPORT NSString * const YTMACEFullscreenOrientationKey;
FOUNDATION_EXPORT NSString * const YTMACESpeedKey;
FOUNDATION_EXPORT NSString * const YTMACELoopKey;
FOUNDATION_EXPORT NSString * const YTMACESleepTimerKey;
FOUNDATION_EXPORT NSString * const YTMACEPreferencesDidChangeNotification;

typedef NS_ENUM(NSInteger, YTMACEFullscreenOrientation) {
    YTMACEFullscreenOrientationNeither = 0,
    YTMACEFullscreenOrientationLeft,
    YTMACEFullscreenOrientationRight,
};

FOUNDATION_EXPORT void YTMACERegisterDefaults(void);
FOUNDATION_EXPORT BOOL YTMACEMasterEnabled(void);
FOUNDATION_EXPORT BOOL YTMACEFeatureEnabled(NSString *key);
FOUNDATION_EXPORT BOOL YTMACEDownloadsEnabled(void);
FOUNDATION_EXPORT NSInteger YTMACEDownloadPlacement(void);
FOUNDATION_EXPORT BOOL YTMACEOLEDActive(UITraitCollection * _Nullable traits);
FOUNDATION_EXPORT UIColor *YTMACEInterfaceBackgroundColor(
    UITraitCollection * _Nullable traits);
FOUNDATION_EXPORT UIColor *YTMACEInterfaceSurfaceColor(
    UITraitCollection * _Nullable traits);
FOUNDATION_EXPORT BOOL YTMACESponsorBlockEnabled(void);
FOUNDATION_EXPORT void YTMACESetPreference(NSString *key, BOOL enabled);
FOUNDATION_EXPORT id _Nullable YTMACEPreferenceObject(NSString *key);
FOUNDATION_EXPORT void YTMACESetPreferenceObject(NSString *key, id _Nullable value);
FOUNDATION_EXPORT NSURL *YTMACEApplicationSupportDirectory(void);
FOUNDATION_EXPORT NSUInteger YTMACEPurgeSystemCaches(void);

NS_ASSUME_NONNULL_END
