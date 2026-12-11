#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, NSString *> *> *YTMACESponsorCategoryDefinitions(void);
FOUNDATION_EXPORT NSString *YTMACESponsorBehaviorKey(NSString *category);
FOUNDATION_EXPORT NSString *YTMACESponsorColorKey(NSString *category);
FOUNDATION_EXPORT NSInteger YTMACESponsorCategoryBehavior(NSString *category);
FOUNDATION_EXPORT NSArray<NSString *> *YTMACESponsorEnabledCategories(void);
FOUNDATION_EXPORT UIColor *YTMACESponsorCategoryColor(NSString *category);
FOUNDATION_EXPORT NSInteger YTMACESponsorNotificationMode(void);
FOUNDATION_EXPORT NSTimeInterval YTMACESponsorSkipAlertDuration(void);
FOUNDATION_EXPORT NSTimeInterval YTMACESponsorUnskipAlertDuration(void);
FOUNDATION_EXPORT NSTimeInterval YTMACESponsorMinimumSegmentLength(void);

NS_ASSUME_NONNULL_END
