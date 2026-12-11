#import "SponsorPreferences.h"
#import "../Downloads/DownloadLog.h"
#import "../Interface/AiSList.h"
#import "../../YTMACE.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../../UI/OverlayButtonHost.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>

extern id YTMACESponsorActiveController(void);
extern NSString *YTMACESponsorActiveVideoID(void);
extern NSArray *YTMACESponsorActiveSegments(void);
extern double YTMACESponsorActiveTime(void);
extern double YTMACESponsorActiveDuration(void);
extern void YTMACESponsorSeekActive(double time);
extern NSString *YTMACESponsorActiveHandle(void);
extern void YTMACESponsorSetActiveHandle(NSString *handle);

static NSString * const YTMACESponsorButtonKey = @"YTMACE.Preference.SponsorBlock.OverlayButton";
static NSString * const YTMACESponsorWhitelistKey = @"YTMACE.Preference.SponsorBlock.Whitelist";
static NSString * const YTMACESponsorUserIDKey = @"YTMACE.SponsorBlock.UserID";

static NSString *YTMACESponsorUserID(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *stored = [defaults stringForKey:YTMACESponsorUserIDKey];
    if (stored.length >= 30) return stored;
    NSString *generated = [[NSString stringWithFormat:@"%@%@", NSUUID.UUID.UUIDString, NSUUID.UUID.UUIDString]
        stringByReplacingOccurrencesOfString:@"-" withString:@""];
    [defaults setObject:generated forKey:YTMACESponsorUserIDKey];
    return generated;
}

static NSString *YTMACESponsorTimeText(double seconds) {
    NSInteger total = (NSInteger)floor(MAX(seconds, 0.0));
    NSInteger hours = total / 3600;
    NSInteger minutes = (total / 60) % 60;
    NSInteger secs = total % 60;
    if (hours > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hours, (long)minutes, (long)secs];
    return [NSString stringWithFormat:@"%ld:%02ld", (long)minutes, (long)secs];
}

static NSString *YTMACESponsorTitleForCategory(NSString *category) {
    for (NSDictionary *definition in YTMACESponsorCategoryDefinitions()) {
        if ([definition[@"id"] isEqualToString:category]) return definition[@"title"];
    }
    return category;
}

static UIImage *YTMACESponsorIcon(NSString *symbol) {
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:19.0 weight:UIImageSymbolWeightRegular];
    UIImage *glyph = [UIImage systemImageNamed:symbol withConfiguration:configuration];
    if (glyph == nil) return [UIImage new];
    CGSize canvas = CGSizeMake(24.0, 24.0);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format]
        imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        CGSize size = glyph.size;
        [glyph drawInRect:CGRectMake((canvas.width - size.width) / 2.0, (canvas.height - size.height) / 2.0,
                                     size.width, size.height)];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static NSDictionary *YTMACESponsorAction(NSString *title, NSString *symbol, BOOL checked, dispatch_block_t handler) {
    return @{@"title": title, @"icon": YTMACESponsorIcon(symbol), @"check": @(checked), @"handler": [handler copy]};
}

static NSDictionary *YTMACESponsorValueAction(NSString *title, NSString *value, NSString *symbol,
                                              dispatch_block_t handler) {
    return @{@"title": title, @"value": value ?: @"", @"icon": YTMACESponsorIcon(symbol), @"handler": [handler copy]};
}

static NSDictionary *YTMACESponsorSubtitledAction(NSString *title, NSString *subtitle, NSString *symbol,
                                                  dispatch_block_t handler) {
    return @{@"title": title, @"subtitle": subtitle ?: @"", @"icon": YTMACESponsorIcon(symbol),
             @"handler": [handler copy]};
}

static void YTMACESponsorLater(dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

static void YTMACESponsorPost(NSString *path, NSDictionary *body, NSString *what,
                              void (^completion)(NSInteger status)) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[@"https://sponsor.ajay.app" stringByAppendingString:path]]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *text = data.length != 0 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        YTMACEDownloadLog(@"sponsor", @"%@ status=%ld", what, (long)status);
        YTMACEDebugLog(@"sponsor", @"%@ response=%@ error=%@", what,
                       text.length > 300 ? [text substringToIndex:300] : (text ?: @"-"),
                       error.localizedDescription ?: @"-");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(status); });
    }] resume];
}

static void YTMACESponsorVote(NSDictionary *segment, BOOL up) {
    NSString *uuid = segment[@"uuid"];
    if (uuid.length == 0) {
        YTMACEShowNotice(YTMACELocalized(@"This segment can't be voted on"));
        return;
    }
    YTMACESponsorPost(@"/api/voteOnSponsorTime",
                      @{@"UUID": uuid, @"userID": YTMACESponsorUserID(), @"type": @(up ? 1 : 0)},
                      up ? @"upvote" : @"downvote", ^(NSInteger status) {
        if (status == 200) YTMACEShowNotice(YTMACELocalized(@"Vote sent"));
        else if (status == 429) YTMACEShowNotice(YTMACELocalized(@"Too many votes. Try again later."));
        else YTMACEShowNotice(YTMACELocalized(@"Could not send vote"));
    });
}

static void YTMACESponsorShowSegment(NSDictionary *segment, UIView *source) {
    double start = [segment[@"start"] doubleValue];
    double end = [segment[@"end"] doubleValue];
    NSString *title = [NSString stringWithFormat:@"%@ · %@ – %@", YTMACESponsorTitleForCategory(segment[@"category"]),
                       YTMACESponsorTimeText(start), YTMACESponsorTimeText(end)];
    YTMACEPresentNativeSheet(title, nil, source, @[
        YTMACESponsorAction(YTMACELocalized(@"Upvote"), @"hand.thumbsup", NO, ^{ YTMACESponsorVote(segment, YES); }),
        YTMACESponsorAction(YTMACELocalized(@"Downvote"), @"hand.thumbsdown", NO, ^{ YTMACESponsorVote(segment, NO); }),
        YTMACESponsorAction(YTMACELocalized(@"Jump to Start"), @"arrow.uturn.backward", NO, ^{
            YTMACESponsorSeekActive(start);
        })
    ]);
}

static void YTMACESponsorShowSegments(UIView *source) {
    NSArray *segments = YTMACESponsorActiveSegments();
    if (segments.count == 0) {
        YTMACEShowNotice(YTMACELocalized(@"No segments for this video"));
        return;
    }
    NSMutableArray *actions = [NSMutableArray array];
    for (NSDictionary *segment in segments) {
        NSString *subtitle = [NSString stringWithFormat:@"%@ – %@", YTMACESponsorTimeText([segment[@"start"] doubleValue]),
                              YTMACESponsorTimeText([segment[@"end"] doubleValue])];
        [actions addObject:YTMACESponsorSubtitledAction(YTMACESponsorTitleForCategory(segment[@"category"]), subtitle,
                                                        @"shield", ^{
            YTMACESponsorLater(^{ YTMACESponsorShowSegment(segment, source); });
        })];
    }
    YTMACEPresentNativeSheet(YTMACELocalized(@"Available segments"), nil, source, actions);
}

static double YTMACESponsorMarkStart = -1.0;
static double YTMACESponsorMarkEnd = -1.0;
static NSString *YTMACESponsorMarkVideo;
static void YTMACESponsorResetMarks(void);

static void YTMACESponsorSubmit(NSString *category) {
    NSString *videoID = YTMACESponsorActiveVideoID();
    double start = YTMACESponsorMarkStart;
    double end = YTMACESponsorMarkEnd;
    if (videoID.length == 0 || start < 0.0 || end <= start) {
        YTMACEShowNotice(YTMACELocalized(@"Mark a start and end first"));
        return;
    }
    NSDictionary *body = @{
        @"videoID": videoID,
        @"userID": YTMACESponsorUserID(),
        @"userAgent": [NSString stringWithFormat:@"YTMACE/%@", YTMACEVersion],
        @"videoDuration": @(YTMACESponsorActiveDuration()),
        @"segments": @[@{@"segment": @[@(start), @(end)], @"category": category, @"actionType": @"skip"}]
    };
    YTMACESponsorPost(@"/api/skipSegments", body, @"submit", ^(NSInteger status) {
        if (status == 200) {
            YTMACESponsorResetMarks();
            YTMACEShowNotice(YTMACELocalized(@"Segment submitted"));
        } else if (status == 409) {
            YTMACEShowNotice(YTMACELocalized(@"This segment was already submitted"));
        } else if (status == 429) {
            YTMACEShowNotice(YTMACELocalized(@"Too many submissions. Try again later."));
        } else if (status == 400 || status == 403) {
            YTMACEShowNotice(YTMACELocalized(@"SponsorBlock rejected this segment"));
        } else {
            YTMACEShowNotice(YTMACELocalized(@"Could not reach SponsorBlock"));
        }
    });
}

static void YTMACESponsorPickCategory(UIView *source) {
    NSMutableArray *actions = [NSMutableArray array];
    for (NSDictionary *definition in YTMACESponsorCategoryDefinitions()) {
        NSString *category = definition[@"id"];
        if ([category isEqualToString:@"poi_highlight"]) continue;
        [actions addObject:YTMACESponsorAction(definition[@"title"], @"tag", NO, ^{ YTMACESponsorSubmit(category); })];
    }
    NSString *subtitle = [NSString stringWithFormat:@"%@ – %@", YTMACESponsorTimeText(YTMACESponsorMarkStart),
                          YTMACESponsorTimeText(YTMACESponsorMarkEnd)];
    YTMACEPresentNativeSheet(YTMACELocalized(@"Choose a category"), subtitle, source, actions);
}

static __weak UIButton *YTMACESponsorButton;

static void YTMACESponsorRefreshButton(void) {
    UIButton *button = YTMACESponsorButton;
    BOOL marking = YTMACESponsorMarkStart >= 0.0 && [YTMACESponsorMarkVideo isEqualToString:YTMACESponsorActiveVideoID()];
    button.tintColor = marking ? UIColor.systemRedColor : UIColor.whiteColor;
}

static void YTMACESponsorResetMarks(void) {
    YTMACESponsorMarkStart = -1.0;
    YTMACESponsorMarkEnd = -1.0;
    YTMACESponsorRefreshButton();
}

static void YTMACESponsorToggleWhitelist(NSString *handle) {
    NSString *key = handle.lowercaseString;
    NSMutableArray *list = [[NSUserDefaults.standardUserDefaults arrayForKey:YTMACESponsorWhitelistKey] mutableCopy]
        ?: [NSMutableArray array];
    BOOL listed = [list containsObject:key];
    if (listed) [list removeObject:key];
    else [list addObject:key];
    [NSUserDefaults.standardUserDefaults setObject:list forKey:YTMACESponsorWhitelistKey];
    YTMACESponsorSetActiveHandle(handle);
    YTMACEShowNotice(listed ? YTMACELocalized(@"Channel removed from whitelist")
                            : YTMACELocalized(@"SponsorBlock won't skip on this channel"));
}

static void YTMACESponsorPresentMenu(UIView *source, NSString *handle, NSString *channel, NSString *title) {
    NSString *videoID = YTMACESponsorActiveVideoID();
    if (![YTMACESponsorMarkVideo isEqualToString:videoID]) {
        YTMACESponsorMarkVideo = videoID;
        YTMACESponsorResetMarks();
    }
    NSArray *whitelist = [NSUserDefaults.standardUserDefaults arrayForKey:YTMACESponsorWhitelistKey];
    BOOL listed = handle.length != 0 && [whitelist containsObject:handle.lowercaseString];
    double now = YTMACESponsorActiveTime();
    NSMutableArray *actions = [NSMutableArray array];
    if (handle.length != 0) {
        [actions addObject:YTMACESponsorAction(listed ? YTMACELocalized(@"Remove from whitelist")
                                                      : YTMACELocalized(@"Whitelist this channel"),
                                               listed ? @"star.fill" : @"star", NO, ^{
            YTMACESponsorToggleWhitelist(handle);
        })];
    }
    NSUInteger count = YTMACESponsorActiveSegments().count;
    [actions addObject:YTMACESponsorValueAction(YTMACELocalized(@"Available segments"),
                                                [NSString stringWithFormat:@"%lu", (unsigned long)count], @"list.bullet", ^{
        YTMACESponsorLater(^{ YTMACESponsorShowSegments(source); });
    })];
    if (YTMACESponsorMarkStart < 0.0) {
        [actions addObject:YTMACESponsorValueAction(YTMACELocalized(@"Start a segment here"), YTMACESponsorTimeText(now),
                                                    @"arrow.right.to.line", ^{
            YTMACESponsorMarkStart = YTMACESponsorActiveTime();
            YTMACESponsorMarkEnd = -1.0;
            YTMACESponsorRefreshButton();
            YTMACEShowNotice(YTMACELocalized(@"Start marked. Tap the shield again where it ends."));
        })];
    } else {
        double start = YTMACESponsorMarkStart;
        [actions addObject:YTMACESponsorValueAction(YTMACELocalized(@"End the segment here"),
            [NSString stringWithFormat:@"%@ – %@", YTMACESponsorTimeText(start), YTMACESponsorTimeText(now)],
            @"arrow.left.to.line", ^{
            double end = YTMACESponsorActiveTime();
            if (end <= YTMACESponsorMarkStart + 0.5) {
                YTMACEShowNotice(YTMACELocalized(@"The end has to be after the start"));
                return;
            }
            YTMACESponsorMarkEnd = end;
            YTMACESponsorLater(^{ YTMACESponsorPickCategory(source); });
        })];
        [actions addObject:YTMACESponsorAction(YTMACELocalized(@"Cancel the segment"), @"xmark", NO, ^{
            YTMACESponsorResetMarks();
        })];
    }
    YTMACEPresentNativeSheet(channel.length != 0 ? channel : @"SponsorBlock", title.length != 0 ? title : handle,
                             source, actions);
}

@interface YTMACESponsorMenuTarget : NSObject
+ (instancetype)shared;
- (void)open:(UIButton *)sender;
@end

@implementation YTMACESponsorMenuTarget
+ (instancetype)shared {
    static YTMACESponsorMenuTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [YTMACESponsorMenuTarget new]; });
    return target;
}

- (void)open:(UIButton *)sender {
    NSString *videoID = YTMACESponsorActiveVideoID();
    NSString *handle = YTMACESponsorActiveHandle();
    (void)handle;
    if (videoID.length == 0) {
        YTMACESponsorPresentMenu(sender, nil, nil, nil);
        return;
    }
    __weak UIButton *weakSender = sender;
    YTMACELookupChannelHandle(videoID, ^(NSString *found, NSString *channel, NSString *title) {
        if (found.length != 0) YTMACESponsorSetActiveHandle(found);
        YTMACESponsorPresentMenu(weakSender, found, channel, title);
    });
}
@end

void YTMACEInstallSponsorMenu(void) {
    YTMACERegisterOverlayConfigurator(@"sponsorblock", ^(__unused UIView *overlay, UIStackView *stack) {
        UIButton *button = YTMACEOverlayButton(stack, @"YTMACE SponsorBlock", @"shield",
                                               YTMACESponsorMenuTarget.shared, @selector(open:));
        UIImageSymbolConfiguration *configuration =
            [UIImageSymbolConfiguration configurationWithPointSize:20.0 weight:UIImageSymbolWeightMedium];
        [button setImage:[[UIImage systemImageNamed:@"shield.lefthalf.filled" withConfiguration:configuration]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
        button.hidden = !YTMACEFeatureEnabled(YTMACESponsorButtonKey);
        YTMACESponsorButton = button;
        YTMACESponsorRefreshButton();
    });
}
