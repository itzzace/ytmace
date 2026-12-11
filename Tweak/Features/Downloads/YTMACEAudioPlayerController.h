#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class YTMACEDownloadPlaybackSession;

@interface YTMACEAudioPlayerController : UIViewController
- (instancetype)initWithSession:(YTMACEDownloadPlaybackSession *)session;
@property(nonatomic, copy, nullable) dispatch_block_t minimizeHandler;
@end

NS_ASSUME_NONNULL_END
