#import "AiSList.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../../UI/OverlayButtonHost.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>

static NSString * const YTMACEAiSListReportKey = @"YTMACE.Preference.Feed.AIChannelReporting";
static NSString * const YTMACEAiSListNameKey = @"YTMACE.Preference.Feed.AIReportName";

BOOL YTMACEAiSListReportingEnabled(void) {
    return YTMACEFeatureEnabled(YTMACEAiSListReportKey);
}

static NSString *YTMACEAiSListHandleFromURL(NSString *url) {
    if (![url isKindOfClass:NSString.class]) return nil;
    NSRange at = [url rangeOfString:@"/@"];
    if (at.location == NSNotFound) return nil;
    NSString *handle = [url substringFromIndex:at.location + 1];
    NSRange end = [handle rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#"]];
    if (end.location != NSNotFound) handle = [handle substringToIndex:end.location];
    handle = handle.stringByRemovingPercentEncoding ?: handle;
    return handle.length >= 3 && handle.length <= 31 ? handle : nil;
}

void YTMACELookupChannelHandle(NSString *videoID, void (^completion)(NSString *handle, NSString *channel,
                                                                     NSString *title)) {
    static NSCache<NSString *, NSDictionary *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSCache new]; });
    NSDictionary *cached = videoID.length != 0 ? [cache objectForKey:videoID] : nil;
    if (cached != nil) {
        completion(cached[@"handle"], cached[@"channel"], cached[@"title"]);
        return;
    }
    NSURLComponents *components = [NSURLComponents componentsWithString:@"https://www.youtube.com/oembed"];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"url"
                                    value:[@"https://www.youtube.com/watch?v=" stringByAppendingString:videoID]],
        [NSURLQueryItem queryItemWithName:@"format" value:@"json"]
    ];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    request.timeoutInterval = 15.0;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        id json = data != nil ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *info = [json isKindOfClass:NSDictionary.class] ? json : nil;
        NSString *author = info[@"author_url"];
        NSString *name = [info[@"author_name"] isKindOfClass:NSString.class] ? info[@"author_name"] : nil;
        NSString *title = [info[@"title"] isKindOfClass:NSString.class] ? info[@"title"] : nil;
        NSString *handle = YTMACEAiSListHandleFromURL(author);
        YTMACEDebugLog(@"aislist", @"lookup video=%@ status=%ld author=%@ handle=%@ error=%@", videoID,
                       (long)status, author ?: @"-", handle ?: @"-", error.localizedDescription ?: @"-");
        if (handle.length != 0) {
            NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObject:handle forKey:@"handle"];
            if (name != nil) entry[@"channel"] = name;
            if (title != nil) entry[@"title"] = title;
            [cache setObject:entry forKey:videoID];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(handle, name, title); });
    }] resume];
}

static NSString *YTMACEAiSListResultMessage(NSInteger status) {
    switch (status) {
        case 200: return YTMACELocalized(@"Reported to AiSList");
        case 409: return YTMACELocalized(@"This channel was already reported");
        case 429: return YTMACELocalized(@"Too many reports. Try again later.");
        case 400: return YTMACELocalized(@"AiSList could not accept this report");
        default: return YTMACELocalized(@"Could not reach AiSList");
    }
}

static void YTMACEAiSListSubmit(NSString *handle, NSString *videoID, NSString *name) {
    NSDictionary *body = @{
        @"channel_handle": handle,
        @"video_url": [@"https://youtu.be/" stringByAppendingString:videoID],
        @"username": name
    };
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:@"https://api.aisloplist.com"]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"YTMACE" forHTTPHeaderField:@"User-Agent"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *text = data.length != 0 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        YTMACEDownloadLog(@"aislist", @"report %@ video=%@ status=%ld", handle, videoID, (long)status);
        YTMACEDebugLog(@"aislist", @"report response=%@ error=%@",
                       text.length > 300 ? [text substringToIndex:300] : (text ?: @"-"),
                       error.localizedDescription ?: @"-");
        dispatch_async(dispatch_get_main_queue(), ^{
            YTMACEShowNotice(YTMACEAiSListResultMessage(status));
        });
    }] resume];
}

static void YTMACEAiSListConfirm(NSString *handle, NSString *channel, NSString *videoID) {
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:YTMACEAiSListNameKey];
    if (name.length == 0) name = @"YTMACE";
    UIImage *icon = [[UIImage systemImageNamed:@"flag"] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    YTMACEPresentNativeSheet(channel.length != 0 ? channel : handle, channel.length != 0 ? handle : nil, nil, @[
        @{@"title": YTMACELocalized(@"Report as AI channel"),
          @"icon": icon ?: [UIImage new],
          @"handler": [^{ YTMACEAiSListSubmit(handle, videoID, name); } copy]}
    ]);
}

void YTMACEAiSListReportVideo(NSString *videoID) {
    if (videoID.length != 11) return;
    YTMACEShowNotice(YTMACELocalized(@"Finding channel…"));
    YTMACELookupChannelHandle(videoID, ^(NSString *handle, NSString *channel, __unused NSString *title) {
        if (handle.length == 0) {
            YTMACEShowNotice(YTMACELocalized(@"Could not find this channel's handle"));
            return;
        }
        YTMACEAiSListConfirm(handle, channel, videoID);
    });
}

static NSString *YTMACEAiSListMenuVideoID(id renderers) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:@"video_?[Ii]d:\\s*\"([A-Za-z0-9_-]{11})\""
                                                               options:0 error:NULL];
    });
    NSArray *items = [renderers isKindOfClass:NSArray.class] ? renderers : (renderers != nil ? @[renderers] : @[]);
    NSString *found = nil;
    for (id item in items) {
        NSString *dump = nil;
        @try {
            dump = [item description];
        } @catch (__unused NSException *exception) {
            continue;
        }
        if (dump.length == 0) continue;
        for (NSTextCheckingResult *match in [expression matchesInString:dump options:0
                                                                   range:NSMakeRange(0, dump.length)]) {
            NSString *videoID = [dump substringWithRange:[match rangeAtIndex:1]];
            if (found == nil) found = videoID;
            else if (![found isEqualToString:videoID]) return nil;
        }
    }
    return found;
}

id YTMACEAiSListAppendMenuAction(id renderers, id actions) {
    if (!YTMACEAiSListReportingEnabled()) return actions;
    Class actionClass = NSClassFromString(@"YTActionSheetAction");
    NSString *videoID = YTMACEAiSListMenuVideoID(renderers);
    YTMACEDebugLog(@"aislist", @"menu actions=%@ count=%lu first=%@ renderers=%@ video=%@",
                      NSStringFromClass([actions class]),
                      (unsigned long)([actions isKindOfClass:NSArray.class] ? [actions count] : 0),
                      [actions isKindOfClass:NSArray.class] ? NSStringFromClass([[actions firstObject] class]) : @"-",
                      NSStringFromClass([renderers class]), videoID ?: @"-");
    if (![actions isKindOfClass:NSArray.class] || [actions count] == 0) return actions;
    if (actionClass == Nil || ![[actions firstObject] isKindOfClass:actionClass]) return actions;
    if (videoID.length == 0) return actions;
    SEL make = NSSelectorFromString(@"actionWithTitle:iconImage:style:handler:");
    if (![actionClass respondsToSelector:make]) return actions;
    UIImage *icon = [[UIImage systemImageNamed:@"flag"]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    void (^handler)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            YTMACEAiSListReportVideo(videoID);
        });
    };
    id action = ((id (*)(id, SEL, id, id, NSInteger, id))objc_msgSend)(
        actionClass, make, YTMACELocalized(@"Report AI Channel"), icon, 0, handler);
    if (action == nil) return actions;
    YTMACEDebugLog(@"aislist", @"menu action added video=%@ count=%lu", videoID, (unsigned long)[actions count]);
    return [(NSArray *)actions arrayByAddingObject:action];
}
