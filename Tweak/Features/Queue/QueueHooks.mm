#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadCoordinator.h"
#import "../Downloads/DownloadLog.h"
#import "../Downloads/SABRDownloader.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const YTMACEQueueKey = @"YTMACE.Preference.Playback.LocalQueue";

static NSString *YTMACEQueueClip(id object, NSUInteger limit);
static NSUInteger YTMACEQueueIndexOfVideo(NSString *videoID);
static NSUInteger YTMACEQueueCurrentIndex(void);
static NSString *YTMACEQueueOpenVideoID(void);
static NSUInteger YTMACEQueueUpcomingIndex(NSString *playing);
static void YTMACEQueueRemoveAt(NSUInteger index);
static BOOL YTMACEQueueVideoIsOpen(void);
static NSString *YTMACEQueueDescribeHost(id candidate);
static void YTMACEQueuePruneController(void);
static NSString *YTMACEQueueCursor(void);
static NSUInteger YTMACEQueueNextIndex(void);
static id YTMACEQueueWatchCommand(NSString *videoID);
static BOOL YTMACEQueueSendCommand(id command, NSString *videoID);
static BOOL YTMACEQueueOpenMinimized(NSString *videoID);
static BOOL YTMACEQueueNoteStarted(NSString *videoID);
static id YTMACEQueueItemMenu(NSString *videoID);
static BOOL YTMACEQueueIsActive(void);
static NSString *YTMACEQueueCurrentVideoID(void);
static id YTMACEQueueValue(id object, NSArray<NSString *> *keys);
static id YTMACEQueueSentinelCommand(NSString *action, NSString *videoID);
static void YTMACEQueueRefreshPanel(void);
static void YTMACEQueueRebuildWatchPage(void);
static void YTMACEQueueRestoreLoopMode(id controller);
static long long YTMACEQueueSavedLoopMode(void);
static void YTMACEQueueStoreLoopMode(long long mode);
static void YTMACEQueueApplyLoopMode(id controller, long long mode);
static void YTMACEQueueAppendToController(NSDictionary *entry,
                                          NSUInteger insertIndex);

static IMP OriginalDiscoveryExecute;
static IMP OriginalPanelParse;
static IMP OriginalResponsePanel;
static IMP OriginalSetWatchNext;
static IMP OriginalPrepareWatchNext;
static IMP OriginalViewUpdateWatchNext;
static IMP OriginalPanelInit;
static IMP OriginalPanelInitQueue;
static IMP OriginalQueueControllerInit;
static IMP OriginalDidPressNext;
static IMP OriginalDidPressPrevious;
static IMP OriginalAutonavPlayNext;
static IMP OriginalMoveItem;
static IMP OriginalRemoveItem;
static IMP OriginalRemoveIndex;
static IMP OriginalClearQueue;
static IMP OriginalIsQueue;
static IMP OriginalHasQueueContents;
static IMP OriginalCanMoveItem;
static IMP OriginalNextVideoTitle;
static IMP OriginalNextVideoIndex;
static IMP OriginalReplaceAutoplay;
static IMP OriginalSetCanReorder;
static IMP OriginalAllowsReordering;
static IMP OriginalCellControllerSetCell;
static IMP OriginalCellPrepareForReuse;
static IMP OriginalAlphaForIndex;
static IMP OriginalUpdateCellForIndex;
static IMP OriginalSlideLayoutSubviews;
static NSTimeInterval YTMACEQueueActiveVideoTime;
static IMP OriginalSetVideoCountText;
static IMP OriginalDidTapShuffle;
static IMP OriginalDidTapLoop;
static IMP OriginalDidTapAction;
static IMP OriginalAutonavHasNext;
static IMP OriginalAutonavHasPrevious;
static IMP OriginalQueueHasNext;
static IMP OriginalQueueHasPrevious;
static IMP OriginalNextNavigable;
static IMP OriginalPreviousNavigable;
static IMP OriginalPanelByline;
static NSString *const YTMACEQueueLoopKey = @"YTMACE.Preference.Playback.QueueLoopMode";
static __weak id YTMACEQueuePlayerViewController;
static NSString *YTMACEQueueCurrentOverride;
static NSString *YTMACEQueueActiveVideo;
static __weak id YTMACEQueuePanelController;
static __weak id YTMACEQueueControllerInstance;
static id YTMACELastWatchNextResponse;
static BOOL YTMACEQueuePanelInjected;
static __weak id YTMACEQueueWatchViewController;
static IMP OriginalRouterHandle;
static IMP OriginalRouterHandleCompletion;
static IMP OriginalScopedRouterHandle;
static IMP OriginalScopedRouterHandleCompletion;

static NSMutableArray<NSDictionary *> *YTMACEQueueItems;
static __weak id YTMACEQueueResponder;
static NSString *YTMACEQueueAdvancedFromVideoID;
static BOOL YTMACEQueueSyncSuppressed;

// The cursor is the queue item that most recently played. Items after it are
// upcoming; nil means the queue was built while idle and has not started yet.
static NSString *const YTMACEQueueCursorKey = @"YTMACE.Queue.Cursor";

static NSString *YTMACEQueueCursor(void) {
    id value = [NSUserDefaults.standardUserDefaults
        objectForKey:YTMACEQueueCursorKey];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

// Set once the last queued video has played to the end with no loop.
static NSString *const YTMACEQueueFinishedKey = @"YTMACE.Queue.Finished";

static BOOL YTMACEQueueFinished(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:YTMACEQueueFinishedKey];
}

static void YTMACEQueueSetFinished(BOOL finished) {
    if (finished == YTMACEQueueFinished()) return;
    [NSUserDefaults.standardUserDefaults setBool:finished
                                          forKey:YTMACEQueueFinishedKey];
}

static void YTMACEQueueSetCursor(NSString *videoID) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (videoID.length == 0) {
        [defaults removeObjectForKey:YTMACEQueueCursorKey];
    } else if (![videoID isEqualToString:YTMACEQueueCursor()]) {
        [defaults setObject:videoID forKey:YTMACEQueueCursorKey];
    }
}

static NSString *YTMACEQueueStorePath(void) {
    NSString *documents = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (documents.length == 0) return nil;
    NSString *folder = [documents stringByAppendingPathComponent:@"YTMACE"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];
    return [folder stringByAppendingPathComponent:@"queue.plist"];
}

static void YTMACEQueueSave(void) {
    NSString *path = YTMACEQueueStorePath();
    if (path.length == 0) return;
    if (YTMACEQueueItems.count == 0) {
        [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        YTMACEQueueSetCursor(nil);
        YTMACEQueueSetFinished(NO);
        return;
    }
    [YTMACEQueueItems writeToFile:path atomically:YES];
}

static NSMutableArray<NSDictionary *> *YTMACEQueue(void) {
    if (YTMACEQueueItems != nil) return YTMACEQueueItems;
    NSString *path = YTMACEQueueStorePath();
    NSArray *stored = path.length != 0
        ? [NSArray arrayWithContentsOfFile:path]
        : nil;
    YTMACEQueueItems = stored != nil ? [stored mutableCopy] : [NSMutableArray array];
    return YTMACEQueueItems;
}

BOOL YTMACEQueueHasItems(void) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    return YTMACEQueueNextIndex() != NSNotFound;
}

// True when the queue decides what plays after the current video, including
// a video opened outside the queue while queued videos are still waiting.
BOOL YTMACEQueueOwnsCurrentVideo(void) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    return YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID()) != NSNotFound ||
        YTMACEQueueNextIndex() != NSNotFound;
}

static NSString *YTMACEQueueVideoIDFromParams(NSData *data, int *position) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    const NSUInteger length = data.length;
    if (position != NULL) *position = 0;
    for (NSUInteger index = 0; index + 1 < length; index++) {
        if (bytes[index] == 0x08 && (bytes[index + 1] == 0x02 ||
                                     bytes[index + 1] == 0x03)) {
            if (position != NULL) *position = bytes[index + 1];
            break;
        }
    }
    for (NSUInteger index = 0; index + 12 < length; index++) {
        if (bytes[index] != 0x0a || bytes[index + 1] != 0x0b) continue;
        NSString *candidate = [[NSString alloc]
            initWithBytes:bytes + index + 2 length:11
                 encoding:NSUTF8StringEncoding];
        if (candidate.length != 11) continue;
        NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"]
            invertedSet];
        if ([candidate rangeOfCharacterFromSet:invalid].location != NSNotFound) {
            continue;
        }
        return candidate;
    }
    return nil;
}

static NSString *YTMACEQueueDiscoveryParams(id command) {
    NSString *dump = nil;
    @try {
        dump = [command description];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    if (dump.length == 0) return nil;
    if (![dump containsString:@"discovery_params"]) return nil;
    // A plain video tap carries discovery params too; only treat a command
    // as a queue add when it is not a bare watch endpoint.
    const BOOL watch = [dump containsString:@"watch_endpoint"] ||
        [dump containsString:@"watchEndpoint"];
    if (watch && [dump rangeOfString:@"queue"
                             options:NSCaseInsensitiveSearch].location == NSNotFound) {
        return nil;
    }
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression
            regularExpressionWithPattern:@"discovery_params:\\s*\"([^\"]+)\""
                                 options:0
                                   error:NULL];
    });
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
        range:NSMakeRange(0, dump.length)];
    if (match == nil) return nil;
    return [dump substringWithRange:[match rangeAtIndex:1]];
}

static NSString *YTMACEQueueTitleNearView(id view) {
    UIView *current = [view isKindOfClass:UIView.class] ? view : nil;
    NSString *best = nil;
    for (NSUInteger depth = 0; depth < 6 && current != nil; depth++) {
        NSString *label = current.accessibilityLabel;
        if (label.length > best.length) best = label;
        current = current.superview;
    }
    if (best.length < 6) return nil;
    return best;
}


static void YTMACEQueueUpdateEntry(NSString *videoID, NSString *title,
                                   NSString *author, NSString *length) {
    if (videoID.length == 0 || title.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray *queue = YTMACEQueue();
        for (NSUInteger index = 0; index < queue.count; index++) {
            if (![queue[index][@"videoId"] isEqualToString:videoID]) continue;
            NSMutableDictionary *entry = [queue[index] mutableCopy];
            entry[@"title"] = title;
            if (author.length != 0) entry[@"author"] = author;
            if (length.length != 0) entry[@"length"] = length;
            queue[index] = entry;
            YTMACEQueueSave();
            YTMACEQueueRefreshPanel();
            break;
        }
    });
}


static id YTMACEQueueValue(id object, NSArray<NSString *> *keys) {
    if (object == nil) return nil;
    for (NSString *key in keys) {
        SEL selector = NSSelectorFromString(key);
        if (![object respondsToSelector:selector]) continue;
        NSMethodSignature *signature =
            [object methodSignatureForSelector:selector];
        const char *type = signature.methodReturnType;
        if (type == NULL) continue;
        if (strcmp(type, @encode(id)) == 0) {
            NSInvocation *invocation =
                [NSInvocation invocationWithMethodSignature:signature];
            invocation.selector = selector;
            [invocation invokeWithTarget:object];
            void *raw = NULL;
            [invocation getReturnValue:&raw];
            id value = (__bridge id)raw;
            if (value != nil) return value;
            continue;
        }
        if (strcmp(type, @encode(int)) == 0 ||
            strcmp(type, @encode(unsigned int)) == 0 ||
            strcmp(type, @encode(long long)) == 0 ||
            strcmp(type, @encode(unsigned long long)) == 0) {
            NSInvocation *invocation =
                [NSInvocation invocationWithMethodSignature:signature];
            invocation.selector = selector;
            [invocation invokeWithTarget:object];
            long long number = 0;
            [invocation getReturnValue:&number];
            if (number != 0) return @(number);
        }
    }
    return nil;
}

static id YTMACEQueueVideoDetails(id response) {
    id details = YTMACEQueueValue(response, @[@"videoDetails"]);
    if (details != nil) return details;
    for (NSString *wrapper in @[@"playerData", @"playerResponse",
                                @"playerResponseData"]) {
        id inner = YTMACEQueueValue(response, @[wrapper]);
        details = YTMACEQueueValue(inner, @[@"videoDetails"]);
        if (details != nil) return details;
    }
    return nil;
}

static NSString *YTMACEQueueLengthText(NSString *seconds) {
    const NSInteger total = seconds.integerValue;
    if (total <= 0) return nil;
    const NSInteger hours = total / 3600;
    const NSInteger minutes = (total % 3600) / 60;
    const NSInteger remainder = total % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hours,
            (long)minutes, (long)remainder];
    }
    return [NSString stringWithFormat:@"%ld:%02ld", (long)minutes,
        (long)remainder];
}

static void YTMACEQueueFetchFromOEmbed(NSString *videoID) {
    NSString *address = [NSString stringWithFormat:
        @"https://www.youtube.com/oembed?url=https%%3A%%2F%%2Fwww.youtube.com"
        @"%%2Fwatch%%3Fv%%3D%@&format=json", videoID];
    NSURL *url = [NSURL URLWithString:address];
    if (url == nil) return;
    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithURL:url
      completionHandler:^(NSData *data, __unused NSURLResponse *response,
                          __unused NSError *error) {
        if (data.length == 0) return;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data
            options:0 error:NULL];
        if (![json isKindOfClass:NSDictionary.class]) return;
        YTMACEQueueUpdateEntry(videoID, json[@"title"], json[@"author_name"],
                               nil);
    }];
    [task resume];
}

static void YTMACEQueueFetchTitle(NSString *videoID) {
    if (videoID.length == 0) return;
    static NSMutableSet<NSString *> *pending;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pending = [NSMutableSet set];
    });
    @synchronized (pending) {
        if ([pending containsObject:videoID]) return;
        [pending addObject:videoID];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @synchronized (pending) {
            [pending removeObject:videoID];
        }
    });
    YTMACEQueueFetchFromOEmbed(videoID);
    YTMACEResolvePlayerResponse(videoID, ^(id response, __unused NSError *error) {
        id details = YTMACEQueueVideoDetails(response);
        id rawTitle = YTMACEQueueValue(details, @[@"title"]);
        NSString *title = [rawTitle isKindOfClass:NSString.class] ? rawTitle : nil;
        id rawAuthor = YTMACEQueueValue(details,
            @[@"author", @"channelTitle", @"ownerChannelName"]);
        NSString *author = [rawAuthor isKindOfClass:NSString.class]
            ? rawAuthor : nil;
        id rawSeconds = YTMACEQueueValue(details,
            @[@"lengthSeconds", @"lengthSecondsString", @"videoLengthSeconds"]);
        NSString *seconds = nil;
        if ([rawSeconds isKindOfClass:NSString.class]) {
            seconds = rawSeconds;
        } else if ([rawSeconds isKindOfClass:NSNumber.class]) {
            seconds = [rawSeconds stringValue];
        }
        NSString *length = YTMACEQueueLengthText(seconds);

        if (title.length != 0) {
            YTMACEQueueUpdateEntry(videoID, title, author, length);
        }
    });
}

static void YTMACEQueueAdd(NSString *videoID, NSString *title,
                           BOOL playNext) {
    NSMutableArray *queue = YTMACEQueue();
    NSString *playing = YTMACEQueueOpenVideoID();
    YTMACEDebugLog(@"queue", @"add %@ next=%d playing=%@ current=%@ queue=%lu cursor=%@ "
          @"watch=[%@] player=[%@] responder=[%@]",
          videoID, playNext, playing ?: @"nil", YTMACEQueueCurrentVideoID() ?: @"nil",
          (unsigned long)queue.count, YTMACEQueueCursor() ?: @"nil",
          YTMACEQueueDescribeHost(YTMACEQueueWatchViewController),
          YTMACEQueueDescribeHost(YTMACEQueuePlayerViewController),
          YTMACEQueueDescribeHost(YTMACEQueueResponder));
    if ([playing isEqualToString:videoID] &&
        YTMACEQueueIndexOfVideo(videoID) != NSNotFound) {
        return;
    }
    // With nothing open the old queue went away with the player, so this
    // starts a new one, opened paused in the miniplayer like YouTube's own.
    if (playing.length == 0) {
        [queue removeAllObjects];
        YTMACEQueueSetCursor(nil);
    }
    NSUInteger existing = YTMACEQueueIndexOfVideo(videoID);
    if (existing != NSNotFound) YTMACEQueueRemoveAt(existing);
    if (playing.length != 0) {
        YTMACEQueueNoteStarted(playing);
        // A new queue starts with the video on screen; an existing one keeps
        // its order and the new video goes after what is already queued.
        if (queue.count == 0) {
            NSMutableDictionary *seed = [NSMutableDictionary dictionary];
            seed[@"videoId"] = playing;
            [queue addObject:seed];
            YTMACEQueueSetCursor(playing);
            YTMACEQueueFetchTitle(playing);
        }
    }
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    item[@"videoId"] = videoID;
    if (title.length != 0) item[@"title"] = title;
    if (playNext) {
        [queue insertObject:item atIndex:MIN(YTMACEQueueUpcomingIndex(playing),
                                             queue.count)];
    } else {
        [queue addObject:item];
    }
    YTMACEQueueSetFinished(NO);
    YTMACEQueueSave();
    YTMACEDebugLog(@"queue", @"add done queue=%@", [queue valueForKey:@"videoId"]);
    if (title.length == 0) YTMACEQueueFetchTitle(videoID);
    YTMACEShowNotice(playNext ? YTMACELocalized(@"Playing next")
                              : YTMACELocalized(@"Added to queue"));
    if (playing.length == 0) {
        if (YTMACEQueueOpenMinimized(videoID)) YTMACEQueueSetCursor(videoID);
        return;
    }
    YTMACEQueueAppendToController(item, YTMACEQueueIndexOfVideo(videoID));
    YTMACEQueuePruneController();
    if (!YTMACEQueuePanelInjected || queue.count <= 2) {
        YTMACEQueueRebuildWatchPage();
    }
    YTMACEQueueRefreshPanel();
}

static __weak id YTMACEQueueCommandSender;
static __weak id YTMACEQueueCommandView;
static __weak id YTMACEQueueRouter;
static IMP YTMACEQueueRouterOriginal;
static BOOL YTMACEQueueRouterHasCompletion;

static void YTMACEQueueNoteRouter(id router, IMP original, BOOL completion,
                                  id view, id sender) {
    YTMACEQueueCommandSender = sender;
    YTMACEQueueCommandView = view;
    if (router == nil || original == NULL) return;
    YTMACEQueueRouter = router;
    YTMACEQueueRouterOriginal = original;
    YTMACEQueueRouterHasCompletion = completion;
}

static BOOL YTMACEQueueSendViaRouter(id command, id view, id sender) {
    id router = YTMACEQueueRouter;
    IMP original = YTMACEQueueRouterOriginal;
    if (command == nil || router == nil || original == NULL) return NO;
    @try {
        if (YTMACEQueueRouterHasCompletion) {
            return ((BOOL (*)(id, SEL, id, id, id, id, id))original)(router,
                @selector(handleCommand:entry:fromView:sender:completionBlock:),
                command, nil, view, sender, nil);
        }
        return ((BOOL (*)(id, SEL, id, id, id, id))original)(router,
            @selector(handleCommand:entry:fromView:sender:), command, nil, view,
            sender);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL YTMACEQueueSendViaEvent(id command, id view, id responder) {
    Class eventClass = NSClassFromString(@"YTCommandResponderEvent");
    SEL eventSelector =
        @selector(eventWithCommand:fromView:displayTitle:firstResponder:);
    if (command == nil || responder == nil ||
        ![eventClass respondsToSelector:eventSelector]) {
        return NO;
    }
    @try {
        id event = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
            eventClass, eventSelector, command, view, nil, responder);
        if (event == nil) return NO;
        ((void (*)(id, SEL))objc_msgSend)(event, @selector(send));
    } @catch (__unused NSException *exception) {
        return NO;
    }
    return YES;
}

static void YTMACEQueueNoteSent(NSString *videoID) {
    YTMACEQueueActiveVideo = videoID;
    YTMACEQueueActiveVideoTime = NSDate.timeIntervalSinceReferenceDate;
}

// Moving through the queue goes through the playing player first; it is the
// responder that keeps the watch page.
static BOOL YTMACEQueueSendCommand(id command, NSString *videoID) {
    id view = YTMACEQueueCommandView;
    id sender = YTMACEQueueCommandSender;
    const BOOL sent =
        YTMACEQueueSendViaEvent(command, nil, YTMACEQueueResponder) ||
        YTMACEQueueSendViaRouter(command, view, sender) ||
        YTMACEQueueSendViaEvent(command, view, sender);
    if (sent) YTMACEQueueNoteSent(videoID);
    return sent;
}

static BOOL YTMACEQueuePlay(NSString *videoID) {
    return YTMACEQueueSendCommand(YTMACEQueueWatchCommand(videoID), videoID);
}

static BOOL YTMACEQueueReplayCurrent(void) {
    id player = YTMACEQueuePlayerViewController;
    if (player == nil) return NO;
    @try {
        if ([player respondsToSelector:@selector(replayWithSeekSource:)]) {
            ((void (*)(id, SEL, int))objc_msgSend)(player,
                @selector(replayWithSeekSource:), 0);
            return YES;
        }
        if ([player respondsToSelector:@selector(seekToTime:)]) {
            ((void (*)(id, SEL, double))objc_msgSend)(player,
                @selector(seekToTime:), 0.0);
            if ([player respondsToSelector:@selector(play)]) {
                ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
            }
            return YES;
        }
    } @catch (__unused NSException *exception) {
        return NO;
    }
    return NO;
}

static BOOL YTMACEQueueOverlayLoop(void) {
    return YTMACEFeatureEnabled(YTMACELoopKey) &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"defaultLoop_enabled"];
}

// Repeat-one only replays when a video ends on its own; pressing Next or
// Previous still moves through the queue.
static BOOL YTMACEQueueStep(NSInteger offset, BOOL manual) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    NSArray *queue = [YTMACEQueue() copy];
    NSUInteger current = YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
    if (current == NSNotFound) {
        // A video opened outside the queue: carry on with what is queued.
        NSUInteger next = offset > 0 ? YTMACEQueueNextIndex() : NSNotFound;
        if (next == NSNotFound) return NO;
        return YTMACEQueuePlay(queue[next][@"videoId"]);
    }
    const long long loop = YTMACEQueueSavedLoopMode();
    NSInteger target = (NSInteger)current + offset;
    if (loop == 2 && !manual) return YTMACEQueueReplayCurrent();
    if (target < 0 || target >= (NSInteger)queue.count) {
        if (loop == 0 || queue.count == 0) return NO;
        target = target < 0 ? (NSInteger)queue.count - 1 : 0;
    }
    NSString *videoID = queue[(NSUInteger)target][@"videoId"];
    if (videoID.length == 0) return NO;
    return YTMACEQueuePlay(videoID);
}

static long long YTMACEQueueLoopMode(void) {
    return YTMACEQueueSavedLoopMode();
}

static void YTMACEQueueAdvance(NSString *finishing) {
    NSArray *queue = [YTMACEQueue() copy];
    NSUInteger current = YTMACEQueueIndexOfVideo(finishing);
    if (current == NSNotFound) {
        NSUInteger next = YTMACEQueueNextIndex();
        if (next != NSNotFound) YTMACEQueuePlay(queue[next][@"videoId"]);
        return;
    }
    const long long loop = YTMACEQueueLoopMode();
    if (loop == 2 || YTMACEQueueOverlayLoop()) {
        YTMACEQueueReplayCurrent();
        return;
    }
    if (current + 1 >= queue.count) {
        if (loop != 1 || queue.count == 0) {
            YTMACEQueueSetFinished(YES);
            return;
        }
        NSString *first = queue.firstObject[@"videoId"];
        if (first.length != 0) YTMACEQueuePlay(first);
        return;
    }
    NSString *videoID = queue[current + 1][@"videoId"];
    if (videoID.length == 0) return;
    YTMACEQueuePlay(videoID);
}

static id YTMACEQueueMessage(NSString *className) {
    Class cls = NSClassFromString(className);
    if (cls == Nil) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(message));
}

static id YTMACEQueueFormatted(NSString *text) {
    Class cls = NSClassFromString(@"YTIFormattedString");
    if (cls == Nil || text.length == 0) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(
        cls, @selector(formattedStringWithString:), text);
}

static id YTMACEQueueWatchCommand(NSString *videoID) {
    id endpoint = YTMACEQueueMessage(@"YTIWatchEndpoint");
    id command = YTMACEQueueMessage(@"YTICommand");
    if (endpoint == nil || command == nil) return nil;
    [endpoint setValue:videoID forKey:@"videoId"];
    [endpoint setValue:@0 forKey:@"startTimeSeconds"];
    [command setValue:endpoint forKey:@"watchEndpoint"];
    return command;
}

static NSString *YTMACEQueueTitleForVideo(NSString *videoID, NSString *stored) {
    if (stored.length != 0) return stored;
    id response = YTMACECachedPlayerResponse(videoID);
    if (response == nil) return nil;
    @try {
        id details = [response valueForKey:@"videoDetails"];
        id title = [details valueForKey:@"title"];
        if ([title isKindOfClass:NSString.class] && [title length] != 0) {
            return title;
        }
    } @catch (__unused NSException *exception) {
        return nil;
    }
    return nil;
}

static void YTMACEQueueSafeSet(id object, id value, NSString *key) {
    if (object == nil) return;
    @try {
        [object setValue:value forKey:key];
    } @catch (__unused NSException *exception) {
        static NSMutableSet<NSString *> *reported;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ reported = [NSMutableSet set]; });
        NSString *name = [NSString stringWithFormat:@"%@.%@", NSStringFromClass([object class]), key];
        @synchronized (reported) {
            if ([reported containsObject:name]) return;
            [reported addObject:name];
        }
        YTMACEDebugLog(@"queue", @"skipped unsupported field %@", name);
    }
}

static id YTMACEQueuePanelItem(NSString *videoID, NSString *title,
                               NSString *author, NSString *length,
                               BOOL selected, NSUInteger index) {
    id renderer = YTMACEQueueMessage(@"YTIPlaylistPanelVideoRenderer");
    id wrapper = YTMACEQueueMessage(
        @"YTIPlaylistPanelRenderer_PlaylistPanelVideoSupportedRenderers");
    if (renderer == nil || wrapper == nil) return nil;
    YTMACEQueueSafeSet(renderer, videoID, @"videoId");
    YTMACEQueueSafeSet(renderer, videoID, @"playlistSetVideoId");
    id titleText = YTMACEQueueFormatted(
        YTMACEQueueTitleForVideo(videoID, title) ?: videoID);
    if (titleText != nil) YTMACEQueueSafeSet(renderer, titleText, @"title");
    id indexText = YTMACEQueueFormatted(
        [NSString stringWithFormat:@"%lu", (unsigned long)(index + 1)]);
    if (indexText != nil) YTMACEQueueSafeSet(renderer, indexText, @"indexText");
    id thumbnails = YTMACEQueueMessage(@"YTIThumbnailDetails");
    if (thumbnails != nil) {
        NSArray<NSArray *> *sizes = @[@[@"mqdefault", @320, @180],
                                      @[@"hqdefault", @480, @360]];
        for (NSArray *size in sizes) {
            id thumbnail = YTMACEQueueMessage(@"YTIThumbnailDetails_Thumbnail");
            if (thumbnail == nil) continue;
            YTMACEQueueSafeSet(thumbnail, [NSString stringWithFormat:
                @"https://i.ytimg.com/vi/%@/%@.jpg", videoID, size[0]], @"URL");
            YTMACEQueueSafeSet(thumbnail, size[1], @"width");
            YTMACEQueueSafeSet(thumbnail, size[2], @"height");
            [[thumbnails valueForKey:@"thumbnailsArray"] addObject:thumbnail];
        }
        YTMACEQueueSafeSet(renderer, thumbnails, @"thumbnail");
    }
    id style = YTMACEQueueMessage(@"YTIMainAppCompactRendererStyle");
    if (style != nil) {
        YTMACEQueueSafeSet(style, @2, @"value");
        YTMACEQueueSafeSet(renderer, style, @"mainAppStyle");
    }
    if (length.length != 0) {
        id overlay = YTMACEQueueMessage(@"YTIThumbnailOverlaySupportedRenderers");
        id timeStatus =
            YTMACEQueueMessage(@"YTIThumbnailOverlayTimeStatusRenderer");
        id overlayText = YTMACEQueueFormatted(length);
        if (overlay != nil && timeStatus != nil && overlayText != nil) {
            YTMACEQueueSafeSet(timeStatus, overlayText, @"text");
            YTMACEQueueSafeSet(overlay, timeStatus, @"thumbnailOverlayTimeStatusRenderer");
            [[renderer valueForKey:@"thumbnailOverlaysArray"]
                addObject:overlay];
        }
    }
    id menu = YTMACEQueueItemMenu(videoID);
    if (menu != nil) YTMACEQueueSafeSet(renderer, menu, @"menu");
    id removeCommand = YTMACEQueueSentinelCommand(@"remove", videoID);
    if (removeCommand != nil) {
        YTMACEQueueSafeSet(renderer, removeCommand, @"onSwipeLeftCommand");
        YTMACEQueueSafeSet(renderer, removeCommand, @"onItemRemovedCommand");
    }
    if (!selected) {
        id swipe = YTMACEQueueMessage(
            @"YTIPlaylistPanelVideoSwipeToRevealButtonSupportedRenderers");
        id button = YTMACEQueueMessage(@"YTIButtonRenderer");
        id swipeCommand = YTMACEQueueSentinelCommand(@"remove", videoID);
        if (swipe != nil && button != nil && swipeCommand != nil) {
            id label = YTMACEQueueFormatted(YTMACELocalized(@"Remove"));
            if (label != nil) YTMACEQueueSafeSet(button, label, @"text");
            YTMACEQueueSafeSet(button, swipeCommand, @"serviceEndpoint");
            YTMACEQueueSafeSet(swipe, button, @"buttonRenderer");
            [[renderer valueForKey:@"swipeButtonsArray"] addObject:swipe];
        }
    }
    id byline = YTMACEQueueFormatted(author);
    if (byline != nil) {
        YTMACEQueueSafeSet(renderer, byline, @"shortBylineText");
        YTMACEQueueSafeSet(renderer, byline, @"longBylineText");
    }
    id command = YTMACEQueueWatchCommand(videoID);
    if (command != nil) YTMACEQueueSafeSet(renderer, command, @"navigationEndpoint");
    YTMACEQueueSafeSet(renderer, @(selected), @"selected");
    YTMACEQueueSafeSet(wrapper, renderer, @"playlistPanelVideoRenderer");
    return wrapper;
}

static NSUInteger YTMACEQueueIndexOfVideo(NSString *videoID) {
    if (videoID.length == 0) return NSNotFound;
    NSArray *queue = YTMACEQueue();
    for (NSUInteger index = 0; index < queue.count; index++) {
        if ([queue[index][@"videoId"] isEqualToString:videoID]) return index;
    }
    return NSNotFound;
}

static NSString *YTMACEQueueCurrentVideoID(void) {
    if (YTMACEQueueCurrentOverride.length != 0) {
        return YTMACEQueueCurrentOverride;
    }
    id player = YTMACEQueuePlayerViewController;
    id playerValue =
        YTMACEQueueValue(player, @[@"currentVideoID", @"contentVideoID"]);
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    const NSTimeInterval age =
        NSDate.timeIntervalSinceReferenceDate - YTMACEQueueActiveVideoTime;
    const BOOL preferOwn =
        YTMACEQueueActiveVideo.length != 0 && age < 4.0;
    if (preferOwn) [candidates addObject:YTMACEQueueActiveVideo];
    if ([playerValue isKindOfClass:NSString.class] &&
        [playerValue length] != 0) {
        [candidates addObject:playerValue];
    }
    if (!preferOwn && YTMACEQueueActiveVideo.length != 0) {
        [candidates addObject:YTMACEQueueActiveVideo];
    }
    NSString *last = YTMACELastVideoID();
    if (last.length != 0) [candidates addObject:last];
    for (NSString *candidate in candidates) {
        if (YTMACEQueueIndexOfVideo(candidate) != NSNotFound) return candidate;
    }
    return candidates.firstObject;
}

static NSUInteger YTMACEQueueCurrentIndex(void) {
    return YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
}

static BOOL YTMACEQueueViewOnScreen(id candidate) {
    if (![candidate isKindOfClass:UIViewController.class]) return NO;
    UIViewController *controller = candidate;
    return controller.isViewLoaded && controller.view.window != nil;
}

static NSString *YTMACEQueueDescribeHost(id candidate) {
    if (candidate == nil) return @"nil";
    if (![candidate isKindOfClass:UIViewController.class]) {
        return [NSString stringWithFormat:@"%@(not a VC)", [candidate class]];
    }
    UIViewController *controller = candidate;
    return [NSString stringWithFormat:@"%@ loaded=%d window=%d",
        [candidate class], controller.isViewLoaded,
        controller.isViewLoaded && controller.view.window != nil];
}

// The miniplayer takes the watch view out of the window but keeps the watch
// player in it, so a video is open while either is on screen. Only the watch
// player counts: feed previews run players of their own.
static BOOL YTMACEQueueVideoIsOpen(void) {
    return YTMACEQueueViewOnScreen(YTMACEQueueWatchViewController) ||
        YTMACEQueueViewOnScreen(YTMACEQueuePlayerViewController);
}

static NSString *YTMACEQueueOpenVideoID(void) {
    if (!YTMACEQueueVideoIsOpen()) return nil;
    id live = YTMACEQueueValue(YTMACEQueuePlayerViewController,
                               @[@"currentVideoID", @"contentVideoID"]);
    if ([live isKindOfClass:NSString.class] && [live length] != 0) return live;
    return YTMACEQueueCurrentVideoID();
}

// Index where "play next" inserts: right after the open video when it is in
// the queue, otherwise right after the last item that played.
static NSUInteger YTMACEQueueUpcomingIndex(NSString *playing) {
    NSUInteger index = YTMACEQueueIndexOfVideo(playing);
    if (index == NSNotFound) index = YTMACEQueueIndexOfVideo(YTMACEQueueCursor());
    return index == NSNotFound ? 0 : index + 1;
}

static void YTMACEQueueRemoveAt(NSUInteger index) {
    NSMutableArray *queue = YTMACEQueue();
    if (index >= queue.count) return;
    if ([queue[index][@"videoId"] isEqualToString:YTMACEQueueCursor()]) {
        YTMACEQueueSetCursor(index > 0 ? queue[index - 1][@"videoId"] : nil);
    }
    [queue removeObjectAtIndex:index];
}

// Position the queue continues from: the open video when it is queued,
// otherwise the last queue item that played.
static NSUInteger YTMACEQueueAnchorIndex(void) {
    NSUInteger current = YTMACEQueueCurrentIndex();
    if (current != NSNotFound) return current;
    return YTMACEQueueIndexOfVideo(YTMACEQueueCursor());
}

// The queue item that plays after the current video, or NSNotFound.
static NSUInteger YTMACEQueueNextIndex(void) {
    NSUInteger anchor = YTMACEQueueAnchorIndex();
    NSUInteger next = anchor == NSNotFound ? 0 : anchor + 1;
    return next < YTMACEQueue().count ? next : NSNotFound;
}

// Called when a video starts. A queued video moves the cursor. A video
// opened from elsewhere while the queue is running goes in front of the video
// that was playing and becomes the current item, like YouTube's own queue.
// Once the last queued video has played to the end the queue is finished,
// so the next video starts fresh and the queue is cleared.
// Returns YES when the queue changed.
static BOOL YTMACEQueueNoteStarted(NSString *videoID) {
    NSMutableArray *queue = YTMACEQueue();
    if (videoID.length == 0 || queue.count == 0) return NO;
    if (YTMACEQueueIndexOfVideo(videoID) != NSNotFound) {
        const BOOL moved = ![videoID isEqualToString:YTMACEQueueCursor()];
        YTMACEQueueSetCursor(videoID);
        YTMACEQueueSetFinished(NO);
        return moved;
    }
    NSUInteger cursor = YTMACEQueueIndexOfVideo(YTMACEQueueCursor());
    if (cursor != NSNotFound && cursor + 1 >= queue.count &&
        YTMACEQueueFinished()) {
        YTMACEDebugLog(@"queue", @"finished queue cleared on start of %@", videoID);
        [queue removeAllObjects];
        YTMACEQueueSave();
        return YES;
    }
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"videoId"] = videoID;
    [queue insertObject:entry atIndex:cursor == NSNotFound ? 0 : cursor];
    YTMACEQueueSetCursor(videoID);
    YTMACEQueueSave();
    YTMACEQueueFetchTitle(videoID);
    return YES;
}

static NSString *YTMACEQueuePausePendingID;
static NSTimeInterval YTMACEQueuePauseDeadline;

// The first video of a queue built while idle opens paused. The watch player
// is paused as soon as it takes the video and again on its first time tick,
// which is when YouTube may have started it; only the watch player counts.
static void YTMACEQueuePauseIfPending(id player, id videoID, BOOL final) {
    if (YTMACEQueuePausePendingID.length == 0 ||
        ![videoID isEqual:YTMACEQueuePausePendingID] ||
        player != YTMACEQueuePlayerViewController) {
        return;
    }
    if (final) YTMACEQueuePausePendingID = nil;
    YTMACEDebugLog(@"queue", @"pausing %@ final=%d player=[%@]", videoID,
                      final, YTMACEQueueDescribeHost(player));
    if (NSDate.timeIntervalSinceReferenceDate < YTMACEQueuePauseDeadline &&
        [player respondsToSelector:@selector(pause)]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(player, @selector(pause));
        } @catch (__unused NSException *exception) {
        }
    }
}

static void YTMACEQueueSetMiniplayerMode(id endpoint) {
    id config = YTMACEQueueMessage(@"YTIWatchEndpointMainAppConfig");
    if (endpoint == nil || config == nil) return;
    @try {
        SEL descriptorSel = NSSelectorFromString(@"descriptor");
        SEL fieldSel = NSSelectorFromString(@"fieldWithName:");
        SEL enumSel = NSSelectorFromString(@"enumDescriptor");
        SEL nameSel = NSSelectorFromString(@"enumNameForValue:");
        if (![[config class] respondsToSelector:descriptorSel]) return;
        id descriptor = ((id (*)(id, SEL))objc_msgSend)([config class],
                                                        descriptorSel);
        if (![descriptor respondsToSelector:fieldSel]) return;
        id field = ((id (*)(id, SEL, id))objc_msgSend)(descriptor, fieldSel,
            @"suggestedInitialPlayerMode");
        if (![field respondsToSelector:enumSel]) return;
        id enumDescriptor = ((id (*)(id, SEL))objc_msgSend)(field, enumSel);
        if (![enumDescriptor respondsToSelector:nameSel]) return;
        for (int32_t value = 0; value < 16; value++) {
            NSString *name = ((id (*)(id, SEL, int32_t))objc_msgSend)(
                enumDescriptor, nameSel, value);
            if (![name isKindOfClass:NSString.class]) continue;
            if ([name rangeOfString:@"Miniplayer"
                            options:NSCaseInsensitiveSearch].location ==
                NSNotFound) {
                continue;
            }
            [config setValue:@(value) forKey:@"suggestedInitialPlayerMode"];
            [endpoint setValue:config forKey:@"watchEndpointMainAppConfig"];
            return;
        }
    } @catch (__unused NSException *exception) {
    }
}

static BOOL YTMACEQueueOpenVia(id command, id view, id sender) {
    return YTMACEQueueSendViaRouter(command, view, sender) ||
        YTMACEQueueSendViaEvent(command, view, sender) ||
        YTMACEQueueSendViaEvent(command, nil, YTMACEQueueResponder);
}

// Opens the first video of a new queue in the miniplayer and pauses it as
// soon as it loads, so the queue is ready without anything playing. It goes
// through the tap that queued it (the last player may be gone) once the menu
// has closed, and falls back to the regular player if no miniplayer appears.
static BOOL YTMACEQueueOpenMinimized(NSString *videoID) {
    id view = YTMACEQueueCommandView;
    id sender = YTMACEQueueCommandSender;
    YTMACEQueuePausePendingID = videoID;
    YTMACEQueuePauseDeadline = NSDate.timeIntervalSinceReferenceDate + 20.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id command = YTMACEQueueWatchCommand(videoID);
        @try {
            YTMACEQueueSetMiniplayerMode([command valueForKey:@"watchEndpoint"]);
        } @catch (__unused NSException *exception) {
        }
        if (YTMACEQueueOpenVia(command, view, sender)) {
            YTMACEQueueNoteSent(videoID);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            // A player that already has the video, even one still loading,
            // must not be sent it again: that reopens the watch page and
            // restarts it.
            id live = YTMACEQueueValue(YTMACEQueuePlayerViewController,
                                       @[@"currentVideoID", @"contentVideoID"]);
            if (![YTMACEQueuePausePendingID isEqualToString:videoID] ||
                YTMACEQueueVideoIsOpen() || [live isEqual:videoID] ||
                [YTMACELastVideoID() isEqualToString:videoID]) {
                return;
            }
            YTMACEDebugLog(@"queue", @"retrying open of %@", videoID);
            YTMACEQueuePauseDeadline =
                NSDate.timeIntervalSinceReferenceDate + 20.0;
            if (YTMACEQueueOpenVia(YTMACEQueueWatchCommand(videoID), view,
                                   sender)) {
                YTMACEQueueNoteSent(videoID);
            }
        });
    });
    return YES;
}

static NSArray<NSString *> *YTMACEQueueControllerIDs(id controller) {
    NSArray *items = nil;
    @try {
        items = [controller valueForKey:@"playbackQueueItems"];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    if (![items isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (id item in items) {
        NSString *videoID = nil;
        @try {
            videoID = [[item valueForKey:@"videoRenderer"] valueForKey:@"videoId"];
        } @catch (__unused NSException *exception) {
            videoID = nil;
        }
        if ([videoID isKindOfClass:NSString.class] && videoID.length != 0) {
            [ids addObject:videoID];
        }
    }
    return ids;
}

// Drops anything YouTube's own queue controller picked up that the user did
// not queue, so the panel mirrors the local queue exactly.
static void YTMACEQueuePruneController(void) {
    id controller = YTMACEQueueControllerInstance;
    if (![controller respondsToSelector:@selector(removeVideoID:)]) return;
    NSString *playing = YTMACEQueueOpenVideoID();
    YTMACEQueueSyncSuppressed = YES;
    for (NSString *videoID in YTMACEQueueControllerIDs(controller)) {
        if (YTMACEQueueIndexOfVideo(videoID) != NSNotFound) continue;
        if ([videoID isEqualToString:playing]) continue;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(controller,
                @selector(removeVideoID:), videoID);
        } @catch (__unused NSException *exception) {
        }
    }
    YTMACEQueueSyncSuppressed = NO;
}

static id YTMACEQueuePanelRenderer(void) {
    NSUInteger currentIndex = YTMACEQueueCurrentIndex();
    NSArray<NSDictionary *> *queue = [YTMACEQueue() copy];
    if (queue.count == 0) return nil;
    id panel = YTMACEQueueMessage(@"YTIPlaylistPanelRenderer");
    if (panel == nil) return nil;
    NSMutableArray *contents = [panel valueForKey:@"contentsArray"];
    if (contents == nil) return nil;
    for (NSUInteger index = 0; index < queue.count; index++) {
        NSDictionary *entry = queue[index];
        NSString *videoID = entry[@"videoId"];
        if (videoID.length == 0) continue;
        if (entry[@"title"] == nil || entry[@"length"] == nil) {
            YTMACEQueueFetchTitle(videoID);
        }
        id item = YTMACEQueuePanelItem(videoID, entry[@"title"],
                                       entry[@"author"], entry[@"length"],
                                       index == currentIndex, index);
        if (item == nil) continue;
        [contents addObject:item];
    }
    if (contents.count == 0) return nil;
    [panel setValue:@"YTMACEQueue" forKey:@"playlistId"];
    [panel setValue:YTMACELocalized(@"Queue") forKey:@"title"];
    id title = YTMACEQueueFormatted(YTMACELocalized(@"Queue"));
    if (title != nil) [panel setValue:title forKey:@"titleText"];
    [panel setValue:@(contents.count) forKey:@"totalVideos"];
    [panel setValue:@(currentIndex == NSNotFound ? 0 : currentIndex)
             forKey:@"currentIndex"];
    [panel setValue:@(currentIndex == NSNotFound ? 0 : currentIndex)
             forKey:@"localCurrentIndex"];
    [panel setValue:@YES forKey:@"isEditable"];
    id reorder = YTMACEQueueSentinelCommand(@"reorder", @"");
    if (reorder != nil) [panel setValue:reorder forKey:@"onReorderEndpoint"];
    return panel;
}

static void YTMACEQueueAppendToController(NSDictionary *entry,
                                          NSUInteger insertIndex) {
    id controller = YTMACEQueueControllerInstance;
    if (controller == nil || entry[@"videoId"] == nil) return;
    SEL selector = @selector(addItemsFromPlaylistPanel:response:atIndex:
                             ignoreSelectedProperty:notifyObservers:);
    if (![controller respondsToSelector:selector]) return;
    id panel = YTMACEQueueMessage(@"YTIPlaylistPanelRenderer");
    if (panel == nil) return;
    NSMutableArray *contents = [panel valueForKey:@"contentsArray"];
    id item = YTMACEQueuePanelItem(entry[@"videoId"], entry[@"title"],
                                   entry[@"author"], entry[@"length"], NO,
                                   insertIndex);
    if (contents == nil || item == nil) return;
    [contents addObject:item];
    [panel setValue:@"YTMACEQueue" forKey:@"playlistId"];
    [panel setValue:@1 forKey:@"totalVideos"];
    @try {
        ((void (*)(id, SEL, id, id, unsigned long long, BOOL, BOOL))objc_msgSend)(
            controller, selector, panel, YTMACELastWatchNextResponse,
            (unsigned long long)insertIndex, YES, YES);
    } @catch (NSException *exception) {
        return;
    }
}

static void YTMACEQueueRebuildWatchPage(void) {
    id watch = YTMACEQueueWatchViewController;
    id response = YTMACELastWatchNextResponse;
    if (watch == nil || response == nil) return;
    if (YTMACEQueuePanelInjected) {
        YTMACEQueueRefreshPanel();
        return;
    }
    if (![watch respondsToSelector:@selector(updateWithWatchNextResponse:)]) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(watch,
                @selector(updateWithWatchNextResponse:), response);
        } @catch (NSException *exception) {
            return;
        }
    });
}

static void YTMACEQueueRefreshPanel(void) {
    id controller = YTMACEQueuePanelController;
    if (controller == nil) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        id panel = YTMACEQueuePanelRenderer();
        if (panel == nil) return;
        @try {
            [controller setValue:panel forKey:@"playlistPanelRenderer"];
            if ([controller respondsToSelector:
                    @selector(refreshPlaylistCollectionViewController)]) {
                ((void (*)(id, SEL))objc_msgSend)(controller,
                    @selector(refreshPlaylistCollectionViewController));
            }
            if ([controller respondsToSelector:
                    @selector(updateViewForCurrentVideo)]) {
                ((void (*)(id, SEL))objc_msgSend)(controller,
                    @selector(updateViewForCurrentVideo));
            }
        } @catch (NSException *exception) {
            return;
        }
        YTMACEQueueRestoreLoopMode(controller);
        id watchController = YTMACEQueueWatchViewController;
        if ([watchController respondsToSelector:
                @selector(showPlaylistMiniBarIfNeeded)]) {
            @try {
                ((void (*)(id, SEL))objc_msgSend)(watchController,
                    @selector(showPlaylistMiniBarIfNeeded));
            } @catch (__unused NSException *exception) {
            }
        }
    });
}

static id YTMACEQueuePanelParse(id receiver, SEL selector, id response) {
    id original = nil;
    if (OriginalPanelParse != NULL) {
        original = ((id (*)(id, SEL, id))OriginalPanelParse)(
            receiver, selector, response);
    }
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return original;
    if (YTMACEQueue().count == 0) return original;
    if (original != nil) {
        return original;
    }
    id panel = YTMACEQueuePanelRenderer();
    return panel ?: original;
}

static id YTMACEQueueResponsePanel(id receiver, SEL selector) {
    id original = NULL;
    if (OriginalResponsePanel != NULL) {
        original = ((id (*)(id, SEL))OriginalResponsePanel)(receiver, selector);
    }
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return original;
    if (YTMACEQueue().count == 0) return original;
    if (original != nil) return original;
    id panel = YTMACEQueuePanelRenderer();
    return panel ?: original;
}








static NSString *YTMACEQueuePanelField(id wrapper) {
    static NSString *cached;
    if (cached != nil) return cached;
    NSString *found = nil;
    SEL descriptorSel = NSSelectorFromString(@"descriptor");
    id descriptor = [[wrapper class] respondsToSelector:descriptorSel]
        ? ((id (*)(id, SEL))objc_msgSend)([wrapper class], descriptorSel) : nil;
    NSArray *fields = [descriptor respondsToSelector:NSSelectorFromString(@"fields")]
        ? [descriptor valueForKey:@"fields"] : nil;
    Class panelClass = NSClassFromString(@"YTIPlaylistPanelRenderer");
    for (id field in fields) {
        NSString *name = [field valueForKey:@"name"];
        if (![name isKindOfClass:NSString.class]) continue;
        SEL msgClassSel = NSSelectorFromString(@"msgClass");
        Class type = [field respondsToSelector:msgClassSel]
            ? ((Class (*)(id, SEL))objc_msgSend)(field, msgClassSel) : Nil;
        if (found == nil && panelClass != Nil && type == panelClass) found = name;
    }
    cached = found ?: @"playlist";
    return cached;
}

// The video a watch-next response belongs to, but only once the player is
// actually on it, so prefetched responses never touch the queue.
static NSString *YTMACEQueueStartedVideoID(id response) {
    id videoID = nil;
    @try {
        videoID = [response valueForKeyPath:
            @"currentVideoEndpoint.watchEndpoint.videoId"];
    } @catch (__unused NSException *exception) {
        videoID = nil;
    }
    if (![videoID isKindOfClass:NSString.class] || [videoID length] == 0) {
        return YTMACEQueueCurrentOverride;
    }
    id live = YTMACEQueueValue(YTMACEQueuePlayerViewController,
                               @[@"currentVideoID", @"contentVideoID"]);
    if ([videoID isEqual:YTMACEQueueCurrentOverride] || [videoID isEqual:live] ||
        [videoID isEqual:YTMACEQueueActiveVideo]) {
        return videoID;
    }
    return nil;
}

static void YTMACEQueueInjectPanel(id response) {
    YTMACELastWatchNextResponse = response;
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return;
    if (YTMACEQueue().count == 0) return;
    @try {
        id contents = [response valueForKey:@"contents"];
        id single = [contents valueForKey:@"singleColumnWatchNextResults"];
        if (single == nil) return;
        id existing = [single valueForKey:@"playlist"];
        NSString *field = existing != nil ? YTMACEQueuePanelField(existing) : @"playlist";
        id current = existing != nil ? [existing valueForKey:field] : nil;
        id owner = current != nil ? YTMACEQueueValue(current, @[@"playlistId"]) : nil;
        if ([owner isKindOfClass:NSString.class] && [owner length] != 0) {
            if (![owner isEqual:@"YTMACEQueue"]) {
                    return;
            }
        }
        YTMACEQueueNoteStarted(YTMACEQueueStartedVideoID(response));
        id panel = YTMACEQueuePanelRenderer();
        if (panel == nil) return;
        id wrapper = YTMACEQueueMessage(
            @"YTISingleColumnWatchNextResultsRenderer_"
            @"SingleColumnWatchNextPlaylistSupportedRenderers");
        if (wrapper == nil) return;
        [wrapper setValue:panel forKey:YTMACEQueuePanelField(wrapper)];
        [single setValue:wrapper forKey:@"playlist"];
        YTMACEQueuePanelInjected = YES;
    } @catch (__unused NSException *exception) {
    }
}

static void YTMACEQueueSetWatchNext(id receiver, SEL selector, id response) {
    YTMACEQueuePlayerViewController = receiver;
    YTMACEDebugLog(@"queue", @"setWatchNext player=[%@] video=%@",
          YTMACEQueueDescribeHost(receiver),
          YTMACEQueueValue(receiver, @[@"currentVideoID", @"contentVideoID"]));
    id fresh = YTMACEQueueValue(receiver, @[@"currentVideoID", @"contentVideoID"]);
    YTMACEQueueCurrentOverride =
        [fresh isKindOfClass:NSString.class] ? fresh : nil;
    if (YTMACEQueueCurrentOverride.length != 0) {
        YTMACEQueueActiveVideo = YTMACEQueueCurrentOverride;
        YTMACEQueueActiveVideoTime = 0;
    }
    YTMACEQueuePauseIfPending(receiver, YTMACEQueueCurrentOverride, NO);
    YTMACEQueueInjectPanel(response);
    YTMACEQueueCurrentOverride = nil;
    if (OriginalSetWatchNext == NULL) return;
    ((void (*)(id, SEL, id))OriginalSetWatchNext)(receiver, selector, response);
}

static void YTMACEQueuePrepareWatchNext(id receiver, SEL selector, id response) {
    YTMACEQueueInjectPanel(response);
    if (OriginalPrepareWatchNext != NULL) {
        ((void (*)(id, SEL, id))OriginalPrepareWatchNext)(
            receiver, selector, response);
    }
}




static void YTMACEQueueViewUpdateWatchNext(id receiver, SEL selector,
                                           id response) {
    YTMACEQueueWatchViewController = receiver;
    YTMACEDebugLog(@"queue", @"viewUpdateWatchNext watch=[%@]",
          YTMACEQueueDescribeHost(receiver));
    YTMACEQueuePanelInjected = NO;
    YTMACEQueueInjectPanel(response);
    if (OriginalViewUpdateWatchNext != NULL) {
        ((void (*)(id, SEL, id))OriginalViewUpdateWatchNext)(
            receiver, selector, response);
    }
}


static void YTMACEQueueEnableEditing(id panelController, id queueController) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return;
    NSArray<NSString *> *flags = @[@"_enableSwipeToRemove",
                                   @"_enableQueueEditBuffer",
                                   @"_queuePhase4Enabled"];
    for (NSString *flag in flags) {
        @try {
            [panelController setValue:@YES forKey:flag];
        } @catch (__unused NSException *exception) {
        }
    }
    @try {
        [queueController setValue:@YES forKey:@"userModifiedQueue"];
    } @catch (__unused NSException *exception) {
    }
}

static id YTMACEQueuePanelInit(id receiver, SEL selector, id account,
                               id responder) {
    id result = NULL;
    if (OriginalPanelInit != NULL) {
        result = ((id (*)(id, SEL, id, id))OriginalPanelInit)(
            receiver, selector, account, responder);
    }
    YTMACEQueuePanelController = result;
    return result;
}

static id YTMACEQueuePanelInitQueue(id receiver, SEL selector, id account,
                                    id responder, id controller) {
    id result = NULL;
    if (OriginalPanelInitQueue != NULL) {
        result = ((id (*)(id, SEL, id, id, id))OriginalPanelInitQueue)(
            receiver, selector, account, responder, controller);
    }
    YTMACEQueuePanelController = result;
    YTMACEQueueControllerInstance = controller;
    YTMACEQueueEnableEditing(result, controller);
    YTMACEQueueRestoreLoopMode(result);
    return result;
}

static id YTMACEQueueControllerInit(id receiver, SEL selector, id account,
                                    id responder) {
    id result = NULL;
    if (OriginalQueueControllerInit != NULL) {
        result = ((id (*)(id, SEL, id, id))OriginalQueueControllerInit)(
            receiver, selector, account, responder);
    }
    YTMACEQueueControllerInstance = result;
    return result;
}

static BOOL YTMACEQueueIsActive(void) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    return YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID()) != NSNotFound;
}

static void YTMACEQueueDidPressNext(id receiver, SEL selector, id sender) {
    if (YTMACEQueueStep(1, YES)) {
        return;
    }
    if (YTMACEQueueIsActive()) {
        return;
    }
    if (OriginalDidPressNext == NULL) return;
    ((void (*)(id, SEL, id))OriginalDidPressNext)(receiver, selector, sender);
}

static void YTMACEQueueDidPressPrevious(id receiver, SEL selector, id sender) {
    if (YTMACEQueueStep(-1, YES)) {
        return;
    }
    if (YTMACEQueueIsActive()) {
        return;
    }
    if (OriginalDidPressPrevious == NULL) return;
    ((void (*)(id, SEL, id))OriginalDidPressPrevious)(receiver, selector,
                                                      sender);
}

static void YTMACEQueueAutonavPlayNext(id receiver, SEL selector) {
    // Returning to the live edge of a stream can report it as ended; a live
    // stream never hands over to the queue.
    id player = YTMACEQueuePlayerViewController;
    id playing = YTMACEQueueValue(player, @[@"currentVideoID", @"contentVideoID"]);
    NSString *current = [playing isKindOfClass:NSString.class] ? playing : YTMACEQueueActiveVideo;
    const BOOL live = YTMACEQueueVideoIsLive(current, player);
    if (live) {
        if (OriginalAutonavPlayNext != NULL) {
            ((void (*)(id, SEL))OriginalAutonavPlayNext)(receiver, selector);
        }
        return;
    }
    BOOL active = YTMACEQueueIsActive();
    if (active && YTMACEQueueOverlayLoop()) {
        if (YTMACEQueueReplayCurrent()) return;
    }
    if (YTMACEQueueStep(1, NO)) {
        return;
    }
    if (active) {
        return;
    }
    if (OriginalAutonavPlayNext == NULL) return;
    ((void (*)(id, SEL))OriginalAutonavPlayNext)(receiver, selector);
}


// Applies a move or removal made in YouTube's queue controller to the local
// queue. Only videos the controller dropped are removed, and only videos it
// knows about are reordered; anything else (e.g. queued while idle) stays put.
static void YTMACEQueueSyncFromController(id controller,
                                          NSArray<NSString *> *before) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey) || YTMACEQueueSyncSuppressed) {
        return;
    }
    NSArray<NSString *> *after = YTMACEQueueControllerIDs(controller);
    if (after == nil) return;
    NSMutableArray *queue = YTMACEQueue();
    __block BOOL changed = NO;
    for (NSString *videoID in before) {
        if ([after containsObject:videoID]) continue;
        NSUInteger index = YTMACEQueueIndexOfVideo(videoID);
        if (index == NSNotFound) continue;
        YTMACEQueueRemoveAt(index);
        changed = YES;
    }
    NSMutableIndexSet *slots = [NSMutableIndexSet indexSet];
    for (NSUInteger index = 0; index < queue.count; index++) {
        if ([after containsObject:queue[index][@"videoId"]]) [slots addIndex:index];
    }
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSString *videoID in after) {
        NSUInteger index = YTMACEQueueIndexOfVideo(videoID);
        if (index == NSNotFound) continue;
        if ([ordered indexOfObjectIdenticalTo:queue[index]] != NSNotFound) continue;
        [ordered addObject:queue[index]];
    }
    if (ordered.count == slots.count) {
        NSArray *snapshot = [queue copy];
        __block NSUInteger next = 0;
        [slots enumerateIndexesUsingBlock:^(NSUInteger slot, __unused BOOL *stop) {
            if (snapshot[slot] != ordered[next]) changed = YES;
            queue[slot] = ordered[next++];
        }];
    }
    if (changed) YTMACEQueueSave();
}

static void YTMACEQueueMoveItem(id receiver, SEL selector, id from, id to,
                                BOOL triggered) {
    NSArray *before = YTMACEQueueControllerIDs(receiver);
    if (OriginalMoveItem != NULL) {
        ((void (*)(id, SEL, id, id, BOOL))OriginalMoveItem)(
            receiver, selector, from, to, triggered);
    }
    YTMACEQueueSyncFromController(receiver, before);
}

static void YTMACEQueueRemoveItem(id receiver, SEL selector, id path,
                                  BOOL triggered) {
    NSArray *before = YTMACEQueueControllerIDs(receiver);
    if (OriginalRemoveItem != NULL) {
        ((void (*)(id, SEL, id, BOOL))OriginalRemoveItem)(
            receiver, selector, path, triggered);
    }
    YTMACEQueueSyncFromController(receiver, before);
}

static void YTMACEQueueRemoveIndex(id receiver, SEL selector,
                                   unsigned long long index) {
    NSArray *before = YTMACEQueueControllerIDs(receiver);
    if (OriginalRemoveIndex != NULL) {
        ((void (*)(id, SEL, unsigned long long))OriginalRemoveIndex)(
            receiver, selector, index);
    }
    YTMACEQueueSyncFromController(receiver, before);
}

static void YTMACEQueueClearQueue(id receiver, SEL selector) {
    // YouTube clears its own controller internally (e.g. when the player
    // closes); the local queue is only cleared by the user's Clear action.
    if (OriginalClearQueue != NULL) {
        ((void (*)(id, SEL))OriginalClearQueue)(receiver, selector);
    }
}

static BOOL YTMACEQueueCanMoveItem(id receiver, SEL selector, id from, id to) {
    if (YTMACEQueueIsActive()) return YES;
    if (OriginalCanMoveItem == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id))OriginalCanMoveItem)(receiver, selector,
                                                            from, to);
}

static NSDictionary *YTMACEQueueUpcomingEntry(void) {
    NSArray *queue = [YTMACEQueue() copy];
    NSUInteger current = YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
    if (current == NSNotFound || current + 1 >= queue.count) return nil;
    return queue[current + 1];
}

static id YTMACEQueueNextVideoTitle(id receiver, SEL selector) {
    NSDictionary *entry = YTMACEQueueIsActive() ? YTMACEQueueUpcomingEntry()
                                                : nil;
    NSString *title = entry[@"title"];
    if (title.length != 0) return title;
    if (entry != nil) return entry[@"videoId"];
    if (OriginalNextVideoTitle == NULL) return nil;
    return ((id (*)(id, SEL))OriginalNextVideoTitle)(receiver, selector);
}

static long long YTMACEQueueNextVideoIndex(id receiver, SEL selector) {
    if (YTMACEQueueIsActive()) {
        NSUInteger current =
            YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
        if (current != NSNotFound && current + 1 < YTMACEQueue().count) {
            return (long long)(current + 1);
        }
    }
    if (OriginalNextVideoIndex == NULL) return -1;
    return ((long long (*)(id, SEL))OriginalNextVideoIndex)(receiver, selector);
}

static void YTMACEQueueReplaceAutoplay(id receiver, SEL selector, id response) {
    if (YTMACEQueueIsActive()) {
        return;
    }
    if (OriginalReplaceAutoplay == NULL) return;
    ((void (*)(id, SEL, id))OriginalReplaceAutoplay)(receiver, selector,
                                                     response);
}

static void YTMACEQueueCellControllerSetCell(id receiver, SEL selector,
                                             id cell) {
    if (YTMACEQueueIsActive()) {
        for (NSString *flag in @[@"_enableSwipeToRemove",
                                 @"_enableSwipeToRemoveInPlaylistWatchEp2"]) {
            @try {
                [receiver setValue:@YES forKey:flag];
            } @catch (__unused NSException *exception) {
            }
        }
    }
    if (OriginalCellControllerSetCell == NULL) return;
    ((void (*)(id, SEL, id))OriginalCellControllerSetCell)(receiver, selector,
                                                            cell);
}

static double YTMACEQueueAlphaForIndex(id receiver, SEL selector,
                                       unsigned long long index) {
    double value = 1.0;
    if (OriginalAlphaForIndex != NULL) {
        value = ((double (*)(id, SEL, unsigned long long))OriginalAlphaForIndex)(
            receiver, selector, index);
    }
    if (YTMACEQueueIsActive()) {
        if (value < 1.0) {
        }
        return 1.0;
    }
    return value;
}




static void YTMACEQueueClearSlideBackground(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 3) return;
    if ([NSStringFromClass([view class]) isEqualToString:
            @"YTSlideForActionsView"]) {
        view.backgroundColor = UIColor.clearColor;
        view.opaque = NO;
    }
    for (UIView *child in view.subviews) {
        YTMACEQueueClearSlideBackground(child, depth + 1);
    }
}

static void YTMACEQueueSlideLayoutSubviews(id receiver, SEL selector) {
    if (OriginalSlideLayoutSubviews != NULL) {
        ((void (*)(id, SEL))OriginalSlideLayoutSubviews)(receiver, selector);
    }
    if (!YTMACEQueueIsActive()) return;
    if (![receiver isKindOfClass:UIView.class]) return;
    UIView *view = receiver;
    UIView *content = nil;
    @try {
        id value = [receiver valueForKey:@"contentView"];
        content = [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        content = nil;
    }
    const BOOL sliding = content != nil &&
        fabs(CGRectGetMinX(content.frame)) > 0.5;
    view.backgroundColor = sliding
        ? [UIColor colorWithWhite:0.62 alpha:1.0]
        : UIColor.clearColor;
}

static void YTMACEQueueUpdateCellForIndex(id receiver, SEL selector, id cell,
                                          __unused long long index) {
    if (OriginalUpdateCellForIndex != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalUpdateCellForIndex)(
            receiver, selector, cell, index);
    }
    if (!YTMACEQueueIsActive()) return;
    if ([cell isKindOfClass:UIView.class]) {
        YTMACEQueueClearSlideBackground(cell, 0);
    }
}

static void YTMACEQueueCellPrepareForReuse(id receiver, SEL selector) {
    @try {
        id button = [receiver valueForKey:@"_swipeToRevealButton"];
        if ([button isKindOfClass:UIView.class]) {
            UIView *view = button;
            view.hidden = YES;
            view.frame = CGRectZero;
        }
    } @catch (__unused NSException *exception) {
    }
    @try {
        [receiver setValue:@NO forKey:@"_isRemovingWithAnimation"];
    } @catch (__unused NSException *exception) {
    }
    if ([receiver isKindOfClass:UIView.class]) {
        UIView *cell = receiver;
        YTMACEQueueClearSlideBackground(cell, 0);
        cell.alpha = 1.0;
        cell.transform = CGAffineTransformIdentity;
        for (UIView *subview in cell.subviews) {
            subview.alpha = 1.0;
            subview.transform = CGAffineTransformIdentity;
        }
    }
    if (OriginalCellPrepareForReuse == NULL) return;
    ((void (*)(id, SEL))OriginalCellPrepareForReuse)(receiver, selector);
}

static void YTMACEQueueSetCanReorder(id receiver, SEL selector, BOOL value) {
    if (OriginalSetCanReorder == NULL) return;
    ((void (*)(id, SEL, BOOL))OriginalSetCanReorder)(receiver, selector,
        YTMACEQueueIsActive() ? YES : value);
}

static BOOL YTMACEQueueAllowsReordering(id receiver, SEL selector,
                                        CGPoint point) {
    if (YTMACEQueueIsActive()) return YES;
    if (OriginalAllowsReordering == NULL) return NO;
    return ((BOOL (*)(id, SEL, CGPoint))OriginalAllowsReordering)(
        receiver, selector, point);
}

static void YTMACEQueueSetVideoCountText(id receiver, SEL selector, id text,
                                         BOOL countHidden, BOOL shuffleEnabled,
                                         BOOL shuffleSelected,
                                         BOOL loopEnabled, BOOL loopSelected,
                                         BOOL saveEnabled, BOOL shareEnabled,
                                         BOOL saveSelected, BOOL actionEnabled,
                                         long long loopMode, id renderer,
                                         BOOL useRendererSaveIcons,
                                         BOOL headerHidden) {
    if (OriginalSetVideoCountText == NULL) return;
    if (YTMACEQueueIsActive()) {
        shuffleEnabled = YES;
        loopEnabled = YES;
        actionEnabled = YES;
        loopMode = YTMACEQueueSavedLoopMode();
        loopSelected = loopMode != 0;
    }
    ((void (*)(id, SEL, id, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL,
               BOOL, long long, id, BOOL, BOOL))OriginalSetVideoCountText)(
        receiver, selector, text, countHidden, shuffleEnabled, shuffleSelected,
        loopEnabled, loopSelected, saveEnabled, shareEnabled, saveSelected,
        actionEnabled, loopMode, renderer, useRendererSaveIcons, headerHidden);
}

static IMP OriginalLegacySetVideoCountText;
static IMP OriginalShouldShowPlaylist;

static void YTMACEQueueLegacySetVideoCountText(id receiver, SEL selector, id text,
                                               BOOL countHidden, BOOL shuffleEnabled,
                                               BOOL shuffleSelected,
                                               BOOL loopEnabled, BOOL loopSelected,
                                               BOOL saveEnabled, BOOL shareEnabled,
                                               BOOL saveSelected, BOOL actionEnabled,
                                               long long loopMode, id renderer,
                                               BOOL useRendererSaveIcons) {
    if (OriginalLegacySetVideoCountText == NULL) return;
    if (YTMACEQueueIsActive()) {
        shuffleEnabled = YES;
        loopEnabled = YES;
        actionEnabled = YES;
        loopMode = YTMACEQueueSavedLoopMode();
        loopSelected = loopMode != 0;
    }
    ((void (*)(id, SEL, id, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL,
               BOOL, long long, id, BOOL))OriginalLegacySetVideoCountText)(
        receiver, selector, text, countHidden, shuffleEnabled, shuffleSelected,
        loopEnabled, loopSelected, saveEnabled, shareEnabled, saveSelected,
        actionEnabled, loopMode, renderer, useRendererSaveIcons);
}

static BOOL YTMACEQueueShouldShowPlaylist(id receiver, SEL selector) {
    if (YTMACEQueuePanelController != receiver) {
        YTMACEQueuePanelController = receiver;
    }
    if (YTMACEQueueIsActive()) return YES;
    if (OriginalShouldShowPlaylist == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalShouldShowPlaylist)(receiver, selector);
}

static void YTMACEQueueDidTapShuffle(id receiver, SEL selector) {
    if (!YTMACEQueueIsActive()) {
        if (OriginalDidTapShuffle == NULL) return;
        ((void (*)(id, SEL))OriginalDidTapShuffle)(receiver, selector);
        return;
    }
    NSMutableArray *queue = YTMACEQueue();
    NSString *currentID = YTMACEQueueCurrentVideoID();
    NSUInteger current = YTMACEQueueIndexOfVideo(currentID);
    if (current == NSNotFound || queue.count < 3) return;
    NSDictionary *entry = queue[current];
    [queue removeObjectAtIndex:current];
    for (NSUInteger index = queue.count; index > 1; index--) {
        const uint32_t pick = arc4random_uniform((uint32_t)index);
        [queue exchangeObjectAtIndex:index - 1 withObjectAtIndex:pick];
    }
    [queue insertObject:entry atIndex:0];
    YTMACEQueueSave();
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    for (NSDictionary *item in queue) {
        [order addObject:item[@"videoId"] ?: @"?"];
    }
    YTMACEQueueRebuildWatchPage();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        YTMACEQueueRefreshPanel();
        YTMACEQueueApplyLoopMode(YTMACEQueuePanelController,
                                 YTMACEQueueSavedLoopMode());
    });
}

static long long YTMACEQueueSavedLoopMode(void) {
    id value = YTMACEPreferenceObject(YTMACEQueueLoopKey);
    return [value respondsToSelector:@selector(longLongValue)]
        ? [value longLongValue] : 0;
}

static void YTMACEQueueStoreLoopMode(long long mode) {
    YTMACESetPreferenceObject(YTMACEQueueLoopKey, @(mode));
}

static void YTMACEQueueApplyLoopMode(id controller, long long mode) {
    if (controller == nil) return;
    @try {
        [controller setValue:@(mode) forKey:@"loopMode"];
    } @catch (__unused NSException *exception) {
    }
    id collection = nil;
    @try {
        collection =
            [controller valueForKey:@"playlistPanelCollectionViewController"];
    } @catch (__unused NSException *exception) {
        collection = nil;
    }
    if (collection == nil) return;
    @try {
        if ([collection respondsToSelector:@selector(setLoopButtonMode:)]) {
            ((void (*)(id, SEL, long long))objc_msgSend)(collection,
                @selector(setLoopButtonMode:), mode);
        }
        if ([collection respondsToSelector:@selector(setLoopButtonSelected:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(collection,
                @selector(setLoopButtonSelected:), mode != 0);
        }
    } @catch (__unused NSException *exception) {
    }
}

static void YTMACEQueueRestoreLoopMode(id controller) {
    if (controller == nil || !YTMACEQueueIsActive()) return;
    YTMACEQueueApplyLoopMode(controller, YTMACEQueueSavedLoopMode());
}

static void YTMACEQueueClearAll(void) {
    [YTMACEQueue() removeAllObjects];
    YTMACEQueueSave();
    id controller = YTMACEQueueControllerInstance;
    if ([controller respondsToSelector:@selector(clearQueue)]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(controller,
                @selector(clearQueue));
        } @catch (__unused NSException *exception) {
        }
    }
    YTMACEShowNotice(YTMACELocalized(@"Queue cleared"));
    YTMACEQueueRebuildWatchPage();
}

static void YTMACEQueueConfirmClear(void) {
    YTMACEShowYouTubeConfirmation(YTMACELocalized(@"Clear queue"),
        YTMACELocalized(@"Remove every video from the queue?"),
        YTMACELocalized(@"Clear"), ^{
        YTMACEQueueClearAll();
    });
}

// Closing the miniplayer ends the queue, as it ends YouTube's own.
// Originals of hooks installed on every class implementing a selector,
// keyed "selector|class"; a receiver finds its own through its class chain.
static NSMutableDictionary<NSString *, NSValue *> *YTMACEQueueFoundOriginals;

static IMP YTMACEQueueFoundOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil;
         cls = class_getSuperclass(cls)) {
        NSValue *value = YTMACEQueueFoundOriginals[[NSString
            stringWithFormat:@"%s|%@", sel_getName(selector),
            NSStringFromClass(cls)]];
        if (value != nil) return (IMP)value.pointerValue;
    }
    return NULL;
}

// Hooks each selector on every app class whose own method list has it; the
// miniplayer comes in more than one flavour. Only the method lists are read:
// asking the runtime to look a method up would run +initialize on classes
// that are not ready for it this early.
static void YTMACEQueueInstallFoundHooks(NSDictionary<NSString *, NSValue *> *hooks) {
    if (YTMACEQueueFoundOriginals == nil) {
        YTMACEQueueFoundOriginals = [NSMutableDictionary dictionary];
    }
    NSMutableSet<NSString *> *missing = [NSMutableSet setWithArray:hooks.allKeys];
    for (NSString *name in YTMACEAppClassNames()) {
        Class cls = NSClassFromString(name);
        if (cls == Nil) continue;
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int index = 0; index < count; index++) {
            NSString *selectorName = NSStringFromSelector(
                method_getName(methods[index]));
            NSValue *replacement = hooks[selectorName];
            if (replacement == nil) continue;
            IMP original = NULL;
            if (!YTMACEInstallInstanceHook(name, selectorName,
                                           (IMP)replacement.pointerValue,
                                           &original)) {
                continue;
            }
            YTMACEQueueFoundOriginals[[NSString stringWithFormat:@"%@|%@",
                selectorName, name]] =
                [NSValue valueWithPointer:(void *)original];
            [missing removeObject:selectorName];
            YTMACEDebugLog(@"queue", @"hook %@ on %@", selectorName, name);
        }
        free(methods);
    }
    for (NSString *selectorName in missing) {
        YTMACEDebugLog(@"queue", @"hook %@: no class", selectorName);
    }
}

// Drops the queue without touching the watch page, for when it is closing.
static void YTMACEQueueDropAll(void) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey) || YTMACEQueue().count == 0) return;
    [YTMACEQueue() removeAllObjects];
    YTMACEQueueSetCursor(nil);
    YTMACEQueueSave();
}

static void YTMACEQueueDidDismissMiniBar(id receiver, SEL selector) {
    YTMACEDebugLog(@"queue", @"miniplayer dismissed queue=%lu",
                      (unsigned long)YTMACEQueue().count);
    YTMACEQueueDropAll();
    IMP original = YTMACEQueueFoundOriginal(receiver, selector);
    if (original == NULL) return;
    ((void (*)(id, SEL))original)(receiver, selector);
}

static void YTMACEQueueDidTapAction(id receiver, SEL selector, id button) {
    if (!YTMACEQueueIsActive()) {
        if (OriginalDidTapAction == NULL) return;
        ((void (*)(id, SEL, id))OriginalDidTapAction)(receiver, selector,
                                                      button);
        return;
    }
    UIView *source = [button isKindOfClass:UIView.class] ? button : nil;
    YTMACEDownloadCoordinator *coordinator =
        YTMACEDownloadCoordinator.sharedCoordinator;
    NSMutableArray *actions = [NSMutableArray array];
    if (YTMACEQueue().count != 0 && YTMACEDownloadsEnabled()) {
        [actions addObject:[coordinator nativeSheetAction:
            YTMACELocalized(@"Download") icon:@"arrow.down.circle"
            handler:^{
                NSArray *queue = [YTMACEQueue() copy];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        YTMACEPresentVideoListDownloadMenu(queue,
                            YTMACELocalized(@"Queue"), source);
                    });
            }]];
    }
    [actions addObject:[coordinator nativeSheetAction:
        YTMACELocalized(@"Clear queue") icon:@"trash" handler:^{
            YTMACEQueueConfirmClear();
        }]];
    [coordinator presentPlaylistSheetWithTitle:nil subtitle:nil
                                    sourceView:source actions:actions];
}

static void YTMACEQueueDidTapLoop(id receiver, SEL selector) {
    if (OriginalDidTapLoop != NULL) {
        ((void (*)(id, SEL))OriginalDidTapLoop)(receiver, selector);
    }
    if (!YTMACEQueueIsActive()) return;
    const long long resolved = (YTMACEQueueSavedLoopMode() + 1) % 3;
    YTMACEQueueStoreLoopMode(resolved);
    YTMACEQueueApplyLoopMode(receiver, resolved);
}

static BOOL YTMACEQueueHasStep(NSInteger offset) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    NSUInteger current = YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
    if (current == NSNotFound) {
        return offset > 0 && YTMACEQueueNextIndex() != NSNotFound;
    }
    if (YTMACEQueueSavedLoopMode() != 0) return YTMACEQueue().count > 1;
    const NSInteger target = (NSInteger)current + offset;
    return target >= 0 && target < (NSInteger)YTMACEQueue().count;
}

static BOOL YTMACEQueueAutonavHasNext(id receiver, SEL selector) {
    if (YTMACEQueueHasStep(1)) return YES;
    if (OriginalAutonavHasNext == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalAutonavHasNext)(receiver, selector);
}

static BOOL YTMACEQueueAutonavHasPrevious(id receiver, SEL selector) {
    if (YTMACEQueueHasStep(-1)) return YES;
    if (OriginalAutonavHasPrevious == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalAutonavHasPrevious)(receiver, selector);
}

static BOOL YTMACEQueueControllerHasNext(id receiver, SEL selector) {
    if (YTMACEQueueHasStep(1)) return YES;
    if (OriginalQueueHasNext == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalQueueHasNext)(receiver, selector);
}

static BOOL YTMACEQueueControllerHasPrevious(id receiver, SEL selector) {
    if (YTMACEQueueHasStep(-1)) return YES;
    if (OriginalQueueHasPrevious == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalQueueHasPrevious)(receiver, selector);
}

static unsigned long long YTMACEQueueNextNavigable(id receiver, SEL selector) {
    if (YTMACEQueueHasStep(1)) {
        NSUInteger current =
            YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
        if (current != NSNotFound) {
            const NSUInteger count = YTMACEQueue().count;
            return (unsigned long long)((current + 1) % MAX(count, 1u));
        }
        return (unsigned long long)YTMACEQueueNextIndex();
    }
    if (OriginalNextNavigable == NULL) return 0;
    return ((unsigned long long (*)(id, SEL))OriginalNextNavigable)(receiver,
                                                                    selector);
}

static unsigned long long YTMACEQueuePreviousNavigable(id receiver,
                                                       SEL selector) {
    if (YTMACEQueueHasStep(-1)) {
        NSUInteger current =
            YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
        const NSUInteger count = YTMACEQueue().count;
        if (current != NSNotFound && count != 0) {
            return (unsigned long long)(current == 0 ? count - 1 : current - 1);
        }
    }
    if (OriginalPreviousNavigable == NULL) return 0;
    return ((unsigned long long (*)(id, SEL))OriginalPreviousNavigable)(
        receiver, selector);
}

static id YTMACEQueuePanelByline(id receiver, SEL selector) {
    if (YTMACEQueueIsActive()) {
        NSUInteger current =
            YTMACEQueueIndexOfVideo(YTMACEQueueCurrentVideoID());
        const NSUInteger count = YTMACEQueue().count;
        if (current != NSNotFound && count != 0) {
            return [NSString stringWithFormat:@"%@ • %lu/%lu",
                YTMACELocalized(@"Queue"), (unsigned long)(current + 1),
                (unsigned long)count];
        }
    }
    if (OriginalPanelByline == NULL) return nil;
    return ((id (*)(id, SEL))OriginalPanelByline)(receiver, selector);
}

static BOOL YTMACEQueueIsQueue(id receiver, SEL selector) {
    if (YTMACEQueuePanelController != receiver) {
        YTMACEQueuePanelController = receiver;
    }
    if (YTMACEQueueIsActive()) return YES;
    if (OriginalIsQueue == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalIsQueue)(receiver, selector);
}

static BOOL YTMACEQueueHasContents(id receiver, SEL selector) {
    if (YTMACEQueuePanelController != receiver) {
        YTMACEQueuePanelController = receiver;
    }
    if (YTMACEQueueIsActive()) return YES;
    if (OriginalHasQueueContents == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalHasQueueContents)(receiver, selector);
}

// Whether the player is on a live stream. At the live edge the playback time
// equals the length, which would otherwise look like the end of the video.
BOOL YTMACEQueueVideoIsLive(NSString *videoID, id player) {
    id single = YTMACEQueueValue(player, @[@"activeVideo"]);
    SEL pegged = NSSelectorFromString(@"isPeggedToLive");
    if ([single respondsToSelector:pegged] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(single, pegged)) {
        return YES;
    }
    static NSString *cachedID;
    static BOOL cachedLive;
    if (videoID.length != 0 && [videoID isEqualToString:cachedID]) return cachedLive;
    id details = nil;
    @try {
        details = YTMACEQueueVideoDetails(
            YTMACEQueueValue(player, @[@"contentPlayerResponse", @"playerResponse"]));
        if (details == nil && videoID.length != 0) {
            details = YTMACEQueueVideoDetails(YTMACECachedPlayerResponse(videoID));
        }
    } @catch (__unused NSException *exception) {
    }
    SEL liveSelector = NSSelectorFromString(@"isLive");
    if (details == nil || ![details respondsToSelector:liveSelector]) return NO;
    const BOOL live = ((BOOL (*)(id, SEL))objc_msgSend)(details, liveSelector);
    cachedID = [videoID copy];
    cachedLive = live;
    return live;
}

static void YTMACEQueueHandlePlaybackTime(NSNotification *notification) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return;
    id receiver = notification.object;
    if (receiver == nil) return;
    // Feed previews run their own player; only the watch player drives the
    // queue and names its current video.
    id watchPlayer = YTMACEQueuePlayerViewController;
    if (watchPlayer != nil && receiver != watchPlayer) return;
    YTMACEQueueResponder = receiver;
    id live = YTMACEQueueValue(receiver, @[@"currentVideoID", @"contentVideoID"]);
    if ([live isKindOfClass:NSString.class] && [live length] != 0 &&
        ![live isEqualToString:YTMACEQueueActiveVideo]) {
        YTMACEQueueActiveVideo = live;
        YTMACEQueueActiveVideoTime = 0;
        if (receiver == YTMACEQueuePlayerViewController &&
            YTMACEQueueNoteStarted(live)) {
            YTMACEQueueRefreshPanel();
        }
    }
    YTMACEQueuePauseIfPending(receiver, live, YES);
    if (YTMACEQueue().count == 0) return;
    SEL totalSelector = NSSelectorFromString(@"currentVideoTotalMediaTime");
    if (![receiver respondsToSelector:totalSelector]) return;
    const double total = ((double (*)(id, SEL))objc_msgSend)(receiver, totalSelector);
    const double time = [notification.userInfo[@"time"] doubleValue];
    if (total <= 0.0 || time <= 0.0) return;
    // Track the video that is finishing itself rather than the last requested
    // ID, which prefetching changes; otherwise a late tick from the old video
    // advances a second time and skips a queued item.
    NSString *finishing = [live isKindOfClass:NSString.class] && [live length] != 0
        ? (NSString *)live : YTMACELastVideoID();
    if (finishing.length == 0) return;
    if (YTMACEQueueVideoIsLive(finishing, receiver)) return;
    const BOOL advanced =
        [finishing isEqualToString:YTMACEQueueAdvancedFromVideoID];
    if (time < total - 0.75) {
        if (advanced && time < MAX(total - 5.0, total * 0.5)) {
            YTMACEQueueAdvancedFromVideoID = nil;
        }
        return;
    }
    if (advanced) return;
    if (YTMACEQueueIndexOfVideo(finishing) == NSNotFound) {
        // Only the watch player, never a muted feed preview, hands over to
        // the queue after a video that was opened outside it.
        if (receiver != YTMACEQueuePlayerViewController ||
            !YTMACEQueueVideoIsOpen() ||
            YTMACEQueueNextIndex() == NSNotFound) {
            return;
        }
    }
    if (YTMACEFeatureEnabled(@"YTMACE.Preference.Playback.AutoplayDisabled")) {
        return;
    }
    YTMACEQueueAdvancedFromVideoID = finishing;
    YTMACEQueueAdvance(finishing);
}


static NSString *const YTMACEQueueSentinelPrefix = @"YTMACEQ|";

static id YTMACEQueueSentinelCommand(NSString *action, NSString *videoID) {
    id command = YTMACEQueueMessage(@"YTICommand");
    if (command == nil) return nil;
    NSString *marker = [NSString stringWithFormat:@"%@%@|%@",
        YTMACEQueueSentinelPrefix, action, videoID];
    [command setValue:[marker dataUsingEncoding:NSUTF8StringEncoding]
               forKey:@"clickTrackingParams"];
    return command;
}

static id YTMACEQueueMenuItem(NSString *label, NSString *action,
                              NSString *videoID) {
    id wrapper = YTMACEQueueMessage(@"YTIMenuItemSupportedRenderers");
    id item = YTMACEQueueMessage(@"YTIMenuServiceItemRenderer");
    id command = YTMACEQueueSentinelCommand(action, videoID);
    if (wrapper == nil || item == nil || command == nil) return nil;
    id text = YTMACEQueueFormatted(label);
    if (text != nil) [item setValue:text forKey:@"text"];
    [item setValue:command forKey:@"serviceEndpoint"];
    [wrapper setValue:item forKey:@"menuServiceItemRenderer"];
    return wrapper;
}

static id YTMACEQueueItemMenu(NSString *videoID) {
    id supported = YTMACEQueueMessage(@"YTIMenuSupportedRenderers");
    id renderer = YTMACEQueueMessage(@"YTIMenuRenderer");
    if (supported == nil || renderer == nil) return nil;
    NSMutableArray *items = [renderer valueForKey:@"itemsArray"];
    if (items == nil) return nil;
    id playNext = YTMACEQueueMenuItem(YTMACELocalized(@"Play next in queue"),
                                      @"next", videoID);
    id remove = YTMACEQueueMenuItem(YTMACELocalized(@"Remove from queue"),
                                    @"remove", videoID);
    if (playNext != nil) [items addObject:playNext];
    if (remove != nil) [items addObject:remove];
    if (items.count == 0) return nil;
    [supported setValue:renderer forKey:@"menuRenderer"];
    return supported;
}

static BOOL YTMACEQueueHandleSentinel(id command) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    NSString *dump = YTMACEQueueClip(command, 600);
    NSRange range = [dump rangeOfString:YTMACEQueueSentinelPrefix];
    if (range.location == NSNotFound) return NO;
    NSString *tail = [dump substringFromIndex:NSMaxRange(range)];
    NSArray<NSString *> *parts = [tail componentsSeparatedByString:@"|"];
    if (parts.count < 2) return NO;
    NSString *action = parts[0];
    NSString *videoID = [parts[1] substringToIndex:
        MIN((NSUInteger)11, [parts[1] length])];
    NSUInteger index = YTMACEQueueIndexOfVideo(videoID);
    if (index == NSNotFound) return NO;
    NSDictionary *entry = YTMACEQueue()[index];
    if ([action isEqualToString:@"remove"]) {
        YTMACEQueueRemoveAt(index);
        YTMACEQueueSave();
        id controller = YTMACEQueueControllerInstance;
        if ([controller respondsToSelector:@selector(removeVideoID:)]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(controller,
                    @selector(removeVideoID:), videoID);
            } @catch (__unused NSException *exception) {
            }
        }
        YTMACEShowNotice(YTMACELocalized(@"Removed from queue"));
        YTMACEQueueRebuildWatchPage();
    } else if ([action isEqualToString:@"next"]) {
        NSUInteger target = YTMACEQueueUpcomingIndex(YTMACEQueueOpenVideoID());
        if (index < target) target--;
        if (index == target) {
            YTMACEShowNotice(YTMACELocalized(@"Playing next"));
            return YES;
        }
        [YTMACEQueue() removeObjectAtIndex:index];
        [YTMACEQueue() insertObject:entry atIndex:MIN(target,
            YTMACEQueue().count)];
        YTMACEQueueSave();
        YTMACEShowNotice(YTMACELocalized(@"Playing next"));
    } else {
        return NO;
    }
    YTMACEQueueRefreshPanel();
    return YES;
}

static BOOL YTMACEQueueHandleDiscovery(id command, id view) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    NSString *params = nil;
    @try {
        params = YTMACEQueueDiscoveryParams(command);
    } @catch (__unused NSException *exception) {
        return NO;
    }
    if (params.length == 0) return NO;
    NSString *decoded = [params stringByRemovingPercentEncoding] ?: params;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:decoded
        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (data.length == 0) return NO;
    int position = 0;
    NSString *videoID = YTMACEQueueVideoIDFromParams(data, &position);
    if (videoID.length == 0) return NO;
    if (position != 2 && position != 3) return NO;
    YTMACEQueueAdd(videoID, YTMACEQueueTitleNearView(view), position == 2);
    return YES;
}

static void YTMACEQueueDiscoveryExecute(id receiver, SEL selector, id command,
                                        id entry, id view, id sender) {
    if (YTMACEQueueHandleDiscovery(command, view)) return;
    if (OriginalDiscoveryExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalDiscoveryExecute)(
        receiver, selector, command, entry, view, sender);
}


static NSString *YTMACEQueueClip(id object, NSUInteger limit) {
    NSString *text = nil;
    @try {
        text = [object description];
    } @catch (__unused NSException *exception) {
        return @"<description failed>";
    }
    if (text.length == 0) return @"<empty>";
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (text.length <= limit) return text;
    return [text substringToIndex:limit];
}




// Queue adds that carry the video directly (queueAddEndpoint, or the
// queueAddMenuItemCommand YouTube sends when nothing is playing).
static BOOL YTMACEQueueHandleEndpointAdd(NSString *dump, id view) {
    NSRange marker = [dump rangeOfString:@"queue_add_endpoint"];
    if (marker.location == NSNotFound) marker = [dump rangeOfString:@"queueAddEndpoint"];
    if (marker.location == NSNotFound) {
        marker = [dump rangeOfString:@"queue_add_menu_item_command"];
    }
    if (marker.location == NSNotFound) {
        marker = [dump rangeOfString:@"queueAddMenuItemCommand"];
    }
    // Only a command that is itself a queue add, not one (like a menu) that
    // merely contains queue options somewhere inside it.
    if (marker.location == NSNotFound || marker.location > 300) return NO;
    if ([dump containsString:@"menu_renderer"] ||
        [dump containsString:@"menuRenderer"] ||
        [dump containsString:@"popup"]) {
        return NO;
    }
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"video_?[iI]d:\\s*\"([A-Za-z0-9_-]{11})\""
                                                               options:0 error:NULL];
    });
    NSRange tail = NSMakeRange(marker.location, dump.length - marker.location);
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
                                                           range:tail];
    if (match == nil) return NO;
    NSString *videoID = [dump substringWithRange:[match rangeAtIndex:1]];
    NSString *upper = dump.uppercaseString;
    const BOOL playNext = [upper containsString:@"AFTER_CURRENT"] ||
        [upper containsString:@"PLAY_NEXT"];
    YTMACEQueueAdd(videoID, YTMACEQueueTitleNearView(view), playNext);
    return YES;
}

static BOOL YTMACEQueueHandleMenuAdd(id command, id view) {
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return NO;
    NSString *dump = nil;
    @try {
        dump = [command description];
    } @catch (__unused NSException *exception) {
        return NO;
    }
    if (![dump containsString:@"getWatchNextQueueAddCommand"]) {
        return YTMACEQueueHandleEndpointAdd(dump, view);
    }
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"getWatchNextQueueAddCommand\\]\\s*params:\\s*\"([^\"]+)\""
                                                               options:0 error:NULL];
    });
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
        range:NSMakeRange(0, dump.length)];
    if (match == nil) return NO;
    NSString *params = [dump substringWithRange:[match rangeAtIndex:1]];
    NSString *decoded = [params stringByRemovingPercentEncoding] ?: params;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:decoded
        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    NSString *videoID = data.length ? YTMACEQueueVideoIDFromParams(data, NULL) : nil;
    if (videoID.length == 0) return NO;
    BOOL playNext = YES;
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    for (NSUInteger index = 0; index + 1 < data.length; index++) {
        if (bytes[index] == 0x18 && (bytes[index + 1] == 0x01 || bytes[index + 1] == 0x02)) {
            playNext = bytes[index + 1] == 0x01;
            break;
        }
    }
    YTMACEQueueAdd(videoID, YTMACEQueueTitleNearView(view), playNext);
    return YES;
}

static id YTMACEQueueConditionalItem(id wrapper) {
    SEL getter = NSSelectorFromString(@"menuConditionalServiceItemRenderer");
    SEL has = NSSelectorFromString(@"hasMenuConditionalServiceItemRenderer");
    if (![wrapper respondsToSelector:getter] || ![wrapper respondsToSelector:has]) return nil;
    if (!((BOOL (*)(id, SEL))objc_msgSend)(wrapper, has)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(wrapper, getter);
}

void YTMACEQueuePrepareMenuRenderers(id renderers) {
    if (![renderers isKindOfClass:NSArray.class]) return;
    if (!YTMACEFeatureEnabled(YTMACEQueueKey)) return;
    NSMutableDictionary<NSString *, id> *commands = [NSMutableDictionary dictionary];
    NSMutableArray *upsells = [NSMutableArray array];
    for (id wrapper in renderers) {
        id item = YTMACEQueueConditionalItem(wrapper);
        if (item == nil) continue;
        NSString *dump = [item description];
        NSString *icon = [dump containsString:@"QUEUE_PLAY_NEXT"] ? @"next"
            : ([dump containsString:@"ADD_TO_REMOTE_QUEUE"] ? @"last" : nil);
        if (icon == nil) continue;
        if ([dump containsString:@"getWatchNextQueueAddCommand"]) {
            if (commands[icon] == nil) commands[icon] = [item valueForKey:@"serviceEndpoint"];
        } else if ([dump containsString:@"SPunlimited"]) {
            [upsells addObject:@[item, icon]];
        }
    }
    for (NSArray *pair in upsells) {
        id command = commands[pair[1]];
        if (command == nil) continue;
        id item = pair[0];
        [item setValue:command forKey:@"serviceEndpoint"];
        SEL clearIcon = NSSelectorFromString(@"setSecondaryIcon:");
        if ([item respondsToSelector:clearIcon]) {
            ((void (*)(id, SEL, id))objc_msgSend)(item, clearIcon, nil);
        }
    }
}

static BOOL YTMACEQueueRouterHandle(id receiver, SEL selector, id command,
                                    id entry, id view, id sender) {
    YTMACEQueueNoteRouter(receiver, OriginalRouterHandle, NO, view, sender);
    if (YTMACEQueueHandleMenuAdd(command, view)) return YES;
    if (YTMACEQueueHandleSentinel(command)) return YES;
    if (YTMACEQueueHandleDiscovery(command, view)) return YES;
    if (OriginalRouterHandle == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id))OriginalRouterHandle)(
        receiver, selector, command, entry, view, sender);
}

static BOOL YTMACEQueueRouterHandleCompletion(id receiver, SEL selector,
                                              id command, id entry, id view,
                                              id sender, id block) {
    YTMACEQueueNoteRouter(receiver, OriginalRouterHandleCompletion, YES, view,
                          sender);
    if (YTMACEQueueHandleMenuAdd(command, view)) return YES;
    if (YTMACEQueueHandleSentinel(command)) return YES;
    if (YTMACEQueueHandleDiscovery(command, view)) return YES;
    if (OriginalRouterHandleCompletion == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id, id))OriginalRouterHandleCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static BOOL YTMACEQueueScopedRouterHandle(id receiver, SEL selector, id command,
                                          id entry, id view, id sender) {
    YTMACEQueueNoteRouter(receiver, OriginalScopedRouterHandle, NO, view,
                          sender);
    if (YTMACEQueueHandleMenuAdd(command, view)) return YES;
    if (YTMACEQueueHandleSentinel(command)) return YES;
    if (YTMACEQueueHandleDiscovery(command, view)) return YES;
    if (OriginalScopedRouterHandle == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id))OriginalScopedRouterHandle)(
        receiver, selector, command, entry, view, sender);
}

static BOOL YTMACEQueueScopedRouterHandleCompletion(id receiver, SEL selector,
                                                    id command, id entry,
                                                    id view, id sender,
                                                    id block) {
    YTMACEQueueNoteRouter(receiver, OriginalScopedRouterHandleCompletion, YES,
                          view, sender);
    if (YTMACEQueueHandleMenuAdd(command, view)) return YES;
    if (YTMACEQueueHandleSentinel(command)) return YES;
    if (YTMACEQueueHandleDiscovery(command, view)) return YES;
    if (OriginalScopedRouterHandleCompletion == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id, id))
        OriginalScopedRouterHandleCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static IMP OriginalLegacyQueueMenuAdd;
static IMP OriginalLegacyWatchNextQueueAdd;

static void YTMACELegacyQueueMenuAdd(id receiver, SEL selector, id command,
                                     id entry, id view, id sender) {
    if (YTMACEQueueHandleMenuAdd(command, view)) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalLegacyQueueMenuAdd)(
        receiver, selector, command, entry, view, sender);
}

static void YTMACELegacyWatchNextQueueAdd(id receiver, SEL selector, id command,
                                          id entry, id view, id sender) {
    if (YTMACEQueueHandleMenuAdd(command, view)) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalLegacyWatchNextQueueAdd)(
        receiver, selector, command, entry, view, sender);
}

// This YouTube build routes queue menu taps to the Impl subclasses, which
// override the base-class methods hooked above.
static IMP OriginalImplMenuExecute;
static IMP OriginalImplMenuExecuteCompletion;
static IMP OriginalImplMenuHandle;
static IMP OriginalImplMenuHandleCompletion;
static IMP OriginalImplWatchNextExecute;
static IMP OriginalImplWatchNextExecuteCompletion;

static BOOL YTMACEQueueTakeMenuCommand(id command, id view, id sender) {
    YTMACEQueueCommandSender = sender;
    YTMACEQueueCommandView = view;
    return YTMACEQueueHandleMenuAdd(command, view);
}

static CFAbsoluteTime YTMACEQueueMenuTapTime;

static void YTMACEImplMenuExecute(id receiver, SEL selector, id command,
                                  id entry, id view, id sender) {
    if (YTMACEQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalImplMenuExecute)(
        receiver, selector, command, entry, view, sender);
}

static void YTMACEImplMenuExecuteCompletion(id receiver, SEL selector,
                                            id command, id entry, id view,
                                            id sender, id block) {
    if (YTMACEQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuExecuteCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))OriginalImplMenuExecuteCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static void YTMACEImplMenuHandle(id receiver, SEL selector, id command,
                                 id entry, id view, id sender) {
    if (YTMACEQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuHandle == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalImplMenuHandle)(
        receiver, selector, command, entry, view, sender);
}

static void YTMACEImplMenuHandleCompletion(id receiver, SEL selector,
                                           id command, id entry, id view,
                                           id sender, id block) {
    if (YTMACEQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuHandleCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))OriginalImplMenuHandleCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static void YTMACEImplWatchNextExecute(id receiver, SEL selector, id command,
                                       id entry, id view, id sender) {
    if (YTMACEQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplWatchNextExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalImplWatchNextExecute)(
        receiver, selector, command, entry, view, sender);
}

static void YTMACEImplWatchNextExecuteCompletion(id receiver, SEL selector,
                                                 id command, id entry,
                                                 id view, id sender,
                                                 id block) {
    if (YTMACEQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplWatchNextExecuteCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))
        OriginalImplWatchNextExecuteCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

void YTMACEInstallQueueHooks(void) {
    YTMACEInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)YTMACEImplMenuExecute, &OriginalImplMenuExecute);
    YTMACEInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:completionBlock:",
        (IMP)YTMACEImplMenuExecuteCompletion,
        &OriginalImplMenuExecuteCompletion);
    YTMACEInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"handleQueueAddMenuItemWithCommand:entry:fromView:sender:",
        (IMP)YTMACEImplMenuHandle, &OriginalImplMenuHandle);
    YTMACEInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"handleQueueAddMenuItemWithCommand:entry:fromView:sender:"
        @"completionBlock:",
        (IMP)YTMACEImplMenuHandleCompletion,
        &OriginalImplMenuHandleCompletion);
    YTMACEInstallInstanceHook(@"YTGetWatchNextQueueAddCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)YTMACEImplWatchNextExecute, &OriginalImplWatchNextExecute);
    YTMACEInstallInstanceHook(@"YTGetWatchNextQueueAddCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:completionBlock:",
        (IMP)YTMACEImplWatchNextExecuteCompletion,
        &OriginalImplWatchNextExecuteCompletion);
    YTMACEInstallInstanceHook(@"YTQueueAddMenuItemCommandHandler",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)YTMACELegacyQueueMenuAdd, &OriginalLegacyQueueMenuAdd);
    YTMACEInstallInstanceHook(@"YTGetWatchNextQueueAddCommandHandler",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)YTMACELegacyWatchNextQueueAdd, &OriginalLegacyWatchNextQueueAdd);
    YTMACEInstallInstanceHook(
        @"MDXRequestDeviceDiscoveryCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)YTMACEQueueDiscoveryExecute, &OriginalDiscoveryExecute);
    YTMACEInstallInstanceHook(
        @"YTDefaultQueueWatchNextResponseParser",
        @"playlistPanelRendererFromWatchNextResponse:",
        (IMP)YTMACEQueuePanelParse, &OriginalPanelParse);
    if (!YTMACEInstallInstanceHook(@"YTPlaylistPanelSectionController",
        @"setVideoCountText:videoCountHidden:shuffleEnabled:shuffleSelected:"
        @"loopEnabled:loopSelected:saveEnabled:shareEnabled:saveSelected:"
        @"actionEnabled:loopMode:playlistPanelRenderer:useRendererSaveIcons:"
        @"headerHidden:",
        (IMP)YTMACEQueueSetVideoCountText, &OriginalSetVideoCountText)) {
        YTMACEInstallInstanceHook(@"YTPlaylistPanelSectionController",
            @"setVideoCountText:videoCountHidden:shuffleEnabled:shuffleSelected:"
            @"loopEnabled:loopSelected:saveEnabled:shareEnabled:saveSelected:"
            @"actionEnabled:loopMode:playlistPanelRenderer:useRendererSaveIcons:",
            (IMP)YTMACEQueueLegacySetVideoCountText, &OriginalLegacySetVideoCountText);
    }
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController",
        @"didTapShuffleButton", (IMP)YTMACEQueueDidTapShuffle,
        &OriginalDidTapShuffle);
    YTMACEInstallInstanceHook(@"YTAutoplayAutonavController", @"hasNextVideo",
        (IMP)YTMACEQueueAutonavHasNext, &OriginalAutonavHasNext);
    YTMACEInstallInstanceHook(@"YTAutoplayAutonavController",
        @"hasPreviousVideo", (IMP)YTMACEQueueAutonavHasPrevious,
        &OriginalAutonavHasPrevious);
    YTMACEInstallInstanceHook(@"YTQueueController", @"nextNavigableVideoIndex",
        (IMP)YTMACEQueueNextNavigable, &OriginalNextNavigable);
    YTMACEInstallInstanceHook(@"YTQueueController",
        @"previousNavigableVideoIndex", (IMP)YTMACEQueuePreviousNavigable,
        &OriginalPreviousNavigable);
    YTMACEInstallInstanceHook(@"YTQueueController", @"hasNextVideo",
        (IMP)YTMACEQueueControllerHasNext, &OriginalQueueHasNext);
    YTMACEInstallInstanceHook(@"YTQueueController", @"hasPreviousVideo",
        (IMP)YTMACEQueueControllerHasPrevious, &OriginalQueueHasPrevious);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController",
        @"didTapActionButton:", (IMP)YTMACEQueueDidTapAction,
        &OriginalDidTapAction);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController", @"didTapLoopButton",
        (IMP)YTMACEQueueDidTapLoop, &OriginalDidTapLoop);
    YTMACEInstallInstanceHook(
        @"YTPlaylistPanelProminentThumbnailVideoCellController", @"setCell:",
        (IMP)YTMACEQueueCellControllerSetCell, &OriginalCellControllerSetCell);
    YTMACEInstallInstanceHook(@"YTSlideForActionsView", @"layoutSubviews",
        (IMP)YTMACEQueueSlideLayoutSubviews, &OriginalSlideLayoutSubviews);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelSectionController",
        @"updateCell:forIndex:", (IMP)YTMACEQueueUpdateCellForIndex,
        &OriginalUpdateCellForIndex);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelSectionController",
        @"alphaForIndex:", (IMP)YTMACEQueueAlphaForIndex,
        &OriginalAlphaForIndex);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelProminentThumbnailVideoCell",
        @"prepareForReuse", (IMP)YTMACEQueueCellPrepareForReuse,
        &OriginalCellPrepareForReuse);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelProminentThumbnailVideoCell",
        @"setCanReorder:", (IMP)YTMACEQueueSetCanReorder,
        &OriginalSetCanReorder);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelProminentThumbnailVideoCell",
        @"allowsReorderingAtPoint:", (IMP)YTMACEQueueAllowsReordering,
        &OriginalAllowsReordering);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController", @"nextVideoTitle",
        (IMP)YTMACEQueueNextVideoTitle, &OriginalNextVideoTitle);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController", @"nextVideoIndex",
        (IMP)YTMACEQueueNextVideoIndex, &OriginalNextVideoIndex);
    YTMACEInstallInstanceHook(@"YTQueueAutoplayController",
        @"replaceAutoplayItemsWithWatchNextResponse:",
        (IMP)YTMACEQueueReplaceAutoplay, &OriginalReplaceAutoplay);
    YTMACEInstallInstanceHook(@"YTQueueController",
        @"canMoveItemAtIndexPath:toIndexPath:", (IMP)YTMACEQueueCanMoveItem,
        &OriginalCanMoveItem);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController", @"byline",
        (IMP)YTMACEQueuePanelByline, &OriginalPanelByline);
    YTMACEInstallInstanceHook(@"YTPlaylistPanelController", @"isQueue",
        (IMP)YTMACEQueueIsQueue, &OriginalIsQueue);
    if (!YTMACEInstallInstanceHook(@"YTPlaylistPanelController",
        @"hasQueueContents", (IMP)YTMACEQueueHasContents,
        &OriginalHasQueueContents)) {
        YTMACEInstallInstanceHook(@"YTPlaylistPanelController",
            @"shouldShowPlaylist", (IMP)YTMACEQueueShouldShowPlaylist,
            &OriginalShouldShowPlaylist);
    }
    YTMACEInstallInstanceHook(@"YTQueueController",
        @"moveItemAtIndexPath:toIndexPath:userTriggered:",
        (IMP)YTMACEQueueMoveItem, &OriginalMoveItem);
    YTMACEInstallInstanceHook(@"YTQueueController",
        @"removeItemAtIndexPath:userTriggered:",
        (IMP)YTMACEQueueRemoveItem, &OriginalRemoveItem);
    YTMACEInstallInstanceHook(@"YTQueueController", @"removeQueueItemAtIndex:",
        (IMP)YTMACEQueueRemoveIndex, &OriginalRemoveIndex);
    YTMACEInstallInstanceHook(@"YTQueueController", @"clearQueue",
        (IMP)YTMACEQueueClearQueue, &OriginalClearQueue);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didPressNext:", (IMP)YTMACEQueueDidPressNext, &OriginalDidPressNext);
    YTMACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didPressPrevious:", (IMP)YTMACEQueueDidPressPrevious,
        &OriginalDidPressPrevious);
    YTMACEInstallInstanceHook(@"YTAutoplayAutonavController", @"playNext",
        (IMP)YTMACEQueueAutonavPlayNext, &OriginalAutonavPlayNext);
    YTMACEInstallInstanceHook(
        @"YTWatchViewController", @"updateWithWatchNextResponse:",
        (IMP)YTMACEQueueViewUpdateWatchNext, &OriginalViewUpdateWatchNext);
    YTMACEInstallInstanceHook(
        @"YTPlaylistPanelController", @"initWithAccountID:parentResponder:",
        (IMP)YTMACEQueuePanelInit, &OriginalPanelInit);
    YTMACEInstallInstanceHook(
        @"YTPlaylistPanelController",
        @"initWithAccountID:parentResponder:queueController:",
        (IMP)YTMACEQueuePanelInitQueue, &OriginalPanelInitQueue);
    YTMACEInstallInstanceHook(
        @"YTQueueController", @"initWithAccountID:parentResponder:",
        (IMP)YTMACEQueueControllerInit, &OriginalQueueControllerInit);
    YTMACEInstallInstanceHook(
        @"YTWatchController", @"prepareWithWatchNextResponse:",
        (IMP)YTMACEQueuePrepareWatchNext, &OriginalPrepareWatchNext);
    YTMACEInstallInstanceHook(
        @"YTPlayerViewController", @"setWatchNextResponse:",
        (IMP)YTMACEQueueSetWatchNext, &OriginalSetWatchNext);
    YTMACEInstallInstanceHook(
        @"YTIWatchNextResponse", @"yt_playlistPanelRenderer",
        (IMP)YTMACEQueueResponsePanel, &OriginalResponsePanel);
    YTMACEInstallInstanceHook(@"YTCommandRouter",
        @"handleCommand:entry:fromView:sender:",
        (IMP)YTMACEQueueRouterHandle, &OriginalRouterHandle);
    YTMACEInstallInstanceHook(@"YTCommandRouter",
        @"handleCommand:entry:fromView:sender:completionBlock:",
        (IMP)YTMACEQueueRouterHandleCompletion, &OriginalRouterHandleCompletion);
    YTMACEInstallInstanceHook(@"YTAccountScopedCommandRouter",
        @"handleCommand:entry:fromView:sender:",
        (IMP)YTMACEQueueScopedRouterHandle, &OriginalScopedRouterHandle);
    YTMACEInstallInstanceHook(@"YTAccountScopedCommandRouter",
        @"handleCommand:entry:fromView:sender:completionBlock:",
        (IMP)YTMACEQueueScopedRouterHandleCompletion,
        &OriginalScopedRouterHandleCompletion);
    YTMACEQueueInstallFoundHooks(@{
        @"didDismissMiniBar":
            [NSValue valueWithPointer:(void *)YTMACEQueueDidDismissMiniBar],
    });
    [NSNotificationCenter.defaultCenter
        addObserverForName:@"YTMACEPlaybackTimeDidChange"
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) {
        YTMACEQueueHandlePlaybackTime(notification);
    }];
}

// The Premium page that opens after a queue tap: swap the line under the
// headline for a pointer to Local Queue. That line is the only long 20pt
// regular text without numbers (the price line under it has them).
NSAttributedString *YTMACEQueuePremiumText(NSAttributedString *value) {
    if (YTMACEQueueMenuTapTime == 0 || CFAbsoluteTimeGetCurrent() - YTMACEQueueMenuTapTime > 8.0) return nil;
    if (![value isKindOfClass:NSAttributedString.class] || value.length < 20) return nil;
    NSString *text = value.string;
    UIFont *font = [value attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
    const BOOL bold = [font isKindOfClass:UIFont.class] &&
        (font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold);
    const BOOL digits = [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound;
    const BOOL lines = [text containsString:@"\n"];
    const CGFloat size = [font isKindOfClass:UIFont.class] ? font.pointSize : 0.0;
    if (bold || digits || lines || size < 15.0 || size > 24.0) return nil;
    YTMACEQueueMenuTapTime = 0;
    YTMACEDebugLog(@"queue", @"premium line replaced size=%.1f '%@'", size, [text substringToIndex:MIN((NSUInteger)40, text.length)]);
    NSDictionary *attributes = [value attributesAtIndex:0 effectiveRange:NULL];
    return [[NSAttributedString alloc] initWithString:
        YTMACELocalized(@"To queue videos without Premium, turn on Local Queue in YTMACE settings.")
                                           attributes:attributes];
}

// Remember queue taps from video menus while Local Queue is off.
void YTMACEQueueWrapMenuActions(id renderers, id actions) {
    if (YTMACEFeatureEnabled(YTMACEQueueKey)) return;
    if (![renderers isKindOfClass:NSArray.class] || ![actions isKindOfClass:NSArray.class]) return;
    NSMutableSet<NSData *> *tracking = [NSMutableSet set];
    for (id wrapper in (NSArray *)renderers) {
        id item = YTMACEQueueConditionalItem(wrapper);
        NSString *dump = [item description];
        if (![dump containsString:@"QUEUE_PLAY_NEXT"] && ![dump containsString:@"QUEUE_PLAY_LAST"] &&
            ![dump containsString:@"ADD_TO_REMOTE_QUEUE"]) continue;
        id params = nil;
        @try { params = [item valueForKey:@"trackingParams"]; } @catch (__unused NSException *e) {}
        if ([params isKindOfClass:NSData.class] && [params length]) [tracking addObject:params];
    }
    YTMACEDebugLog(@"queue", @"menu queue items=%lu", (unsigned long)tracking.count);
    if (tracking.count == 0) return;
    SEL getHandler = NSSelectorFromString(@"handler");
    SEL setHandler = NSSelectorFromString(@"setHandler:");
    for (id action in (NSArray *)actions) {
        id params = nil;
        @try { params = [action valueForKey:@"trackingParams"]; } @catch (__unused NSException *e) {}
        if (![params isKindOfClass:NSData.class] || ![tracking containsObject:params]) continue;
        if (![action respondsToSelector:getHandler] || ![action respondsToSelector:setHandler]) continue;
        dispatch_block_t original = ((id (*)(id, SEL))objc_msgSend)(action, getHandler);
        dispatch_block_t wrapped = ^{
            YTMACEQueueMenuTapTime = CFAbsoluteTimeGetCurrent();
            YTMACEDebugLog(@"queue", @"queue tap without Local Queue");
            if (original) original();
        };
        ((void (*)(id, SEL, id))objc_msgSend)(action, setHandler, wrapped);
    }
}
