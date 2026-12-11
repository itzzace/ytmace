#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

// TV Streams: play videos from the TV client's stream. The player response gets the TV
// client's streaming data, and the player's stream requests are sent as the TV client.

static IMP YTMACETVOrigInitFull;
static IMP YTMACETVOrigInitShort;
static IMP YTMACETVOrigInitRental;

// Per stream (its URL's id= value): the visitor ID and user agent its TV response was fetched with.
static NSMutableDictionary<NSString *, NSDictionary *> *YTMACETVIdentities;
static NSDictionary *YTMACETVLastIdentity;

static NSString *YTMACETVStreamKey(NSURL *URL) {
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:URL resolvingAgainstBaseURL:NO].queryItems) {
        if ([item.name isEqualToString:@"id"]) return item.value;
    }
    return nil;
}

BOOL YTMACETVPlaybackEnabled(void) {
    // Playback Fix > TV Streams; one Playback Fix mode at a time, so never alongside HLS.
    return YTMACEPlaybackFixMode() == 3;
}

static id YTMACETVGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTMACETVSet(id object, NSString *name, id value) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(object, selector, value);
    return YES;
}

// How long opening a video may wait for the TV data before playing the normal stream instead.
static const double YTMACETVWaitLimit = 0.8;
static const double YTMACETVRescueWaitLimit = 5.0;

@interface YTMACETVEntry : NSObject
@property(nonatomic, strong) dispatch_group_t group;
@property(nonatomic, strong) id response;
@property(nonatomic, copy) NSString *visitor;
@property(nonatomic, copy) NSString *failure;
@property(nonatomic) CFAbsoluteTime started;
@property(nonatomic) double fetchMs;
@end
@implementation YTMACETVEntry
@end

static NSMutableDictionary<NSString *, YTMACETVEntry *> *YTMACETVEntries;

void YTMACETVPrefetch(NSString *videoID) {
    if (!YTMACETVPlaybackEnabled() || videoID.length == 0 || YTMACETVEntries == nil) return;
    YTMACETVEntry *entry = [YTMACETVEntry new];
    @synchronized (YTMACETVEntries) {
        YTMACETVEntry *existing = YTMACETVEntries[videoID];
        // Stream URLs last hours, but keep it fresh: refetch after 10 minutes or a failure.
        if (existing != nil && existing.failure == nil && CFAbsoluteTimeGetCurrent() - existing.started < 600.0) return;
        if (YTMACETVEntries.count > 30) [YTMACETVEntries removeAllObjects];
        entry.group = dispatch_group_create();
        entry.started = CFAbsoluteTimeGetCurrent();
        YTMACETVEntries[videoID] = entry;
    }
    dispatch_group_enter(entry.group);
    YTMACETVFetchPlayerResponse(videoID, ^(id response, NSString *visitor, NSError *error) {
        entry.response = response;
        entry.visitor = visitor;
        entry.failure = response == nil ? (error.localizedDescription ?: @"no response") : nil;
        entry.fetchMs = (CFAbsoluteTimeGetCurrent() - entry.started) * 1000.0;
        dispatch_group_leave(entry.group);
    });
}

// Developer test: make Music's own response look refused (no stream, not
// playable), to check that TV Streams recovers it.
static void YTMACETVBreakForTest(id data) {
    if (data == nil || !YTMACEFeatureEnabled(@"YTMACE.Preference.Developer.BreakPlayback")) return;
    NSString *server = YTMACETVGet(YTMACETVGet(data, @"streamingData"), @"serverAbrStreamingURL");
    if ([server isKindOfClass:NSString.class] && [server containsString:@"c=TVHTML5"]) return;
    YTMACETVSet(data, @"setStreamingData:", nil);
    id playability = YTMACETVGet(data, @"playabilityStatus");
    SEL setStatus = NSSelectorFromString(@"setStatus:");
    if ([playability respondsToSelector:setStatus]) ((void (*)(id, SEL, int))objc_msgSend)(playability, setStatus, 2);
    YTMACETVSet(playability, @"setReason:", @"YTMACE test: playback broken on purpose");
    YTMACEDownloadLog(@"tvplay", @"video=%@ broken for test", YTMACETVGet(YTMACETVGet(data, @"videoDetails"), @"videoId"));
}

static void YTMACETVSwap(id data) {
    YTMACETVBreakForTest(data);
    if (!YTMACETVPlaybackEnabled() || data == nil) return;
    NSString *videoID = YTMACETVGet(YTMACETVGet(data, @"videoDetails"), @"videoId");
    if (![videoID isKindOfClass:NSString.class] || videoID.length == 0) return;
    id streaming = YTMACETVGet(data, @"streamingData");
    NSString *server = YTMACETVGet(streaming, @"serverAbrStreamingURL");
    if ([server isKindOfClass:NSString.class] && [server containsString:@"c=TVHTML5"]) return;
    id playability = YTMACETVGet(data, @"playabilityStatus");
    SEL statusGetter = NSSelectorFromString(@"status");
    const int status = [playability respondsToSelector:statusGetter]
        ? ((int (*)(id, SEL))objc_msgSend)(playability, statusGetter) : -1;
    // YouTube refused this one (no stream, or not playable): worth waiting longer, since the
    // alternative is an error screen.
    // Playability status 0 is OK in this YouTube version (a normal playable video logs 0).
    const BOOL refused = ![server isKindOfClass:NSString.class] || server.length == 0 || status != 0;
    const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    // Usually already fetched: it starts alongside YouTube's own player request.
    YTMACETVPrefetch(videoID);
    YTMACETVEntry *entry = nil;
    @synchronized (YTMACETVEntries) { entry = YTMACETVEntries[videoID]; }
    const long timedOut = entry == nil ? 1
        : dispatch_group_wait(entry.group, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)((refused ? YTMACETVRescueWaitLimit : YTMACETVWaitLimit) * NSEC_PER_SEC)));
    const double ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0;
    id tv = entry.response;
    NSString *visitor = entry.visitor;
    if (timedOut != 0 || tv == nil) {
        // Not ready in time: play the normal stream rather than freeze the app.
        YTMACEDownloadLog(@"tvplay", @"video=%@ not ready after %.0fms, normal stream error=%@", videoID, ms,
                          timedOut ? @"still fetching" : entry.failure ?: @"none");
        return;
    }
    @synchronized (YTMACETVEntries) { [YTMACETVEntries removeObjectForKey:videoID]; }
    id tvStreaming = YTMACETVGet(tv, @"streamingData");
    id tvRequestConfig = YTMACETVGet(YTMACETVGet(YTMACETVGet(tv, @"playerConfig"), @"mediaCommonConfig"),
                                     @"mediaUstreamerRequestConfig");
    SEL hasConfig = NSSelectorFromString(@"hasPlayerConfig");
    if (refused && [data respondsToSelector:hasConfig] && !((BOOL (*)(id, SEL))objc_msgSend)(data, hasConfig)) {
        // A refused response can come without a player config at all: take the TV's.
        YTMACETVSet(data, @"setPlayerConfig:", YTMACETVGet(tv, @"playerConfig"));
    }
    id mediaCommon = YTMACETVGet(YTMACETVGet(data, @"playerConfig"), @"mediaCommonConfig");
    if (tvStreaming == nil || tvRequestConfig == nil || mediaCommon == nil) {
        YTMACEDownloadLog(@"tvplay", @"video=%@ missing parts streaming=%d config=%d common=%d", videoID,
                          tvStreaming != nil, tvRequestConfig != nil, mediaCommon != nil);
        return;
    }
    const BOOL setStreaming = YTMACETVSet(data, @"setStreamingData:", tvStreaming);
    // A refused video also needs the TV's "playable" status, or the player still shows the error.
    if (refused) YTMACETVSet(data, @"setPlayabilityStatus:", YTMACETVGet(tv, @"playabilityStatus"));
    const BOOL setConfig = YTMACETVSet(mediaCommon, @"setMediaUstreamerRequestConfig:", tvRequestConfig);
    id swapped = YTMACETVGet(data, @"streamingData");
    SEL setOnesie = NSSelectorFromString(@"setHasOnesieStreamingURL:");
    if ([swapped respondsToSelector:setOnesie]) ((void (*)(id, SEL, BOOL))objc_msgSend)(swapped, setOnesie, NO);
    NSDictionary *identity = @{@"visitor": visitor ?: @"", @"agent": YTMACETVUserAgentForResponse(tv)};
    NSString *streamKey = YTMACETVStreamKey([NSURL URLWithString:YTMACETVGet(swapped, @"serverAbrStreamingURL")]);
    @synchronized (YTMACETVIdentities) {
        if (YTMACETVIdentities.count > 50) [YTMACETVIdentities removeAllObjects];
        if (streamKey.length != 0) YTMACETVIdentities[streamKey] = identity;
        YTMACETVLastIdentity = identity;
    }
    if (!setStreaming || !setConfig) {
        YTMACEDownloadLog(@"tvplay", @"video=%@ swap incomplete streaming=%d config=%d", videoID, setStreaming, setConfig);
    } else {
        YTMACEDownloadLog(@"tvplay", @"video=%@ playing TV stream%@ after %.0fms", videoID, refused ? @" (recovered)" : @"", ms);
    }
}

static id YTMACETVInitFull(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                           id qoe, id key, id context, id latency, BOOL rental) {
    YTMACETVSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, id, id, id, id, BOOL))YTMACETVOrigInitFull)(
        self, _cmd, data, date, offline, state, trailer, qoe, key, context, latency, rental);
}

static id YTMACETVInitShort(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer) {
    YTMACETVSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL))YTMACETVOrigInitShort)(
        self, _cmd, data, date, offline, state, trailer);
}

static id YTMACETVInitRental(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                             BOOL rental) {
    YTMACETVSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, BOOL))YTMACETVOrigInitRental)(
        self, _cmd, data, date, offline, state, trailer, rental);
}

#pragma mark - Stream requests

static BOOL YTMACETVReadVarint(const uint8_t *bytes, NSUInteger length, NSUInteger *offset, uint64_t *value) {
    uint64_t result = 0;
    for (int shift = 0; shift < 64 && *offset < length; shift += 7) {
        const uint8_t byte = bytes[(*offset)++];
        result |= (uint64_t)(byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) {
            *value = result;
            return YES;
        }
    }
    return NO;
}

static void YTMACETVWriteVarint(NSMutableData *data, uint64_t value) {
    while (value >= 0x80) {
        const uint8_t byte = (uint8_t)(value | 0x80);
        [data appendBytes:&byte length:1];
        value >>= 7;
    }
    const uint8_t last = (uint8_t)value;
    [data appendBytes:&last length:1];
}

static void YTMACETVWriteBytes(NSMutableData *data, uint64_t field, NSData *value) {
    YTMACETVWriteVarint(data, (field << 3) | 2);
    YTMACETVWriteVarint(data, value.length);
    [data appendData:value];
}

// Calls block for each field with its raw bytes (key included). Returns NO if the data isn't a message.
static BOOL YTMACETVEachField(NSData *message, void (^block)(uint64_t field, uint8_t wire, NSData *raw, NSData *payload)) {
    const uint8_t *bytes = (const uint8_t *)message.bytes;
    const NSUInteger length = message.length;
    NSUInteger offset = 0;
    while (offset < length) {
        const NSUInteger start = offset;
        uint64_t key = 0;
        if (!YTMACETVReadVarint(bytes, length, &offset, &key)) return NO;
        const uint8_t wire = key & 7;
        NSData *payload = nil;
        if (wire == 0) {
            uint64_t ignored = 0;
            if (!YTMACETVReadVarint(bytes, length, &offset, &ignored)) return NO;
        } else if (wire == 1) {
            offset += 8;
        } else if (wire == 2) {
            uint64_t size = 0;
            if (!YTMACETVReadVarint(bytes, length, &offset, &size) || size > length - offset) return NO;
            payload = [message subdataWithRange:NSMakeRange(offset, (NSUInteger)size)];
            offset += (NSUInteger)size;
        } else if (wire == 5) {
            offset += 4;
        } else {
            return NO;
        }
        if (offset > length) return NO;
        block(key >> 3, wire, [message subdataWithRange:NSMakeRange(start, offset - start)], payload);
    }
    return YES;
}

static NSData *YTMACETVRewriteContext(NSData *context, NSUInteger *dropped) {
    NSMutableData *rebuilt = [NSMutableData data];
    YTMACETVWriteBytes(rebuilt, 1, YTMACETVClientInfo());
    BOOL ok = YTMACETVEachField(context, ^(uint64_t field, __unused uint8_t wire, NSData *raw, __unused NSData *payload) {
        if (field == 1 || field == 2) {
            *dropped += 1;
            return;
        }
        [rebuilt appendData:raw];
    });
    return ok ? rebuilt : nil;
}

static NSData *YTMACETVRewriteBody(NSData *body, NSString **summary) {
    NSMutableData *rebuilt = [NSMutableData data];
    __block BOOL sawContext = NO;
    __block BOOL failed = NO;
    __block NSUInteger dropped = 0;
    BOOL ok = YTMACETVEachField(body, ^(uint64_t field, uint8_t wire, NSData *raw, NSData *payload) {
        if (field == 19 && wire == 2) {
            NSData *context = YTMACETVRewriteContext(payload, &dropped);
            if (context == nil) {
                failed = YES;
                return;
            }
            sawContext = YES;
            YTMACETVWriteBytes(rebuilt, 19, context);
            return;
        }
        [rebuilt appendData:raw];
    });
    if (summary != NULL) *summary = [NSString stringWithFormat:@"ok=%d context=%d dropped=%lu", ok, sawContext, (unsigned long)dropped];
    return ok && sawContext && !failed ? rebuilt : nil;
}

static NSDictionary *YTMACETVIdentityFor(NSURL *URL) {
    NSString *key = YTMACETVStreamKey(URL);
    @synchronized (YTMACETVIdentities) {
        return (key.length != 0 ? YTMACETVIdentities[key] : nil) ?: YTMACETVLastIdentity;
    }
}

NSURLRequest *YTMACETVRewriteStreamRequest(NSURLRequest *request, NSData *rawBody) {
    if (!YTMACETVPlaybackEnabled() || request == nil) return request;
    NSString *URLString = request.URL.absoluteString;
    if (![URLString containsString:@"c=TVHTML5"] || ![request.HTTPMethod.uppercaseString isEqualToString:@"POST"]) {
        return request;
    }
    NSData *body = rawBody.length != 0 ? rawBody : request.HTTPBody;
    NSString *summary = nil;
    NSData *rewritten = body.length != 0 ? YTMACETVRewriteBody(body, &summary) : nil;
    if (rewritten == nil) {
        static NSUInteger logged;
        if (logged++ < 5) YTMACEDownloadLog(@"tvplay", @"request not rewritten body=%lu %@", (unsigned long)body.length, summary ?: @"");
        return request;
    }
    NSMutableURLRequest *updated = [request mutableCopy];
    updated.HTTPBody = rewritten;
    [updated setValue:nil forHTTPHeaderField:@"Content-Encoding"];
    [updated setValue:nil forHTTPHeaderField:@"Authorization"];
    [updated setValue:nil forHTTPHeaderField:@"X-Goog-Api-Key"];
    NSDictionary *identity = YTMACETVIdentityFor(request.URL);
    NSDictionary *headers = YTMACETVHeaders(identity[@"visitor"]);
    for (NSString *key in headers) [updated setValue:headers[key] forHTTPHeaderField:key];
    if ([identity[@"agent"] length] != 0) [updated setValue:identity[@"agent"] forHTTPHeaderField:@"User-Agent"];
    return updated;
}

void YTMACEInstallTVPlaybackHooks(void) {
    // The playback break test needs these hooks even with TV Streams off.
    if (!YTMACETVPlaybackEnabled() && !YTMACEFeatureEnabled(@"YTMACE.Preference.Developer.BreakPlayback")) return;
    YTMACETVIdentities = [NSMutableDictionary dictionary];
    NSString *response = @"YTPlayerResponse";
    BOOL full = YTMACEInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:QOEController:cacheKey:cacheContext:latencyLogger:offlineRentalActivated:",
        (IMP)YTMACETVInitFull, &YTMACETVOrigInitFull);
    BOOL shortInit = YTMACEInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:",
        (IMP)YTMACETVInitShort, &YTMACETVOrigInitShort);
    BOOL rental = YTMACEInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:offlineRentalActivated:",
        (IMP)YTMACETVInitRental, &YTMACETVOrigInitRental);
    if (!full && !shortInit && !rental) YTMACEDownloadLog(@"tvplay", @"player response hooks not found");
    YTMACETVEntries = [NSMutableDictionary dictionary];
    if (!YTMACETVPlaybackEnabled()) return;
    // Warm up off the main thread a few seconds after launch: player script, challenge solver, visitor ID.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        YTMACETVFetchPlayerResponse(@"jNQXAC9IVRw", ^(__unused id response, __unused NSString *visitor,
                                                     __unused NSError *error) {});
    });
}
