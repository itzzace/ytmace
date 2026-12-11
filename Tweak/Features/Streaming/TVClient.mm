#import "../../YTMACE.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import <objc/runtime.h>

#import <Foundation/Foundation.h>
#import <objc/message.h>

static NSString *const YTMACETVName = @"TVHTML5";
static NSString *const YTMACETVVersion = @"7.20260707.07.00";
static NSString *const YTMACETVNumber = @"7";
static NSString *const YTMACETVDeviceMake = @"Sony";
static NSString *const YTMACETVDeviceModel = @"PS4";
static NSString *const YTMACETVOSName = @"PlayStation 4";
static NSString *const YTMACETVPlatform = @"GAME_CONSOLE";
static NSString *const YTMACETVUserAgent =
    @"Mozilla/5.0 (PS4; Leanback Shell) Gecko/20100101 Firefox/65.0 "
     "LeanbackShell/01.00.01.75 Sony PS4/ (PS4, , no, CH)";
static NSString *const YTMACETVWiiUUserAgent =
    @"Mozilla/5.0 (Nintendo WiiU) AppleWebKit/534.52 (KHTML, like Gecko) NX/2.1.0.8.23 NintendoBrowser/1.1.0.7579.EU";
static char YTMACETVAgentKey;
static char YTMACETVSignedInKey;
static NSString *const YTMACETVVisitorKey = @"YTMACE.Cache.TVVisitor";
static NSString *const YTMACETVTimestampKey = @"YTMACE.Cache.TVSignatureTimestamps";
static const NSTimeInterval YTMACETVVisitorLifetime = 30.0 * 24.0 * 60.0 * 60.0;

// The user agent a TV response was fetched with: its stream requests have to match it.
NSString *YTMACETVUserAgentForResponse(id response) {
    NSString *agent = response ? objc_getAssociatedObject(response, &YTMACETVAgentKey) : nil;
    return agent ?: YTMACETVUserAgent;
}

BOOL YTMACETVResponseSignedIn(id response) {
    return response != nil && objc_getAssociatedObject(response, &YTMACETVSignedInKey) != nil;
}

static NSDictionary *YTMACETVContext(NSString *visitor) {
    NSMutableDictionary *client = [@{
        @"clientName": YTMACETVName, @"clientVersion": YTMACETVVersion,
        @"platform": YTMACETVPlatform, @"deviceMake": YTMACETVDeviceMake,
        @"deviceModel": YTMACETVDeviceModel, @"osName": YTMACETVOSName, @"osVersion": @"",
        @"hl": @"en-GB", @"gl": @"GB", @"utcOffsetMinutes": @0} mutableCopy];
    if (visitor.length != 0) client[@"visitorData"] = visitor;
    return @{@"client": client, @"request": @{@"useSsl": @YES},
             @"user": @{@"lockedSafetyMode": @NO}};
}

NSDictionary<NSString *, NSString *> *YTMACETVHeaders(NSString *visitor) {
    NSMutableDictionary *headers = [@{
        @"User-Agent": YTMACETVUserAgent, @"X-YouTube-Client-Name": YTMACETVNumber,
        @"X-YouTube-Client-Version": YTMACETVVersion, @"Origin": @"https://www.youtube.com"} mutableCopy];
    if (visitor.length != 0) headers[@"X-Goog-Visitor-Id"] = visitor;
    return headers;
}

static void YTMACETVAppendField(NSMutableData *data, uint64_t key, NSData *value) {
    while (key >= 0x80) { uint8_t byte = (uint8_t)(key | 0x80); [data appendBytes:&byte length:1]; key >>= 7; }
    uint8_t last = (uint8_t)key;
    [data appendBytes:&last length:1];
    if (value == nil) return;
    uint64_t length = value.length;
    while (length >= 0x80) { uint8_t byte = (uint8_t)(length | 0x80); [data appendBytes:&byte length:1]; length >>= 7; }
    uint8_t tail = (uint8_t)length;
    [data appendBytes:&tail length:1];
    [data appendData:value];
}

NSData *YTMACETVClientInfo(void) {
    NSMutableData *data = [NSMutableData data];
    NSData *(^text)(NSString *) = ^NSData *(NSString *value) {
        return [value dataUsingEncoding:NSUTF8StringEncoding];
    };
    YTMACETVAppendField(data, (12 << 3) | 2, text(YTMACETVDeviceMake));
    YTMACETVAppendField(data, (13 << 3) | 2, text(YTMACETVDeviceModel));
    YTMACETVAppendField(data, (16 << 3) | 0, nil);
    uint8_t name = 7;
    [data appendBytes:&name length:1];
    YTMACETVAppendField(data, (17 << 3) | 2, text(YTMACETVVersion));
    YTMACETVAppendField(data, (18 << 3) | 2, text(YTMACETVOSName));
    YTMACETVAppendField(data, (21 << 3) | 2, text(@"en"));
    YTMACETVAppendField(data, (22 << 3) | 2, text(@"GB"));
    return data;
}

static NSData *YTMACETVFetch(NSURLRequest *request, NSInteger *status) {
    __block NSData *result = nil;
    __block NSInteger code = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
        result = data;
        code = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)));
    if (status != NULL) *status = code;
    return result;
}

static NSMutableURLRequest *YTMACETVRequest(NSString *path, NSDictionary *body, NSString *visitor) {
    NSURL *URL = [NSURL URLWithString:[@"https://youtubei.googleapis.com/youtubei/v1/" stringByAppendingString:path]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *headers = YTMACETVHeaders(visitor);
    for (NSString *key in headers) [request setValue:headers[key] forHTTPHeaderField:key];
    return request;
}

static NSString *YTMACETVVisitor(BOOL refresh) {
    NSDictionary *cached = YTMACEPreferenceObject(YTMACETVVisitorKey);
    if (!refresh && [cached isKindOfClass:NSDictionary.class]) {
        NSString *value = cached[@"id"];
        NSNumber *time = cached[@"time"];
        if ([value isKindOfClass:NSString.class] && value.length != 0 &&
            NSDate.date.timeIntervalSince1970 - time.doubleValue < YTMACETVVisitorLifetime) {
            return value;
        }
    }
    NSInteger status = 0;
    NSData *data = YTMACETVFetch(YTMACETVRequest(
        @"guide?prettyPrint=false&fields=responseContext.visitorData",
        @{@"context": YTMACETVContext(nil)}, nil), &status);
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSString *visitor = [json isKindOfClass:NSDictionary.class] ? json[@"responseContext"][@"visitorData"] : nil;
    if ([visitor isKindOfClass:NSString.class] && visitor.length != 0) {
        YTMACESetPreferenceObject(YTMACETVVisitorKey,
            @{@"id": visitor, @"time": @(NSDate.date.timeIntervalSince1970)});
        return visitor;
    }
    YTMACEDownloadLog(@"tv", @"visitor failed http=%ld", (long)status);
    return nil;
}

static NSString *YTMACETVFirstMatch(NSString *text, NSString *pattern) {
    if (text.length == 0) return nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return match ? [text substringWithRange:[match rangeAtIndex:1]] : nil;
}

static BOOL YTMACETVPlayer(NSString **playerID, NSString **playerJS, NSInteger *timestamp) {
    static NSString *cachedIdentifier;
    static CFAbsoluteTime cachedAt;
    NSString *identifier = nil;
    @synchronized (YTMACETVTimestampKey) {
        if (cachedIdentifier.length != 0 && CFAbsoluteTimeGetCurrent() - cachedAt < 6.0 * 60.0 * 60.0) {
            identifier = cachedIdentifier;
        }
    }
    if (identifier.length == 0) {
        NSData *api = YTMACETVFetch([NSURLRequest requestWithURL:
            [NSURL URLWithString:@"https://www.youtube.com/iframe_api"]], NULL);
        identifier = YTMACETVFirstMatch(
            api ? [[NSString alloc] initWithData:api encoding:NSUTF8StringEncoding] : nil,
            @"player\\\\?/([0-9a-f]{8})\\\\?/");
        if (identifier.length == 0) return NO;
        @synchronized (YTMACETVTimestampKey) {
            cachedIdentifier = identifier;
            cachedAt = CFAbsoluteTimeGetCurrent();
        }
    }
    *playerID = identifier;
    NSDictionary *known = YTMACEPreferenceObject(YTMACETVTimestampKey);
    NSNumber *stored = [known isKindOfClass:NSDictionary.class] ? known[identifier] : nil;
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                         inDomains:NSUserDomainMask].firstObject;
    NSString *prepared = [caches URLByAppendingPathComponent:
        [NSString stringWithFormat:@"YTMACE-player-ejs9tv-%@.js", identifier]].path;
    if (stored != nil && [NSFileManager.defaultManager fileExistsAtPath:prepared]) {
        *timestamp = stored.integerValue;
        return YES;
    }
    // The TV build of the player script: the main one breaks the challenge solver for some
    // accounts ("addOnDisposeCallback is not a function"), as yt-dlp found.
    NSString *source = nil;
    for (NSString *variant in @[@"tv-player-ias.vflset/tv-player-ias.js", @"player_ias.vflset/en_US/base.js"]) {
        NSString *address = [NSString stringWithFormat:@"https://www.youtube.com/s/player/%@/%@", identifier, variant];
        NSData *js = YTMACETVFetch([NSURLRequest requestWithURL:[NSURL URLWithString:address]], NULL);
        source = js ? [[NSString alloc] initWithData:js encoding:NSUTF8StringEncoding] : nil;
        if (source.length > 100000) break;
        source = nil;
    }
    NSString *value = YTMACETVFirstMatch(source, @"(?:signatureTimestamp|sts)\\s*:\\s*(\\d{5})");
    if (source.length == 0) return NO;
    *playerJS = source;
    *timestamp = value.integerValue;
    NSMutableDictionary *updated = [known isKindOfClass:NSDictionary.class] ? [known mutableCopy] : [NSMutableDictionary dictionary];
    if (updated.count > 8) [updated removeAllObjects];
    updated[identifier] = @(value.integerValue);
    YTMACESetPreferenceObject(YTMACETVTimestampKey, updated);
    return YES;
}

void YTMACETVFetchPlayerResponse(NSString *videoID, void (^completion)(id _Nullable response,
                                                                      NSString * _Nullable visitor,
                                                                      NSError * _Nullable error)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *(^failure)(NSString *) = ^NSError *(NSString *message) {
            YTMACEDownloadLog(@"tv", @"video=%@ %@", videoID, message);
            return [NSError errorWithDomain:@"YTMACETVClient" code:1
                                   userInfo:@{NSLocalizedDescriptionKey: message}];
        };
        NSString *playerID = nil, *playerJS = nil;
        NSInteger timestamp = 0;
        if (!YTMACETVPlayer(&playerID, &playerJS, &timestamp)) {
            completion(nil, nil, failure(@"player script unavailable"));
            return;
        }
        id response = nil;
        NSString *visitor = nil;
        NSString *reason = nil;
        NSString *agent = YTMACETVUserAgent;
        // Attempts, each only when the last refusal calls for it:
        //   PS4 with the cached visitor ID
        //   bot check     -> PS4 with a fresh visitor ID (the old one was flagged)
        //   other refusal -> Wii U: YouTube serves each TV device separately
        //   age, sign-in or members only -> PS4 signed in with the app's own account
        BOOL freshVisitorTried = NO, wiiTried = NO, signedInTried = NO;
        NSString *authHeader = nil;
        for (NSInteger attempt = 0; attempt < 4 && response == nil; attempt++) {
            if (attempt > 0) {
                NSString *text = reason.lowercaseString ?: @"";
                const BOOL bot = [text containsString:@"bot"];
                const BOOL gated = !bot && ([text containsString:@"age"] || [text containsString:@"sign in"] ||
                                            [text containsString:@"member"] || [text containsString:@"login"]);
                if (bot && !freshVisitorTried) {
                    freshVisitorTried = YES;
                    visitor = YTMACETVVisitor(YES);
                    agent = YTMACETVUserAgent;
                } else if (gated && !signedInTried) {
                    signedInTried = YES;
                    authHeader = YTMACEYouTubeAuthHeader();
                    if (authHeader.length == 0) {
                        YTMACEDownloadLog(@"tv", @"video=%@ signed-in retry skipped: not signed in", videoID);
                        break;
                    }
                    agent = YTMACETVUserAgent;
                } else if (!gated && !wiiTried) {
                    wiiTried = YES;
                    agent = YTMACETVWiiUUserAgent;
                } else {
                    break;
                }
                YTMACEDownloadLog(@"tv", @"video=%@ retry %@", videoID,
                                  authHeader ? @"signed in" : agent == YTMACETVWiiUUserAgent ? @"as Wii U" : @"fresh visitor");
            } else {
                visitor = YTMACETVVisitor(NO);
            }
            NSMutableDictionary *body = [@{
                @"context": YTMACETVContext(visitor), @"videoId": videoID,
                @"contentCheckOk": @YES, @"racyCheckOk": @YES} mutableCopy];
            if (timestamp != 0) {
                body[@"playbackContext"] = @{@"contentPlaybackContext": @{
                    @"html5Preference": @"HTML5_PREF_WANTS", @"signatureTimestamp": @(timestamp)}};
            }
            NSMutableURLRequest *request = YTMACETVRequest(@"player?alt=proto", body, visitor);
            [request setValue:agent forHTTPHeaderField:@"User-Agent"];
            if (authHeader.length != 0) [request setValue:authHeader forHTTPHeaderField:@"Authorization"];
            NSInteger status = 0;
            NSData *proto = YTMACETVFetch(request, &status);
            Class responseClass = NSClassFromString(@"YTIPlayerResponse");
            id parsed = responseClass && proto.length
                ? ((id (*)(id, SEL, id, NSError **))objc_msgSend)([responseClass alloc],
                    NSSelectorFromString(@"initWithData:error:"), proto, NULL) : nil;
            id streaming = [parsed valueForKey:@"streamingData"];
            NSString *serverURL = [streaming valueForKey:@"serverAbrStreamingURL"];
            if ([serverURL isKindOfClass:NSString.class] && serverURL.length != 0) {
                response = parsed;
            } else {
                id playability = [parsed valueForKey:@"playabilityStatus"];
                NSString *why = [playability valueForKey:@"reason"];
                reason = [why isKindOfClass:NSString.class] && why.length != 0 ? why : nil;
                if (reason == nil) reason = [NSString stringWithFormat:@"http=%ld", (long)status];
            }
        }
        if (response != nil) {
            objc_setAssociatedObject(response, &YTMACETVAgentKey, agent, OBJC_ASSOCIATION_COPY);
            if (authHeader.length != 0) objc_setAssociatedObject(response, &YTMACETVSignedInKey, @YES, OBJC_ASSOCIATION_RETAIN);
        }
        if (response == nil) reason = [@"no stream reason=" stringByAppendingString:reason ?: @"none"];
        if (response == nil) {
            completion(nil, nil, failure(reason ?: @"no response"));
            return;
        }
        id streaming = [response valueForKey:@"streamingData"];
        NSString *serverURL = [streaming valueForKey:@"serverAbrStreamingURL"];
        NSString *solved = YTMACESolveURLParameterN(playerID, playerJS, serverURL);
        if ([solved isEqualToString:serverURL] && [serverURL containsString:@"&n="]) {
            completion(nil, nil, failure(@"n challenge unsolved"));
            return;
        }
        [streaming setValue:solved forKey:@"serverAbrStreamingURL"];
        completion(response, visitor, nil);
    });
}
