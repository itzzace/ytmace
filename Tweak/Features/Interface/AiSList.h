#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void YTMACEAiSListRefreshIfStale(void);
FOUNDATION_EXPORT BOOL YTMACEAiSListReady(void);
FOUNDATION_EXPORT BOOL YTMACEAiSListReportingEnabled(void);
FOUNDATION_EXPORT void YTMACELookupChannelHandle(NSString *videoID,
                                                 void (^completion)(NSString * _Nullable handle,
                                                                    NSString * _Nullable channel,
                                                                    NSString * _Nullable title));
FOUNDATION_EXPORT void YTMACEAiSListReportVideo(NSString *videoID);
FOUNDATION_EXPORT id _Nullable YTMACEAiSListAppendMenuAction(id _Nullable renderers, id _Nullable actions);
FOUNDATION_EXPORT BOOL YTMACEAiSListMatches(NSData *bytes, BOOL blocklist, BOOL warnlist,
                                           NSString * _Nullable * _Nullable matched);

NS_ASSUME_NONNULL_END
