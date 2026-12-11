#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const YTMACEDownloadInfoDidChangeNotification;

FOUNDATION_EXPORT void YTMACEAttachSponsorSegments(NSURL *fileURL, NSString *videoID,
                                                 NSString * _Nullable author);
FOUNDATION_EXPORT NSString * _Nullable YTMACEStoredChannelName(NSURL *fileURL);
FOUNDATION_EXPORT NSString * _Nullable YTMACEStoredVideoID(NSURL *fileURL);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> *YTMACEStoredSponsorSegments(NSURL *fileURL);
FOUNDATION_EXPORT void YTMACERefreshSponsorSegments(
    NSURL *fileURL, void (^completion)(NSArray<NSDictionary<NSString *, id> *> *segments));

NS_ASSUME_NONNULL_END
