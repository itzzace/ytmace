#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const YTMACELanguageKey;

FOUNDATION_EXPORT NSString *YTMACELocalized(NSString *key);
FOUNDATION_EXPORT NSArray<NSString *> *YTMACEAvailableLanguages(void);
FOUNDATION_EXPORT NSString *YTMACELanguageDisplayName(NSString *code);
FOUNDATION_EXPORT void YTMACEResetLocalizationCache(void);

NS_ASSUME_NONNULL_END
