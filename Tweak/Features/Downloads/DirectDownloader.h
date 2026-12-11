#import <Foundation/Foundation.h>
#import "SABRDownloader.h"

@class YTMACEStreamOption;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const YTMACEDownloadMethodKey;
FOUNDATION_EXPORT BOOL YTMACEDirectDownloadsEnabled(void);
FOUNDATION_EXPORT BOOL YTMACETVDownloadsEnabled(void);

@interface YTMACEDirectTask : NSObject
- (void)cancel;
@end

@interface YTMACEDirectDownloader : NSObject

+ (void)fetchOptionsForVideoID:(NSString *)videoID
                    completion:(void (^)(NSArray<YTMACEStreamOption *> *options))completion;
+ (NSString *)codecNameForOption:(YTMACEStreamOption *)option;

+ (YTMACEDirectTask *)downloadVideoID:(NSString *)videoID
                          videoOption:(nullable YTMACEStreamOption *)videoOption
                          audioOption:(YTMACEStreamOption *)audioOption
                            audioOnly:(BOOL)audioOnly
                           identifier:(NSString *)identifier
                             progress:(nullable YTMACESABRProgress)progress
                           completion:(YTMACESABRCompletion)completion;

@end

NS_ASSUME_NONNULL_END
