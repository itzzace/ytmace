#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Captions on the TV while AirPlaying.
//
// Under AirPlay the receiver plays the HLS stream that MLHLSProxy serves (an
// AVAssetResourceLoader delegate on mlhls://localhost). Its master playlist has
// audio renditions only, so the receiver has no captions to draw, and the app's
// AirPlay caption controller (MLAVMediaCaptionController) reports no tracks,
// which greys out the CC button.
//
// This adds one SUBTITLES rendition per caption track to the master playlist.
// Each points at a one-segment playlist served here, whose segment is the
// video's WebVTT captions, tidied for a TV and also served here. It then hands
// the stream's subtitle options to the
// AirPlay caption controller. The app never does that itself: -[MLAVPlayer
// loadPlayerCaptionsForAssetPlayer:] sends them to its captionDelegate instead.
// With the options in place the CC button and the captions menu work as usual.

static NSString *const YTMACEAirPlayCaptionsKey =
    @"YTMACE.Preference.Playback.AirPlayCaptions";
static NSString *const YTMACEAirPlayCaptionsPath = @"/ytmace-captions/";
static NSString *const YTMACEAirPlayCaptionsGroup = @"ytmace-captions";
// Marks the renditions added here, so they can be told apart from options iOS
// adds to the stream on its own.
static NSString *const YTMACEAirPlayCaptionsCharacteristic =
    @"com.ytmace.caption";

static const void *YTMACEAirPlayCaptionsInfoKey = &YTMACEAirPlayCaptionsInfoKey;

static IMP OriginalSelectorInit;
static IMP OriginalSelectorInitWithHelper;
static IMP OriginalFinishWithData;
static IMP OriginalShouldWait;
static IMP OriginalLoadPlayerCaptions;
static IMP OriginalSetUpCaptionController;
static IMP OriginalStopCaptions;
static IMP OriginalSetAirPlayCaptionTrack;
static IMP OriginalAirPlayTrackName;
static IMP OriginalActiveTrackDidChange;

static const void *YTMACEAirPlayCaptionsWereOnKey =
    &YTMACEAirPlayCaptionsWereOnKey;
// What the viewer last did with captions during AirPlay. Nil until they turn
// them on or off.
static NSNumber *YTMACEAirPlayCaptionsWanted;

static id YTMACEAirPlayObject(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (receiver == nil || ![receiver respondsToSelector:selector]) return nil;
    const char *type =
        [receiver methodSignatureForSelector:selector].methodReturnType;
    if (type == NULL || type[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static long long YTMACEAirPlayInteger(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (receiver == nil || ![receiver respondsToSelector:selector]) return 0;
    const char *type =
        [receiver methodSignatureForSelector:selector].methodReturnType;
    if (type == NULL) return 0;
    if (type[0] == 'q' || type[0] == 'l' || type[0] == 'Q' || type[0] == 'L') {
        return ((long long (*)(id, SEL))objc_msgSend)(receiver, selector);
    }
    if (type[0] == 'i' || type[0] == 'I') {
        return ((int (*)(id, SEL))objc_msgSend)(receiver, selector);
    }
    if (type[0] == 'B' || type[0] == 'c') {
        return ((BOOL (*)(id, SEL))objc_msgSend)(receiver, selector);
    }
    return 0;
}

static NSString *YTMACEAirPlayVTTURL(id track) {
    NSURL *URL = YTMACECaptionTrackURL(track);
    if (URL == nil) return nil;
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:URL resolvingAgainstBaseURL:NO];
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray array];
    for (NSURLQueryItem *item in components.queryItems) {
        if (![item.name isEqualToString:@"fmt"]) [items addObject:item];
    }
    [items addObject:[NSURLQueryItem queryItemWithName:@"fmt" value:@"vtt"]];
    components.queryItems = items;
    return components.URL.absoluteString;
}

// The CC button turns on the first track in the list, so the best one goes
// first: a hand-made track in the wanted language, else an auto-generated one
// in that language, else the track YouTube marks as the default for the
// video's own audio.
// The Caption Language setting first, then the device languages.
static NSArray<NSString *> *YTMACEAirPlayWantedLanguages(void) {
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    NSString *setting = [NSUserDefaults.standardUserDefaults
        stringForKey:@"YTMACE.Preference.Playback.CaptionLanguage"];
    NSMutableArray<NSString *> *sources = [NSMutableArray array];
    if (setting.length != 0) [sources addObject:setting];
    [sources addObjectsFromArray:NSLocale.preferredLanguages];
    for (NSString *source in sources) {
        NSString *code = [source componentsSeparatedByString:@"-"]
            .firstObject.lowercaseString;
        if (code.length != 0 && ![codes containsObject:code]) {
            [codes addObject:code];
        }
        if (codes.count == 3) break;
    }
    return codes;
}

static NSUInteger YTMACEAirPlayDefaultTrack(NSArray<NSDictionary *> *tracks,
                                            id renderer,
                                            BOOL indicesMatch) {
    NSString *wanted = YTMACEAirPlayWantedLanguages().firstObject ?: @"";
    NSUInteger generated = NSNotFound;
    for (NSUInteger index = 0; index < tracks.count; index++) {
        NSDictionary *track = tracks[index];
        if (wanted.length == 0 ||
            ![[track[@"language"] lowercaseString] hasPrefix:wanted]) {
            continue;
        }
        if (![track[@"generated"] boolValue]) return index;
        if (generated == NSNotFound) generated = index;
    }
    if (generated != NSNotFound) return generated;
    if (!indicesMatch) return 0;
    id audio = YTMACEAirPlayObject(renderer, @"ml_defaultAudioTrackData");
    long long index = -1;
    if (YTMACEAirPlayInteger(audio, @"hasDefaultCaptionTrackIndex")) {
        index = YTMACEAirPlayInteger(audio, @"defaultCaptionTrackIndex");
    } else {
        id indices = YTMACEAirPlayObject(audio, @"captionTrackIndicesArray");
        SEL valueAt = NSSelectorFromString(@"valueAtIndex:");
        if (YTMACEAirPlayInteger(indices, @"count") > 0 &&
            [indices respondsToSelector:valueAt]) {
            index = ((int32_t (*)(id, SEL, NSUInteger))objc_msgSend)(
                indices, valueAt, 0);
        }
    }
    return index >= 0 && index < (long long)tracks.count
        ? (NSUInteger)index : 0;
}

// YouTube translates a caption track on request (tlang=). Offer that for each
// wanted language the video has no track in. When the video has nothing in the
// first wanted language, its translation goes first, so the CC button turns on
// captions the viewer can read.
static void YTMACEAirPlayAddTranslations(NSMutableArray<NSDictionary *> *tracks,
                                         id renderer) {
    NSDictionary *source = nil;
    for (NSDictionary *track in tracks) {
        if ([track[@"translatable"] boolValue]) {
            source = track;
            break;
        }
    }
    NSArray *languages =
        YTMACEAirPlayObject(renderer, @"translationLanguagesArray");
    if (source == nil || ![languages isKindOfClass:NSArray.class]) return;
    NSMutableSet<NSString *> *offered = [NSMutableSet set];
    for (id language in languages) {
        NSString *code = YTMACEAirPlayObject(language, @"languageCode");
        if ([code isKindOfClass:NSString.class]) {
            [offered addObject:code.lowercaseString];
        }
    }
    NSArray<NSString *> *wanted = YTMACEAirPlayWantedLanguages();
    for (NSString *code in wanted) {
        BOOL present = NO;
        for (NSDictionary *track in tracks) {
            if ([[track[@"language"] lowercaseString] hasPrefix:code]) {
                present = YES;
                break;
            }
        }
        if (present || ![offered containsObject:code]) continue;
        NSURLComponents *components =
            [NSURLComponents componentsWithString:source[@"url"]];
        NSMutableArray<NSURLQueryItem *> *items =
            [components.queryItems mutableCopy] ?: [NSMutableArray array];
        [items addObject:[NSURLQueryItem queryItemWithName:@"tlang" value:code]];
        components.queryItems = items;
        if (components.URL == nil) continue;
        NSString *label = [NSLocale.currentLocale
            localizedStringForLanguageCode:code] ?: code.uppercaseString;
        NSDictionary *translated = @{
            @"url": components.URL.absoluteString,
            @"language": code,
            @"name": [NSString stringWithFormat:
                YTMACELocalized(@"%@ (auto-translated)"), label],
            @"generated": @YES,
            @"translatable": @NO
        };
        if ([code isEqualToString:wanted.firstObject]) {
            [tracks insertObject:translated atIndex:0];
        } else {
            [tracks addObject:translated];
        }
    }
}

static void YTMACEAirPlayRememberCaptions(id streamSelector, id video) {
    if (streamSelector == nil || video == nil) return;
    @try {
        id captions = YTMACEAirPlayObject(video, @"playerCaptions");
        id renderer = YTMACEAirPlayObject(captions,
                                          @"playerCaptionsTracklistRenderer")
            ?: captions;
        NSArray *entries = YTMACEAirPlayObject(renderer, @"captionTracksArray");
        if (![entries isKindOfClass:NSArray.class] || entries.count == 0) return;
        // A live stream has no fixed length for the one-segment caption
        // playlist, so it gets no captions here.
        id details = YTMACEAirPlayObject(video, @"videoDetails");
        long long seconds = YTMACEAirPlayInteger(details, @"lengthSeconds");
        if (YTMACEAirPlayInteger(details, @"isLive") || seconds <= 0) return;
        NSMutableArray<NSDictionary *> *tracks = [NSMutableArray array];
        for (id entry in entries) {
            NSString *URL = YTMACEAirPlayVTTURL(entry);
            if (URL.length == 0) continue;
            NSString *kind = YTMACEAirPlayObject(entry, @"kind");
            [tracks addObject:@{
                @"url": URL,
                @"language": YTMACECaptionTrackLanguage(entry) ?: @"und",
                @"name": YTMACECaptionTrackLabel(entry) ?: @"Captions",
                @"generated": @([kind isKindOfClass:NSString.class] &&
                                [kind isEqualToString:@"asr"]),
                @"translatable": @(YTMACEAirPlayInteger(entry,
                                                        @"isTranslatable") != 0)
            }];
        }
        if (tracks.count == 0) return;
        NSUInteger first = YTMACEAirPlayDefaultTrack(
            tracks, renderer, tracks.count == entries.count);
        if (first > 0 && first < tracks.count) {
            NSDictionary *track = tracks[first];
            [tracks removeObjectAtIndex:first];
            [tracks insertObject:track atIndex:0];
        }
        YTMACEAirPlayAddTranslations(tracks, renderer);
        objc_setAssociatedObject(streamSelector, YTMACEAirPlayCaptionsInfoKey,
            @{@"tracks": tracks, @"seconds": @(seconds)},
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        YTMACEDebugLog(@"airplay-cc", @"%lu tracks, first=%@",
                       (unsigned long)tracks.count, tracks[0][@"name"]);
    } @catch (__unused NSException *exception) {
    }
}

static NSDictionary *YTMACEAirPlayCaptionsForProxy(id proxy) {
    id selector = YTMACEAirPlayObject(proxy, @"delegate");
    if (selector == nil) return nil;
    NSDictionary *info =
        objc_getAssociatedObject(selector, YTMACEAirPlayCaptionsInfoKey);
    return [info isKindOfClass:NSDictionary.class] ? info : nil;
}

// YouTube's WebVTT pins every cue to the left edge (align:start position:0%).
// Auto-generated tracks also let each cue run about a second into the next, so
// a TV stacks four lines that jump. Drop the cue settings, which puts captions
// at the bottom centre, and for auto-generated tracks end each cue where the
// next one starts.
static double YTMACEAirPlayCueSeconds(NSString *stamp) {
    double seconds = 0;
    for (NSString *part in [stamp componentsSeparatedByString:@":"]) {
        seconds = seconds * 60 + part.doubleValue;
    }
    return seconds;
}

static NSString *YTMACEAirPlayCueStamp(double seconds) {
    long milliseconds = lround(MAX(0, seconds) * 1000);
    return [NSString stringWithFormat:@"%02ld:%02ld:%02ld.%03ld",
            milliseconds / 3600000, (milliseconds / 60000) % 60,
            (milliseconds / 1000) % 60, milliseconds % 1000];
}

// 0 leaves captions at the bottom, where the receiver puts them by default.
// A WebVTT line setting moves them: the percentage is the distance of the cue
// box from the top of the picture.
static NSString *YTMACEAirPlayCueSettings(void) {
    NSInteger position = [NSUserDefaults.standardUserDefaults
        integerForKey:@"YTMACE.Preference.Playback.AirPlayCaptionPosition"];
    if (position == 1) return @" line:75%";
    if (position == 2) return @" line:8%";
    return @"";
}

// Auto-generated captions mark a change of speaker with ">>", written
// "&gt;&gt;" in WebVTT.
static BOOL YTMACEAirPlayHidesSpeakerMarkers(void) {
    return YTMACEFeatureEnabled(
        @"YTMACE.Preference.Playback.AirPlayHideSpeakerMarkers");
}

static NSString *YTMACEAirPlayWithoutSpeakerMarkers(NSString *text) {
    static NSRegularExpression *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        marker = [NSRegularExpression
            regularExpressionWithPattern:@"(?<!\\S)(?:&gt;|>){2,}[ \\t]*"
                                 options:0
                                   error:nil];
    });
    return [marker stringByReplacingMatchesInString:text
                                            options:0
                                              range:NSMakeRange(0, text.length)
                                       withTemplate:@""];
}

static NSData *YTMACEAirPlayTidyVTT(NSData *data, BOOL trimOverlap) {
    NSString *text = [[NSString alloc] initWithData:data
                                           encoding:NSUTF8StringEncoding];
    if (![text hasPrefix:@"WEBVTT"]) return nil;
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    BOOL hideMarkers = YTMACEAirPlayHidesSpeakerMarkers();
    NSMutableArray<NSArray *> *cues = [NSMutableArray array];
    for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
        NSArray<NSString *> *lines = [block componentsSeparatedByString:@"\n"];
        NSUInteger timing = NSNotFound;
        for (NSUInteger index = 0; index < MIN(lines.count, 2); index++) {
            if ([lines[index] containsString:@"-->"]) {
                timing = index;
                break;
            }
        }
        if (timing == NSNotFound) continue;
        NSArray<NSString *> *fields =
            [lines[timing] componentsSeparatedByString:@" "];
        if (fields.count < 3) continue;
        NSMutableArray<NSString *> *body = [NSMutableArray array];
        for (NSUInteger index = timing + 1; index < lines.count; index++) {
            NSString *line = lines[index];
            if (hideMarkers) line = YTMACEAirPlayWithoutSpeakerMarkers(line);
            if ([line stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceCharacterSet].length != 0) {
                [body addObject:line];
            }
        }
        if (body.count == 0) continue;
        [cues addObject:@[@(YTMACEAirPlayCueSeconds(fields[0])),
                          @(YTMACEAirPlayCueSeconds(fields[2])),
                          [body componentsJoinedByString:@"\n"]]];
    }
    if (cues.count == 0) return nil;
    [cues sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [a[0] compare:b[0]];
    }];
    NSString *settings = YTMACEAirPlayCueSettings();
    NSMutableString *output = [NSMutableString stringWithString:@"WEBVTT\n\n"];
    for (NSUInteger index = 0; index < cues.count; index++) {
        double start = [cues[index][0] doubleValue];
        double end = [cues[index][1] doubleValue];
        if (trimOverlap && index + 1 < cues.count) {
            end = MIN(end, [cues[index + 1][0] doubleValue]);
        }
        if (end - start < 0.05) continue;
        [output appendFormat:@"%@ --> %@%@\n%@\n\n",
            YTMACEAirPlayCueStamp(start), YTMACEAirPlayCueStamp(end),
            settings, cues[index][2]];
    }
    return [output dataUsingEncoding:NSUTF8StringEncoding];
}

static void YTMACEAirPlayLoadVTT(NSDictionary *track,
                                 void (^completion)(NSData *data)) {
    static NSCache<NSString *, NSData *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 8;
    });
    NSString *URL = track[@"url"];
    NSString *cacheKey = [NSString stringWithFormat:@"%@%@%d", URL,
        YTMACEAirPlayCueSettings(), YTMACEAirPlayHidesSpeakerMarkers()];
    NSData *cached = [cache objectForKey:cacheKey];
    if (cached != nil) {
        completion(cached);
        return;
    }
    BOOL generated = [track[@"generated"] boolValue];
    [[NSURLSession.sharedSession dataTaskWithURL:[NSURL URLWithString:URL]
        completionHandler:^(NSData *data, NSURLResponse *response,
                            NSError *error) {
        NSData *tidy = error == nil && data.length != 0
            ? YTMACEAirPlayTidyVTT(data, generated) : nil;
        YTMACEDebugLog(@"airplay-cc", @"vtt status=%ld raw=%lu tidy=%lu",
            (long)([response isKindOfClass:NSHTTPURLResponse.class]
                ? ((NSHTTPURLResponse *)response).statusCode : 0),
            (unsigned long)data.length, (unsigned long)tidy.length);
        if (tidy != nil) [cache setObject:tidy forKey:cacheKey];
        completion(tidy);
    }] resume];
}

static id YTMACEAirPlaySelectorInit(id receiver, SEL selector, id video,
                                    id config, id streamingData) {
    id result = ((id (*)(id, SEL, id, id, id))OriginalSelectorInit)(
        receiver, selector, video, config, streamingData);
    if (YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey)) {
        YTMACEAirPlayRememberCaptions(result, video);
    }
    return result;
}

static id YTMACEAirPlaySelectorInitWithHelper(id receiver, SEL selector,
                                              id video, id config,
                                              id streamingData, id helper) {
    id result = ((id (*)(id, SEL, id, id, id, id))
        OriginalSelectorInitWithHelper)(receiver, selector, video, config,
                                        streamingData, helper);
    if (YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey)) {
        YTMACEAirPlayRememberCaptions(result, video);
    }
    return result;
}

static NSString *YTMACEAirPlayAttribute(NSString *value) {
    NSString *clean = [value stringByReplacingOccurrencesOfString:@"\""
                                                       withString:@"'"];
    return [clean stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
}

// AUTOSELECT=NO keeps iOS from showing these on its own when the same stream
// plays on the phone. They only show when the CC button selects one.
static NSData *YTMACEAirPlayMasterWithCaptions(NSData *data,
                                               NSArray<NSDictionary *> *tracks) {
    NSString *master = [[NSString alloc] initWithData:data
                                             encoding:NSUTF8StringEncoding];
    if (master == nil || ![master containsString:@"#EXT-X-STREAM-INF:"]) {
        return data;
    }
    // A video with hand-made captions already has SUBTITLES renditions from
    // YouTube, for those tracks only. The ones added here cover every track,
    // so they take the place of YouTube's.
    NSRegularExpression *ownGroup = [NSRegularExpression
        regularExpressionWithPattern:@",SUBTITLES=\"[^\"]*\"|SUBTITLES=\"[^\"]*\","
                             options:0
                               error:nil];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    BOOL added = NO;
    for (NSString *line in [master componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"#EXT-X-MEDIA:"] &&
            [line containsString:@"TYPE=SUBTITLES"]) {
            continue;
        }
        if (![line hasPrefix:@"#EXT-X-STREAM-INF:"]) {
            [lines addObject:line];
            continue;
        }
        if (!added) {
            added = YES;
            for (NSUInteger index = 0; index < tracks.count; index++) {
                NSDictionary *track = tracks[index];
                NSString *name = YTMACEAirPlayAttribute(track[@"name"]);
                if ([names containsObject:name]) {
                    name = [NSString stringWithFormat:@"%@ (%@)", name,
                            track[@"language"]];
                }
                NSString *base = name;
                for (NSUInteger copy = 2; [names containsObject:name]; copy++) {
                    name = [NSString stringWithFormat:@"%@ %lu", base,
                            (unsigned long)copy];
                }
                [names addObject:name];
                [lines addObject:[NSString stringWithFormat:
                    @"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"%@\",NAME=\"%@\","
                     "LANGUAGE=\"%@\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,"
                     "CHARACTERISTICS=\"%@\","
                     "URI=\"mlhls://localhost%@%lu/captions.m3u8\"",
                    YTMACEAirPlayCaptionsGroup, name,
                    YTMACEAirPlayAttribute(track[@"language"]),
                    YTMACEAirPlayCaptionsCharacteristic,
                    YTMACEAirPlayCaptionsPath, (unsigned long)index]];
            }
        }
        NSString *variant = [ownGroup
            stringByReplacingMatchesInString:line
                                     options:0
                                       range:NSMakeRange(0, line.length)
                                withTemplate:@""];
        [lines addObject:[variant stringByAppendingFormat:@",SUBTITLES=\"%@\"",
                          YTMACEAirPlayCaptionsGroup]];
    }
    return [[lines componentsJoinedByString:@"\n"]
        dataUsingEncoding:NSUTF8StringEncoding] ?: data;
}

// Only AirPlay. When the phone plays the stream itself the CC button is left
// as YouTube made it.
static BOOL YTMACEAirPlayActive(void) {
    for (AVAudioSessionPortDescription *output in
         AVAudioSession.sharedInstance.currentRoute.outputs) {
        if ([output.portType isEqualToString:AVAudioSessionPortAirPlay]) return YES;
    }
    return NO;
}

// The phone can be playing this stream before AirPlay starts, as it does with
// Playback Fix set to HLS Streams. AirPlay then carries on with the playlist
// the phone already loaded, so the tracks have to be in it from the start.
// On the phone they stay unused: nothing selects them until the hand-over
// below, which only happens during AirPlay.
static void YTMACEAirPlayFinishWithData(id receiver, SEL selector,
                                        AVAssetResourceLoadingRequest *request,
                                        NSData *data) {
    if (YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey) &&
        [data isKindOfClass:NSData.class] &&
        [request.request.URL.path isEqualToString:@"/master.m3u8"]) {
        NSArray *tracks = YTMACEAirPlayCaptionsForProxy(receiver)[@"tracks"];
        if (tracks.count != 0) {
            data = YTMACEAirPlayMasterWithCaptions(data, tracks);
        }
    }
    ((void (*)(id, SEL, id, id))OriginalFinishWithData)(receiver, selector,
                                                         request, data);
}

static BOOL YTMACEAirPlayShouldWait(id receiver, SEL selector, id loader,
                                    AVAssetResourceLoadingRequest *request) {
    NSURL *URL = request.request.URL;
    if (![URL.path hasPrefix:YTMACEAirPlayCaptionsPath]) {
        return ((BOOL (*)(id, SEL, id, id))OriginalShouldWait)(
            receiver, selector, loader, request);
    }
    NSDictionary *info = YTMACEAirPlayCaptionsForProxy(receiver);
    NSArray<NSDictionary *> *tracks = info[@"tracks"];
    NSArray<NSString *> *parts = URL.pathComponents;
    NSUInteger index = parts.count > 2
        ? (NSUInteger)MAX(0, parts[2].integerValue) : NSNotFound;
    double seconds = [info[@"seconds"] doubleValue];
    if (index >= tracks.count || seconds <= 0) {
        [request finishLoadingWithError:
            [NSError errorWithDomain:NSURLErrorDomain
                                code:NSURLErrorFileDoesNotExist
                            userInfo:nil]];
        return YES;
    }
    if ([URL.pathExtension isEqualToString:@"vtt"]) {
        YTMACEAirPlayLoadVTT(tracks[index], ^(NSData *captions) {
            if (captions == nil) {
                [request finishLoadingWithError:
                    [NSError errorWithDomain:NSURLErrorDomain
                                        code:NSURLErrorResourceUnavailable
                                    userInfo:nil]];
                return;
            }
            request.response = [[NSURLResponse alloc]
                initWithURL:URL
                   MIMEType:@"text/vtt"
                expectedContentLength:(NSInteger)captions.length
                textEncodingName:@"UTF-8"];
            [request.dataRequest respondWithData:captions];
            [request finishLoading];
        });
        return YES;
    }
    // One segment for the whole video: the tidied WebVTT file, served above.
    NSString *playlist = [NSString stringWithFormat:
        @"#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:%ld\n"
         "#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-PLAYLIST-TYPE:VOD\n"
         "#EXTINF:%.3f,\nmlhls://localhost%@%lu/captions.vtt\n#EXT-X-ENDLIST\n",
        (long)ceil(seconds), seconds, YTMACEAirPlayCaptionsPath,
        (unsigned long)index];
    NSData *data = [playlist dataUsingEncoding:NSUTF8StringEncoding];
    request.response = [[NSURLResponse alloc]
        initWithURL:URL
           MIMEType:@"application/vnd.apple.mpegurl"
        expectedContentLength:(NSInteger)data.length
        textEncodingName:@"UTF-8"];
    [request.dataRequest respondWithData:data];
    [request finishLoading];
    return YES;
}

// iOS can add its own entries to a stream's subtitle options, such as
// on-device "Transcribed" and "Translated" ones. They show up in the captions
// menu as plain language names and draw nothing on the TV. The caption
// controller only reads -options from what it is given, so give it a stand-in
// that lists the renditions added here.
@interface YTMACEAirPlayCaptionOptions : NSObject
@property (nonatomic, copy) NSArray *options;
@end

@implementation YTMACEAirPlayCaptionOptions
@end

// Returns nil when none of the options were added here. The TV has nothing to
// draw then, and the CC button is left as the app has it.
static id YTMACEAirPlayOwnOptions(id group) {
    NSArray *options = YTMACEAirPlayObject(group, @"options");
    if (![options isKindOfClass:NSArray.class]) return nil;
    // An entry iOS derives from one of ours, such as a translation, carries
    // our mark too. iOS tags everything it generates, so check that as well.
    NSMutableArray *own = [NSMutableArray array];
    for (id option in options) {
        if ([option isKindOfClass:AVMediaSelectionOption.class] &&
            [(AVMediaSelectionOption *)option hasMediaCharacteristic:
                YTMACEAirPlayCaptionsCharacteristic] &&
            ![(AVMediaSelectionOption *)option hasMediaCharacteristic:
                @"com.apple.machine-generated"]) {
            [own addObject:option];
        }
    }
    if (own.count == 0) return nil;
    if (own.count == options.count) return group;
    YTMACEAirPlayCaptionOptions *stand = [YTMACEAirPlayCaptionOptions new];
    stand.options = own;
    return stand;
}

// The AirPlay caption controller starts with no track, but the CC button keeps
// the state it had on the phone. If captions were on, the button then shows on
// with nothing on the TV, and every tap sends "off". So start AirPlay the way
// the viewer left captions: as they were on the controller this one replaces,
// or as they last set them during AirPlay when the player starts in AirPlay.
static void YTMACEAirPlayCarryCaptionsOver(id player, id controller) {
    NSNumber *wereOn =
        objc_getAssociatedObject(player, YTMACEAirPlayCaptionsWereOnKey);
    NSNumber *wanted = wereOn ?: YTMACEAirPlayCaptionsWanted;
    SEL enable =
        NSSelectorFromString(@"enableCaptionsIfAvailableWithSelectionReason:");
    if (!wanted.boolValue || ![player respondsToSelector:enable] ||
        YTMACEAirPlayObject(controller, @"activeCaptionTrack") != nil) {
        return;
    }
    ((void (*)(id, SEL, long long))objc_msgSend)(player, enable, 1);
}

// Only MLAVMediaCaptionController, the one the app uses under AirPlay, takes
// subtitle options. The normal caption controllers do not respond to this.
static void YTMACEAirPlayOfferCaptions(id player, id assetPlayer) {
    if (!YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey)) return;
    SEL changed = NSSelectorFromString(@"playerCaptionOptionsDidChange:");
    SEL load = NSSelectorFromString(@"loadCaptionsOptionsWithCompletionHandler:");
    id controller = YTMACEAirPlayObject(player, @"captionController");
    if (![controller respondsToSelector:changed] ||
        ![assetPlayer respondsToSelector:load]) {
        return;
    }
    __weak id weakPlayer = player;
    void (^handler)(id) = ^(id group) {
        dispatch_block_t offer = ^{
            id current = YTMACEAirPlayObject(weakPlayer, @"captionController");
            id own = YTMACEAirPlayOwnOptions(group);
            if (own == nil || !YTMACEAirPlayActive() ||
                ![current respondsToSelector:changed]) {
                return;
            }
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(current, changed, own);
                YTMACEAirPlayCarryCaptionsOver(weakPlayer, current);
            } @catch (__unused NSException *exception) {
            }
        };
        if (NSThread.isMainThread) offer();
        else dispatch_async(dispatch_get_main_queue(), offer);
    };
    ((void (*)(id, SEL, id))objc_msgSend)(assetPlayer, load, handler);
}

static void YTMACEAirPlayLoadPlayerCaptions(id receiver, SEL selector,
                                            id assetPlayer) {
    ((void (*)(id, SEL, id))OriginalLoadPlayerCaptions)(receiver, selector,
                                                         assetPlayer);
    YTMACEAirPlayOfferCaptions(receiver, assetPlayer);
}

// Runs again when AirPlay starts or stops in the middle of a video, which
// replaces the caption controller.
static void YTMACEAirPlaySetUpCaptionController(id receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalSetUpCaptionController)(receiver, selector);
    YTMACEAirPlayOfferCaptions(receiver,
                               YTMACEAirPlayObject(receiver, @"assetPlayer"));
}

// Called before the caption controller is replaced, for instance when AirPlay
// starts in the middle of a video.
static void YTMACEAirPlayStopCaptions(id receiver, SEL selector) {
    if (YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey)) {
        id controller = YTMACEAirPlayObject(receiver, @"captionController");
        if (controller != nil) {
            BOOL on =
                YTMACEAirPlayObject(controller, @"activeCaptionTrack") != nil;
            objc_setAssociatedObject(receiver, YTMACEAirPlayCaptionsWereOnKey,
                                     @(on), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    ((void (*)(id, SEL))OriginalStopCaptions)(receiver, selector);
}

// A caption controller still reports to the player after AirPlay has replaced
// it. When AirPlay starts while the phone's controller is loading its track,
// the track arrives afterwards, and the app turns the CC button on for it with
// nothing on the TV. Every tap then sends "off". Such a track is not one of
// the AirPlay controller's own, so keep it from the app, and turn AirPlay
// captions on instead, as they were about to be on the phone.
static void YTMACEAirPlayActiveTrackDidChange(id receiver, SEL selector,
                                              id track, long long reason) {
    Class own = NSClassFromString(@"MLAVMediaCaptionTrack");
    // Only while AirPlay is on: the phone's own captions arrive here too.
    if (track != nil && own != Nil && ![track isKindOfClass:own] &&
        YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey) && YTMACEAirPlayActive()) {
        id controller = YTMACEAirPlayObject(receiver, @"captionController");
        if ([controller respondsToSelector:
                NSSelectorFromString(@"playerCaptionOptionsDidChange:")]) {
            objc_setAssociatedObject(receiver, YTMACEAirPlayCaptionsWereOnKey,
                                     @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            YTMACEAirPlayCarryCaptionsOver(receiver, controller);
            return;
        }
    }
    ((void (*)(id, SEL, id, long long))OriginalActiveTrackDidChange)(
        receiver, selector, track, reason);
}

// Reason 1 is the viewer using the CC button or the captions menu.
static void YTMACEAirPlaySetCaptionTrack(id receiver, SEL selector, id track,
                                         long long reason, BOOL updateLanguage) {
    if (YTMACEFeatureEnabled(YTMACEAirPlayCaptionsKey)) {
        if (track != nil) {
            YTMACEAirPlayCaptionsWanted = @YES;
        } else if (reason == 1) {
            YTMACEAirPlayCaptionsWanted = @NO;
        }
    }
    ((void (*)(id, SEL, id, long long, BOOL))OriginalSetAirPlayCaptionTrack)(
        receiver, selector, track, reason, updateLanguage);
}

// The captions menu names an AirPlay track by its language alone, so a video
// with a hand-made and an auto-generated track in one language lists the same
// name twice. Use the rendition's name, which is YouTube's name for the track.
// -displayName often drops it in favour of the language; the title in the
// option's metadata keeps it.
static id YTMACEAirPlayTrackName(id receiver, SEL selector) {
    id name = OriginalAirPlayTrackName != NULL
        ? ((id (*)(id, SEL))OriginalAirPlayTrackName)(receiver, selector) : nil;
    id option = YTMACEAirPlayObject(receiver, @"option");
    if ([option isKindOfClass:AVMediaSelectionOption.class] &&
        [(AVMediaSelectionOption *)option hasMediaCharacteristic:
            YTMACEAirPlayCaptionsCharacteristic]) {
        NSArray<AVMetadataItem *> *titles = [AVMetadataItem
            metadataItemsFromArray:((AVMediaSelectionOption *)option).commonMetadata
                           withKey:AVMetadataCommonKeyTitle
                          keySpace:AVMetadataKeySpaceCommon];
        NSString *own = titles.firstObject.stringValue;
        if (own.length != 0) return own;
    }
    return name;
}

void YTMACEInstallAirPlayCaptionHooks(void) {
    YTMACEInstallInstanceHook(
        @"MLHLSStreamSelector", @"initWithVideo:playerConfig:streamingData:",
        (IMP)YTMACEAirPlaySelectorInit, &OriginalSelectorInit);
    YTMACEInstallInstanceHook(
        @"MLHLSStreamSelector",
        @"initWithVideo:playerConfig:streamingData:fairPlayLicenseLookupHelper:",
        (IMP)YTMACEAirPlaySelectorInitWithHelper,
        &OriginalSelectorInitWithHelper);
    // The rewritten playlist points at caption playlists only the loader hook
    // serves, so skip the rewrite without it.
    if (YTMACEInstallInstanceHook(
            @"MLHLSProxy",
            @"resourceLoader:shouldWaitForLoadingOfRequestedResource:",
            (IMP)YTMACEAirPlayShouldWait, &OriginalShouldWait)) {
        YTMACEInstallInstanceHook(
            @"MLHLSProxy", @"didFinishResourceLoadingRequest:withData:",
            (IMP)YTMACEAirPlayFinishWithData, &OriginalFinishWithData);
    }
    YTMACEInstallInstanceHook(
        @"MLAVPlayer", @"loadPlayerCaptionsForAssetPlayer:",
        (IMP)YTMACEAirPlayLoadPlayerCaptions, &OriginalLoadPlayerCaptions);
    YTMACEInstallInstanceHook(
        @"MLAVPlayer", @"setUpCaptionController",
        (IMP)YTMACEAirPlaySetUpCaptionController,
        &OriginalSetUpCaptionController);
    YTMACEInstallInstanceHook(@"MLAVPlayer", @"stopCaptions",
                              (IMP)YTMACEAirPlayStopCaptions,
                              &OriginalStopCaptions);
    YTMACEInstallInstanceHook(@"MLAVPlayer",
                              @"activeCaptionTrackDidChange:reason:",
                              (IMP)YTMACEAirPlayActiveTrackDidChange,
                              &OriginalActiveTrackDidChange);
    YTMACEInstallInstanceHook(
        @"MLAVMediaCaptionController",
        @"setActiveCaptionTrack:selectionReason:updateCaptionConfigLanguage:",
        (IMP)YTMACEAirPlaySetCaptionTrack, &OriginalSetAirPlayCaptionTrack);
    YTMACEInstallInstanceHook(@"MLAVMediaCaptionTrack", @"displayName",
                              (IMP)YTMACEAirPlayTrackName,
                              &OriginalAirPlayTrackName);
}
