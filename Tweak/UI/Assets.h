#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT UIColor *YTMACEAccentColor(void);
FOUNDATION_EXPORT NSBundle * _Nullable YTMACEAssetsBundle(void);
FOUNDATION_EXPORT UIImage * _Nullable YTMACEAssetImage(
    NSString *name,
    NSString * _Nullable fallbackSymbol
);
FOUNDATION_EXPORT UIImage * _Nullable YTMACEYouTubeImage(
    NSArray<NSString *> *names,
    NSString * _Nullable fallbackSymbol
);
// A YouTube icon drawn from its icon type (YTIIcon), white, as a template.
FOUNDATION_EXPORT UIImage * _Nullable YTMACEYouTubeIconImage(NSInteger iconType);
FOUNDATION_EXPORT UIImage * _Nullable YTMACEGearImage(void);
FOUNDATION_EXPORT UIImage * _Nullable YTMACEShortsImage(BOOL selected);
FOUNDATION_EXPORT UIImage * _Nullable YTMACEDownloadTabImage(BOOL selected);

NS_ASSUME_NONNULL_END
