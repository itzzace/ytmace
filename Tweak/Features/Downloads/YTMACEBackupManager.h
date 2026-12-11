#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^YTMACEBackupCreationCompletion)(NSURL * _Nullable URL,
                                                NSError * _Nullable error);
typedef void (^YTMACEBackupRestoreCompletion)(NSError * _Nullable error);

@interface YTMACEBackupManager : NSObject

+ (void)createBackupWithCompletion:(YTMACEBackupCreationCompletion)completion;
+ (void)createBackupIncludingDownloads:(BOOL)includeDownloads
                            completion:(YTMACEBackupCreationCompletion)completion;
+ (void)restoreBackupFromURL:(NSURL *)URL
                  completion:(YTMACEBackupRestoreCompletion)completion;

@end

NS_ASSUME_NONNULL_END
