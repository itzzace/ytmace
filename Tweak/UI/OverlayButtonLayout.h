#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Where our player buttons sit: in YouTube's top row, in our row under it,
// or next to the fullscreen button. Hidden buttons are the ones switched off.
FOUNDATION_EXPORT NSString *const YTMACEOverlayZoneTop;
FOUNDATION_EXPORT NSString *const YTMACEOverlayZoneBelow;
FOUNDATION_EXPORT NSString *const YTMACEOverlayZoneBottom;
// In fullscreen, after the pill of buttons under the progress bar.
FOUNDATION_EXPORT NSString *const YTMACEOverlayZoneFullscreen;
// A column down the left edge of the player.
FOUNDATION_EXPORT NSString *const YTMACEOverlayZoneLeft;
// Rows in the fullscreen bar's ⋯ menu instead of buttons on the player.
FOUNDATION_EXPORT NSString *const YTMACEOverlayZoneMenu;

// Each entry: id (the overlay configurator id), title, symbol, optional text.
FOUNDATION_EXPORT NSArray<NSDictionary *> *YTMACEOverlayButtonCatalog(void);

FOUNDATION_EXPORT NSArray<NSString *> *YTMACEOverlayZones(void);
FOUNDATION_EXPORT NSString *YTMACEOverlayButtonZone(NSString *identifier);
// Button ids in a zone, left to right, including switched-off ones.
FOUNDATION_EXPORT NSArray<NSString *> *YTMACEOverlayZoneOrder(NSString *zone);
FOUNDATION_EXPORT void YTMACESetOverlayLayout(NSDictionary<NSString *, NSArray<NSString *> *> *_Nullable layout);

FOUNDATION_EXPORT BOOL YTMACEOverlayButtonEnabled(NSString *identifier);
FOUNDATION_EXPORT void YTMACESetOverlayButtonEnabled(NSString *identifier, BOOL enabled);

// YouTube's own top-right buttons (autoplay, cast, captions, gear), left to
// right. Nil order means YouTube's.
FOUNDATION_EXPORT NSArray<NSString *> *YTMACENativeTopDefaultOrder(void);
FOUNDATION_EXPORT NSArray<NSString *> *YTMACENativeTopOrder(void);
FOUNDATION_EXPORT void YTMACESetNativeTopOrder(NSArray<NSString *> *_Nullable order);
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *YTMACENativeTopIdentifiers(void);
// The saved top row as stored: YouTube's names and YTMACE's ids, left to right.
FOUNDATION_EXPORT NSArray<NSString *> *YTMACETopRowOrder(void);

NS_ASSUME_NONNULL_END
