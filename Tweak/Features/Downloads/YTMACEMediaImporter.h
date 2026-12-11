#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^YTMACEMediaImportCompletion)(NSUInteger importedCount,
                                            NSError * _Nullable error);

@interface YTMACEMediaImporter : NSObject

+ (void)importURLs:(NSArray<NSURL *> *)URLs
          category:(NSString *)category
        completion:(YTMACEMediaImportCompletion)completion;

@end

NS_ASSUME_NONNULL_END
