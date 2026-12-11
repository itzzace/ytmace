#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "../Downloads/SABRDownloader.h"

#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/message.h>
#import <objc/runtime.h>

// visionOS client identifiers from yt-dlp (Unlicense, public domain)
static NSString *const YTMACEVisionClientName    = @"VISIONOS";
static NSString *const YTMACEVisionClientVersion = @"1.02";
static NSString *const YTMACEVisionDeviceMake    = @"Apple";
static NSString *const YTMACEVisionDeviceModel   = @"RealityDevice17,1";
static NSString *const YTMACEVisionOSName        = @"visionOS";
static NSString *const YTMACEVisionOSVersion     = @"26.5.23O471";
static NSString *const YTMACEVisionUserAgent     =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 "
     "(KHTML, like Gecko) Version/26.0 Safari/605.1.15";

static const NSTimeInterval YTMACEHLSCacheLifetime = 4.0 * 60.0 * 60.0;

static IMP YTMACEHLSOrigInitFull;
static IMP YTMACEHLSOrigInitShort;
static IMP YTMACEHLSOrigInitRental;
static IMP YTMACEHLSOrigParseString;
static IMP YTMACEHLSOrigSetConstraint;
static IMP YTMACEHLSOrigPlay;
static IMP YTMACEHLSOrigPause;
static IMP YTMACEHLSOrigScrubStart;
static IMP YTMACEHLSOrigScrubEnd;

static NSMutableDictionary<NSString *, NSDictionary *> *YTMACEHLSCache;
static NSMutableDictionary<NSString *, NSMutableArray *> *YTMACEHLSPending;
static NSMutableDictionary<NSString *, id> *YTMACEHLSOriginals;

static NSMutableDictionary<NSString *, NSString *> *YTMACEHLSSources;
static NSMutableSet<NSString *> *YTMACEHLSFallbacks;
static BOOL YTMACEHLSInScrubStart;
static BOOL YTMACEHLSScrubPaused;
static NSUInteger YTMACEHLSScrubGeneration;

static BOOL YTMACEHLSEnabled(void) {
    return YTMACEPlaybackFixMode() == 2;
}

static id YTMACEHLSGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTMACEHLSBool(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static long long YTMACEHLSInteger(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return LLONG_MIN;
    const char *type = [object methodSignatureForSelector:selector].methodReturnType;
    if (type[0] == 'i') return ((int (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'q' || type[0] == 'l') return ((long long (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'B' || type[0] == 'c') return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    return LLONG_MIN;
}

static NSDictionary *YTMACEVisionContext(NSString *visitor) {
    NSMutableDictionary *client = [@{
        @"clientName": YTMACEVisionClientName,
        @"clientVersion": YTMACEVisionClientVersion,
        @"deviceMake": YTMACEVisionDeviceMake,
        @"deviceModel": YTMACEVisionDeviceModel,
        @"osName": YTMACEVisionOSName,
        @"osVersion": YTMACEVisionOSVersion,
        @"userAgent": YTMACEVisionUserAgent,
        @"hl": @"en",
        @"gl": @"US"
    } mutableCopy];
    if (visitor.length != 0) client[@"visitorData"] = visitor;
    return @{@"client": client};
}

static NSMutableURLRequest *YTMACEVisionRequest(NSString *path, NSDictionary *body, NSString *visitor) {
    NSURL *url = [NSURL URLWithString:[@"https://youtubei.googleapis.com/youtubei/v1/" stringByAppendingString:path]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 12;
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:YTMACEVisionUserAgent forHTTPHeaderField:@"User-Agent"];
    if (visitor.length != 0) [request setValue:visitor forHTTPHeaderField:@"X-Goog-Visitor-Id"];
    return request;
}

static NSString *YTMACEVisionVisitor(void) {
    NSDictionary *cached = YTMACEPreferenceObject(@"YTMACE.Cache.DirectVisitor");
    NSString *value = [cached isKindOfClass:NSDictionary.class] ? cached[@"id"] : nil;
    if ([value isKindOfClass:NSString.class] && value.length != 0) return value;
    static NSString *fetched;
    if (fetched.length != 0) return fetched;
    __block NSString *visitor = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:YTMACEVisionRequest(
        @"guide?prettyPrint=false&fields=responseContext.visitorData",
        @{@"context": YTMACEVisionContext(nil)}, nil)
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id found = [json isKindOfClass:NSDictionary.class] ? json[@"responseContext"][@"visitorData"] : nil;
        if ([found isKindOfClass:NSString.class]) visitor = found;
        if (visitor == nil) {
            YTMACEDownloadLog(@"hls", @"visitor failed http=%ld bytes=%lu error=%@",
                              [response isKindOfClass:NSHTTPURLResponse.class] ? (long)((NSHTTPURLResponse *)response).statusCode : 0L,
                              (unsigned long)data.length,
                              error != nil ? [NSString stringWithFormat:@"%@ %ld %@", error.domain, (long)error.code,
                                              error.localizedDescription] : @"none");
        }
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)));
    fetched = visitor;
    return visitor;
}

static NSString *YTMACEHLSCachedURL(NSString *videoID) {
    @synchronized (YTMACEHLSCache) {
        NSDictionary *entry = YTMACEHLSCache[videoID];
        if (entry == nil) return nil;
        if (NSDate.date.timeIntervalSince1970 - [entry[@"time"] doubleValue] > YTMACEHLSCacheLifetime) {
            [YTMACEHLSCache removeObjectForKey:videoID];
            return nil;
        }
        return entry[@"url"];
    }
}

static void YTMACEHLSFetchVisionThen(NSString *videoID, void (^done)(BOOL ready));

static void YTMACEHLSFetchVision(NSString *videoID) {
    YTMACEHLSFetchVisionThen(videoID, nil);
}

static void YTMACEHLSFetchVisionThen(NSString *videoID, void (^done)(BOOL ready)) {
    @synchronized (YTMACEHLSCache) {
        const BOOL cached = YTMACEHLSCachedURL(videoID) != nil;
        if (cached) {
            if (done != nil) done(YES);
            return;
        }
        NSMutableArray *waiters = YTMACEHLSPending[videoID];
        if (waiters != nil) {
            if (done != nil) [waiters addObject:[done copy]];
            return;
        }
        waiters = [NSMutableArray array];
        if (done != nil) [waiters addObject:[done copy]];
        YTMACEHLSPending[videoID] = waiters;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *visitor = YTMACEVisionVisitor();
        NSDictionary *body = @{
            @"context": YTMACEVisionContext(visitor),
            @"videoId": videoID,
            @"contentCheckOk": @YES,
            @"racyCheckOk": @YES
        };
        [[NSURLSession.sharedSession dataTaskWithRequest:YTMACEVisionRequest(@"player?prettyPrint=false", body, visitor)
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSDictionary *root = [json isKindOfClass:NSDictionary.class] ? json : @{};
            const NSInteger http = [response isKindOfClass:NSHTTPURLResponse.class]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            NSDictionary *playability = [root[@"playabilityStatus"] isKindOfClass:NSDictionary.class]
                ? root[@"playabilityStatus"] : @{};
            NSDictionary *streaming = [root[@"streamingData"] isKindOfClass:NSDictionary.class]
                ? root[@"streamingData"] : @{};
            NSString *hls = [streaming[@"hlsManifestUrl"] isKindOfClass:NSString.class] ? streaming[@"hlsManifestUrl"] : nil;
            NSArray *waiters;
            @synchronized (YTMACEHLSCache) {
                waiters = [YTMACEHLSPending[videoID] copy];
                [YTMACEHLSPending removeObjectForKey:videoID];
                if (hls.length != 0) {
                    YTMACEHLSCache[videoID] = @{@"url": hls, @"time": @(NSDate.date.timeIntervalSince1970)};
                }
            }
            if (hls.length == 0) {
                // A missing status means the request itself failed (network,
                // proxy, non-JSON reply), not that YouTube refused the video.
                YTMACEDownloadLog(@"hls", @"vision video=%@ playability=%@ reason=%@ http=%ld bytes=%lu visitor=%d error=%@",
                                  videoID, playability[@"status"] ?: @"-", playability[@"reason"] ?: @"-", (long)http,
                                  (unsigned long)data.length, visitor.length != 0,
                                  error != nil ? [NSString stringWithFormat:@"%@ %ld %@", error.domain, (long)error.code,
                                                  error.localizedDescription] : @"none");
            }
            for (void (^waiter)(BOOL) in waiters) waiter(hls.length != 0);
        }] resume];
    });
}

static NSString *YTMACEHLSLastVideo;

BOOL YTMACEHLSBeginFallback(NSString *videoID, void (^ready)(BOOL available)) {
    if (!YTMACEHLSEnabled() || YTMACEHLSSources == nil) return NO;
    @synchronized (YTMACEHLSSources) {
        // the player has no video yet when the manifest fails on load
        if (videoID.length == 0) videoID = YTMACEHLSLastVideo;
        if (videoID.length == 0) return NO;
        if (![YTMACEHLSSources[videoID] isEqualToString:@"ios"]) return NO;
        if ([YTMACEHLSFallbacks containsObject:videoID]) return YES;
        [YTMACEHLSFallbacks addObject:videoID];
    }
    YTMACEHLSFetchVisionThen(videoID, ^(BOOL available) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ready(available);
            @synchronized (YTMACEHLSSources) {
                [YTMACEHLSFallbacks removeObject:videoID];
            }
        });
    });
    return YES;
}

id YTMACEHLSOriginalResponse(NSString *videoID) {
    if (videoID.length == 0 || YTMACEHLSOriginals == nil) return nil;
    @synchronized (YTMACEHLSOriginals) {
        return YTMACEHLSOriginals[videoID];
    }
}

static void YTMACEHLSKeepOriginal(NSString *videoID, id data) {
    if (![data respondsToSelector:@selector(copyWithZone:)]) return;
    id copy = [data copy];
    if (copy == nil) return;
    @synchronized (YTMACEHLSOriginals) {
        if (YTMACEHLSOriginals.count > 20) [YTMACEHLSOriginals removeAllObjects];
        YTMACEHLSOriginals[videoID] = copy;
    }
}

static void YTMACEHLSSwap(id data) {
    if (!YTMACEHLSEnabled() || data == nil) return;
    NSString *videoID = YTMACEHLSGet(YTMACEHLSGet(data, @"videoDetails"), @"videoId");
    if (![videoID isKindOfClass:NSString.class] || videoID.length == 0) {
        YTMACEDebugLog(@"hls", @"skip no video id class=%@", NSStringFromClass([data class]));
        return;
    }
    id streaming = YTMACEHLSGet(data, @"streamingData");
    if (streaming == nil) {
        YTMACEDebugLog(@"hls", @"skip video=%@ no streaming data", videoID);
        return;
    }
    if (YTMACEHLSBool(streaming, @"isLivePlayback")) {
        YTMACEDebugLog(@"hls", @"skip video=%@ live", videoID);
        return;
    }
    SEL setHLS = NSSelectorFromString(@"setHlsManifestURL:");
    SEL setSABR = NSSelectorFromString(@"setHasServerAbrStreamingURL:");
    SEL setOnesie = NSSelectorFromString(@"setHasOnesieStreamingURL:");
    if (![streaming respondsToSelector:setHLS] || ![streaming respondsToSelector:setSABR] ||
        ![streaming respondsToSelector:setOnesie]) {
        YTMACEDebugLog(@"hls", @"skip video=%@ setters missing class=%@", videoID,
                       NSStringFromClass([streaming class]));
        return;
    }
    NSString *ios = YTMACEHLSGet(streaming, @"hlsManifestURL");
    if (![ios isKindOfClass:NSString.class]) ios = nil;
    const NSUInteger token = YTMACESABRPoTokenLength();
    const BOOL untrusted = token > 0 && token < 100;
    YTMACEHLSFetchVision(videoID);
    NSString *vision = YTMACEHLSCachedURL(videoID);
    if (vision.length == 0 && (untrusted || ios.length == 0)) {
        const CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 1.5;
        while (vision.length == 0 && CFAbsoluteTimeGetCurrent() < deadline) {
            usleep(20000);
            vision = YTMACEHLSCachedURL(videoID);
        }
    }
    YTMACEDebugLog(@"hls", @"check video=%@ token=%lu ios=%d vision=%d", videoID, (unsigned long)token,
                   ios.length != 0, vision.length != 0);
    YTMACEDownloadLog(@"hls", @"manifests video=%@ ios=%@ vision=%@", videoID, ios ?: @"-", vision ?: @"-");
    NSString *chosen = vision.length != 0 ? vision : ios;
    if (chosen.length == 0) {
        YTMACEDownloadLog(@"hls", @"skip video=%@ no manifest", videoID);
        return;
    }
    YTMACEHLSKeepOriginal(videoID, data);
    ((void (*)(id, SEL, id))objc_msgSend)(streaming, setHLS, chosen);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(streaming, setSABR, NO);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(streaming, setOnesie, NO);
    NSMutableArray *formats = YTMACEHLSGet(streaming, @"adaptiveFormatsArray");
    if ([formats respondsToSelector:@selector(removeAllObjects)]) [formats removeAllObjects];
    @synchronized (YTMACEHLSSources) {
        if (YTMACEHLSSources.count > 50) [YTMACEHLSSources removeAllObjects];
        YTMACEHLSSources[videoID] = vision.length != 0 ? @"vision" : @"ios";
        YTMACEHLSLastVideo = [videoID copy];
    }
    YTMACEDownloadLog(@"hls", @"swap video=%@ source=%@ url=%@", videoID, vision.length != 0 ? @"vision" : @"ios", chosen);
}

static id YTMACEHLSInitFull(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                            id qoe, id key, id context, id latency, BOOL rental) {
    YTMACEHLSSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, id, id, id, id, BOOL))YTMACEHLSOrigInitFull)(
        self, _cmd, data, date, offline, state, trailer, qoe, key, context, latency, rental);
}

static id YTMACEHLSInitShort(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer) {
    YTMACEHLSSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL))YTMACEHLSOrigInitShort)(
        self, _cmd, data, date, offline, state, trailer);
}

static id YTMACEHLSInitRental(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                              BOOL rental) {
    YTMACEHLSSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, BOOL))YTMACEHLSOrigInitRental)(
        self, _cmd, data, date, offline, state, trailer, rental);
}

static BOOL YTMACEHLSDeviceDecodesVP9(void) {
    static BOOL supported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        supported = VTIsHardwareDecodeSupported('vp09');
        YTMACEDownloadLog(@"hls", @"device vp9=%d", supported);
    });
    return supported;
}

static NSString *YTMACEHLSFilterManifest(NSString *text) {
    if (![text containsString:@"vp09"] || YTMACEHLSDeviceDecodesVP9()) return text;
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    NSUInteger dropped = 0, total = 0;
    BOOL skipNext = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (skipNext) {
            skipNext = NO;
            if (![line hasPrefix:@"#"]) continue;
        }
        if ([line hasPrefix:@"#EXT-X-STREAM-INF"]) {
            total++;
            if ([line containsString:@"vp09"]) {
                dropped++;
                skipNext = YES;
                continue;
            }
        }
        [kept addObject:line];
    }
    if (dropped == 0 || dropped == total) return text;
    return [kept componentsJoinedByString:@"\n"];
}

static id YTMACEHLSParseString(id self, SEL _cmd, NSString *string, NSError **error) {
    if (YTMACEHLSEnabled() && [string isKindOfClass:NSString.class]) string = YTMACEHLSFilterManifest(string);
    return ((id (*)(id, SEL, id, NSError **))YTMACEHLSOrigParseString)(self, _cmd, string, error);
}

static BOOL YTMACEHLSSameConstraint(id current, id incoming) {
    if (current == incoming) return YES;
    if (current == nil || incoming == nil) return NO;
    if ([current isEqual:incoming]) return YES;
    if ([current class] != [incoming class]) return NO;
    for (NSString *key in @[@"videoQualitySetting", @"stickyResolutionCap", @"disableTrack"]) {
        if (YTMACEHLSInteger(current, key) != YTMACEHLSInteger(incoming, key)) return NO;
    }
    id currentLabel = YTMACEHLSGet(current, @"qualityLabel");
    id incomingLabel = YTMACEHLSGet(incoming, @"qualityLabel");
    return currentLabel == incomingLabel || [currentLabel isEqual:incomingLabel];
}

static void YTMACEHLSSetConstraint(id self, SEL _cmd, id constraint) {
    if (YTMACEHLSSameConstraint(YTMACEHLSGet(self, @"videoFormatConstraint"), constraint)) return;
    ((void (*)(id, SEL, id))YTMACEHLSOrigSetConstraint)(self, _cmd, constraint);
}

static void YTMACEHLSScrubStart(id self, SEL _cmd, BOOL bar) {
    YTMACEHLSScrubPaused = NO;
    YTMACEHLSScrubGeneration++;
    YTMACEHLSInScrubStart = YES;
    ((void (*)(id, SEL, BOOL))YTMACEHLSOrigScrubStart)(self, _cmd, bar);
    YTMACEHLSInScrubStart = NO;
}

static void YTMACEHLSScrubEnd(id self, SEL _cmd, BOOL bar, BOOL cancelled, int source) {
    ((void (*)(id, SEL, BOOL, BOOL, int))YTMACEHLSOrigScrubEnd)(self, _cmd, bar, cancelled, source);
    if (!YTMACEHLSScrubPaused) return;
    const NSUInteger generation = YTMACEHLSScrubGeneration;
    __weak id weakOverlay = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id overlay = weakOverlay;
        if (overlay == nil || !YTMACEHLSScrubPaused || generation != YTMACEHLSScrubGeneration) return;
        YTMACEHLSScrubPaused = NO;
        SEL play = NSSelectorFromString(@"didPressPlay:");
        if ([overlay respondsToSelector:play]) ((void (*)(id, SEL, id))objc_msgSend)(overlay, play, nil);
    });
}

static void YTMACEHLSPlay(id self, SEL _cmd) {
    YTMACEHLSScrubPaused = NO;
    ((void (*)(id, SEL))YTMACEHLSOrigPlay)(self, _cmd);
}

static void YTMACEHLSPause(id self, SEL _cmd, int reason) {
    if (YTMACEHLSInScrubStart) YTMACEHLSScrubPaused = YES;
    ((void (*)(id, SEL, int))YTMACEHLSOrigPause)(self, _cmd, reason);
}

void YTMACEInstallHLSPlaybackHooks(void) {
    if (!YTMACEHLSEnabled()) return;
    YTMACEDownloadLog(@"hls", @"enabled");
    YTMACEHLSCache = [NSMutableDictionary dictionary];
    YTMACEHLSPending = [NSMutableDictionary dictionary];
    YTMACEHLSOriginals = [NSMutableDictionary dictionary];
    YTMACEHLSSources = [NSMutableDictionary dictionary];
    YTMACEHLSFallbacks = [NSMutableSet set];
    NSString *response = @"YTPlayerResponse";
    YTMACEInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:QOEController:cacheKey:cacheContext:latencyLogger:offlineRentalActivated:",
        (IMP)YTMACEHLSInitFull, &YTMACEHLSOrigInitFull);
    YTMACEInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:",
        (IMP)YTMACEHLSInitShort, &YTMACEHLSOrigInitShort);
    YTMACEInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:offlineRentalActivated:",
        (IMP)YTMACEHLSInitRental, &YTMACEHLSOrigInitRental);
    YTMACEInstallInstanceHook(@"MLHLSMasterPlaylistParser", @"parseFromString:error:",
        (IMP)YTMACEHLSParseString, &YTMACEHLSOrigParseString);
    YTMACEInstallInstanceHook(@"MLAVPlayer", @"setVideoFormatConstraint:",
        (IMP)YTMACEHLSSetConstraint, &YTMACEHLSOrigSetConstraint);
    YTMACEInstallInstanceHook(@"MLAVPlayer", @"play", (IMP)YTMACEHLSPlay, &YTMACEHLSOrigPlay);
    YTMACEInstallInstanceHook(@"MLAVPlayer", @"pauseWithStoppageReason:",
        (IMP)YTMACEHLSPause, &YTMACEHLSOrigPause);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didStartPlayerBarScrubbingWithGestureOriginatingInPlayerBar:",
        (IMP)YTMACEHLSScrubStart, &YTMACEHLSOrigScrubStart);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didEndPlayerBarScrubbingWithGestureOriginatingInPlayerBar:withSeekCancelled:seekSource:",
        (IMP)YTMACEHLSScrubEnd, &YTMACEHLSOrigScrubEnd);
}
