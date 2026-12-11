#import "DeArrow.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <stdatomic.h>

NSString * const YTMACEDeArrowThumbModeKey = @"YTMACE.Preference.DeArrow.ThumbnailMode";
NSString * const YTMACEDeArrowTitlesKey = @"YTMACE.Preference.DeArrow.Titles";

static NSString * const YTMACEBrandingStoreKey = @"YTMACE.Preference.DeArrow.Branding";

static const NSUInteger YTMACEStoreLimit = 800;
static const NSUInteger YTMACEMaxConcurrent = 4;
static const NSUInteger YTMACERequestsPerMinute = 90;
static const NSUInteger YTMACEPendingLimit = 300;
static const NSUInteger YTMACEAncestorDepth = 12;
static const NSUInteger YTMACECellTextDepth = 10;
static const NSUInteger YTMACEMaxCellText = 10;
static const NSTimeInterval YTMACENegativeTTL = 7 * 24 * 60 * 60;
static const NSInteger YTMACEStoreVersion = 2;

static IMP OriginalDownloadImage;
static IMP OriginalCachedImage;
static IMP OriginalApplyProperties;

static const void *YTMACENodeVideoIDKey = &YTMACENodeVideoIDKey;
static const void *YTMACECellVideoIDKey = &YTMACECellVideoIDKey;

static os_unfair_lock YTMACELock = OS_UNFAIR_LOCK_INIT;
static NSUInteger YTMACEActiveRequests;
static NSUInteger YTMACEWindowCount;
static NSTimeInterval YTMACEWindowStart;
static NSMutableSet<NSString *> *YTMACEInFlight;
static NSMutableSet<NSString *> *YTMACEThumbInFlight;
static NSMutableArray<NSString *> *YTMACEPendingIDs;
static NSMapTable *YTMACEPendingNodes;
static NSMapTable *YTMACEPendingCells;
static NSMutableDictionary<NSString *, NSDictionary *> *YTMACEStore;
static NSCache<NSString *, UIImage *> *YTMACEImageCache;

static atomic_int YTMACEModeCache = -1;
static atomic_int YTMACETitlesCache = -1;

static void YTMACEPumpQueue(void);
static void YTMACEApplyTitleToCell(id root, NSString *videoID);

static NSInteger YTMACEThumbMode(void) {
    int cached = atomic_load(&YTMACEModeCache);
    if (cached >= 0) return cached;
    id stored = YTMACEPreferenceObject(YTMACEDeArrowThumbModeKey);
    NSInteger mode = [stored respondsToSelector:@selector(integerValue)]
        ? MAX(0, MIN([stored integerValue], 1)) : 0;
    atomic_store(&YTMACEModeCache, (int)mode);
    return mode;
}

static BOOL YTMACEReplacingTitles(void) {
    int cached = atomic_load(&YTMACETitlesCache);
    if (cached >= 0) return cached != 0;
    BOOL enabled = YTMACEFeatureEnabled(YTMACEDeArrowTitlesKey);
    atomic_store(&YTMACETitlesCache, enabled ? 1 : 0);
    return enabled;
}

static BOOL YTMACEReplacingThumbs(void) {
    return YTMACEThumbMode() > 0;
}

static BOOL YTMACEAnyFeatureOn(void) {
    return YTMACEReplacingThumbs() || YTMACEReplacingTitles();
}

static id YTMACESend(id object, SEL selector) {
    if (object == nil || selector == NULL) return nil;
    @try {
        if (![object respondsToSelector:selector]) return nil;
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static id YTMACESupernode(id node) {
    return YTMACESend(node, @selector(supernode));
}

static NSArray *YTMACESubnodes(id node) {
    id value = YTMACESend(node, @selector(subnodes));
    return [value isKindOfClass:NSArray.class] ? value : nil;
}

static NSString *YTMACENodeText(id node) {
    id value = YTMACESend(node, @selector(attributedText));
    if ([value isKindOfClass:NSAttributedString.class]) {
        return ((NSAttributedString *)value).string;
    }
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static id YTMACECellRoot(id node) {
    static Class cellClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cellClass = NSClassFromString(@"ELMCellNode");
    });
    if (cellClass == Nil) return nil;
    id current = node;
    for (NSUInteger level = 0; level < YTMACEAncestorDepth; level++) {
        if ([current isKindOfClass:cellClass]) return current;
        current = YTMACESupernode(current);
        if (current == nil) break;
    }
    return nil;
}

static NSString *YTMACEVideoIDFromURL(NSString *absolute) {
    if (absolute.length == 0) return nil;
    if ([absolute rangeOfString:@"/vi"].location == NSNotFound) return nil;
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"/(?:vi|vi_webp)/([A-Za-z0-9_-]{11})/" options:0 error:nil];
    });
    NSTextCheckingResult *match =
        [expression firstMatchInString:absolute options:0
                                 range:NSMakeRange(0, absolute.length)];
    if (match.numberOfRanges < 2) return nil;
    return [absolute substringWithRange:[match rangeAtIndex:1]];
}

static NSString *YTMACEURLString(id value) {
    if ([value isKindOfClass:NSURL.class]) return ((NSURL *)value).absoluteString;
    if ([value isKindOfClass:NSString.class]) return (NSString *)value;
    id resolved = YTMACESend(value, @selector(absoluteString));
    return [resolved isKindOfClass:NSString.class] ? resolved : nil;
}

static void YTMACELoadStore(void) {
    if (YTMACEStore != nil) return;
    NSDictionary *stored =
        [NSUserDefaults.standardUserDefaults dictionaryForKey:YTMACEBrandingStoreKey];
    YTMACEStore = [stored isKindOfClass:NSDictionary.class]
        ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    YTMACEImageCache = [NSCache new];
    YTMACEImageCache.countLimit = 160;
    YTMACEInFlight = [NSMutableSet set];
    YTMACEThumbInFlight = [NSMutableSet set];
    YTMACEPendingIDs = [NSMutableArray array];
    YTMACEPendingNodes = [NSMapTable strongToWeakObjectsMapTable];
    YTMACEPendingCells = [NSMapTable strongToWeakObjectsMapTable];
}

static void YTMACEEvictLocked(void) {
    if (YTMACEStore.count <= YTMACEStoreLimit) return;
    NSArray<NSString *> *ordered = [YTMACEStore.allKeys sortedArrayUsingComparator:
        ^NSComparisonResult(NSString *left, NSString *right) {
            double a = [YTMACEStore[left][@"a"] doubleValue];
            double b = [YTMACEStore[right][@"a"] doubleValue];
            if (a < b) return NSOrderedAscending;
            if (a > b) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    NSUInteger drop = YTMACEStore.count - (YTMACEStoreLimit * 3 / 4);
    if (drop > ordered.count) drop = ordered.count;
    for (NSUInteger index = 0; index < drop; index++) {
        [YTMACEStore removeObjectForKey:ordered[index]];
    }
}

static void YTMACEPersistStore(void) {
    os_unfair_lock_lock(&YTMACELock);
    YTMACEEvictLocked();
    NSDictionary *snapshot = [YTMACEStore copy];
    os_unfair_lock_unlock(&YTMACELock);
    if (snapshot != nil) {
        [NSUserDefaults.standardUserDefaults setObject:snapshot
                                                forKey:YTMACEBrandingStoreKey];
    }
}

static NSDictionary *YTMACEFreshEntryLocked(NSString *videoID) {
    NSDictionary *entry = YTMACEStore[videoID];
    if (entry == nil) return nil;
    if ([entry[@"v"] integerValue] < YTMACEStoreVersion) {
        [YTMACEStore removeObjectForKey:videoID];
        return nil;
    }
    if (entry[@"t"] != nil || entry[@"ti"] != nil) return entry;
    double added = [entry[@"a"] doubleValue];
    if (NSDate.date.timeIntervalSince1970 - added > YTMACENegativeTTL) {
        [YTMACEStore removeObjectForKey:videoID];
        return nil;
    }
    return entry;
}

static void YTMACEStoreBranding(NSString *videoID, NSNumber *timestamp,
                                NSString *title) {
    if (videoID.length == 0) return;
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"a"] = @(NSDate.date.timeIntervalSince1970);
    entry[@"v"] = @(YTMACEStoreVersion);
    if (timestamp != nil) entry[@"t"] = timestamp;
    if (title.length != 0) entry[@"ti"] = title;
    if (timestamp == nil && title.length == 0) entry[@"n"] = @YES;
    os_unfair_lock_lock(&YTMACELock);
    YTMACEStore[videoID] = entry;
    [YTMACEInFlight removeObject:videoID];
    if (YTMACEActiveRequests > 0) YTMACEActiveRequests--;
    os_unfair_lock_unlock(&YTMACELock);
    YTMACEPersistStore();
    YTMACEPumpQueue();
}

static NSString *YTMACEStoredTitle(NSString *videoID) {
    if (videoID.length == 0) return nil;
    os_unfair_lock_lock(&YTMACELock);
    id title = YTMACEStore[videoID][@"ti"];
    os_unfair_lock_unlock(&YTMACELock);
    return [title isKindOfClass:NSString.class] ? title : nil;
}

static void YTMACEApplyImage(id node, NSString *videoID, UIImage *image) {
    if (node == nil || image == nil) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        id current = objc_getAssociatedObject(node, YTMACENodeVideoIDKey);
        if (![current isEqual:videoID]) return;
        SEL setter = NSSelectorFromString(@"setImage:");
        if (![node respondsToSelector:setter]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(node, setter, image);
        } @catch (__unused NSException *exception) {
        }
    });
}

static void YTMACEFetchThumbnail(NSString *videoID, double timestamp, id node) {
    if (!YTMACEReplacingThumbs()) return;
    os_unfair_lock_lock(&YTMACELock);
    BOOL busy = [YTMACEThumbInFlight containsObject:videoID];
    if (!busy) [YTMACEThumbInFlight addObject:videoID];
    os_unfair_lock_unlock(&YTMACELock);
    if (busy) return;

    NSString *address = [NSString stringWithFormat:
        @"https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=%@&time=%.3f",
        videoID, timestamp];
    NSURL *URL = [NSURL URLWithString:address];
    if (URL == nil) {
        os_unfair_lock_lock(&YTMACELock);
        [YTMACEThumbInFlight removeObject:videoID];
        os_unfair_lock_unlock(&YTMACELock);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval = 20.0;
    __weak id weakNode = node;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        os_unfair_lock_lock(&YTMACELock);
        [YTMACEThumbInFlight removeObject:videoID];
        os_unfair_lock_unlock(&YTMACELock);
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
            ? (NSHTTPURLResponse *)response : nil;
        UIImage *decoded = (error == nil && http.statusCode == 200 && data.length != 0)
            ? [UIImage imageWithData:data] : nil;
        if (decoded == nil) return;
        os_unfair_lock_lock(&YTMACELock);
        [YTMACEImageCache setObject:decoded forKey:videoID];
        os_unfair_lock_unlock(&YTMACELock);
        YTMACEApplyImage(weakNode, videoID, decoded);
    }] resume];
}

static void YTMACECollectTextNodes(id node, NSUInteger depth, NSMutableArray *out) {
    if (node == nil || depth > YTMACECellTextDepth ||
        out.count >= YTMACEMaxCellText) {
        return;
    }
    static Class textClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        textClass = NSClassFromString(@"ELMTextNode");
    });
    if (textClass != Nil && [node isKindOfClass:textClass]) {
        if (YTMACENodeText(node).length != 0) [out addObject:node];
    }
    for (id child in YTMACESubnodes(node)) {
        YTMACECollectTextNodes(child, depth + 1, out);
    }
}

static BOOL YTMACELooksLikeDuration(NSString *text) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"^\\d{1,2}:\\d{2}(:\\d{2})?$" options:0 error:nil];
    });
    return [expression numberOfMatchesInString:text options:0
                                         range:NSMakeRange(0, text.length)] != 0;
}

static void YTMACEWriteTitle(id textNode, NSString *title) {
    void (^work)(void) = ^{
        id current = YTMACESend(textNode, @selector(attributedText));
        if (![current isKindOfClass:NSAttributedString.class]) return;
        NSAttributedString *existing = current;
        if ([existing.string isEqualToString:title]) return;
        NSDictionary *attributes = existing.length != 0
            ? [existing attributesAtIndex:0 effectiveRange:NULL] : nil;
        NSAttributedString *replacement =
            [[NSAttributedString alloc] initWithString:title attributes:attributes];
        SEL setter = NSSelectorFromString(@"setAttributedText:");
        if (![textNode respondsToSelector:setter]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(textNode, setter, replacement);
        } @catch (__unused NSException *exception) {
        }
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

static void YTMACEApplyTitleToCell(id root, NSString *videoID) {
    if (root == nil || videoID.length == 0 || !YTMACEReplacingTitles()) return;

    NSString *title = YTMACEStoredTitle(videoID);
    if (title.length == 0) {
        os_unfair_lock_lock(&YTMACELock);
        [YTMACEPendingCells setObject:root forKey:videoID];
        os_unfair_lock_unlock(&YTMACELock);
        return;
    }

    NSMutableArray *nodes = [NSMutableArray array];
    YTMACECollectTextNodes(root, 0, nodes);
    if (nodes.count < 2) return;
    id candidate = nodes[nodes.count - 2];
    NSString *text = YTMACENodeText(candidate);
    if ([text isEqualToString:title]) return;
    if (YTMACELooksLikeDuration(text)) return;
    YTMACEWriteTitle(candidate, title);
}

static void YTMACEApplyPendingTitle(NSString *videoID) {
    if (videoID.length == 0 || !YTMACEReplacingTitles()) return;
    os_unfair_lock_lock(&YTMACELock);
    id root = [YTMACEPendingCells objectForKey:videoID];
    os_unfair_lock_unlock(&YTMACELock);
    if (root != nil) YTMACEApplyTitleToCell(root, videoID);
}

static BOOL YTMACEClaimSlotLocked(void) {
    if (YTMACEActiveRequests >= YTMACEMaxConcurrent) return NO;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (now - YTMACEWindowStart >= 60.0) {
        YTMACEWindowStart = now;
        YTMACEWindowCount = 0;
    }
    if (YTMACEWindowCount >= YTMACERequestsPerMinute) return NO;
    YTMACEWindowCount++;
    YTMACEActiveRequests++;
    return YES;
}

static void YTMACEFetchBranding(NSString *videoID, id node) {
    NSString *address = [NSString stringWithFormat:
        @"https://sponsor.ajay.app/api/branding?videoID=%@", videoID];
    NSURL *URL = [NSURL URLWithString:address];
    if (URL == nil) return;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval = 15.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __weak id weakNode = node;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
            ? (NSHTTPURLResponse *)response : nil;
        if (error != nil) {
            os_unfair_lock_lock(&YTMACELock);
            [YTMACEInFlight removeObject:videoID];
            if (YTMACEActiveRequests > 0) YTMACEActiveRequests--;
            os_unfair_lock_unlock(&YTMACELock);
            YTMACEPumpQueue();
            return;
        }
        id json = (http.statusCode == 200 && data.length != 0)
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) {
            YTMACEStoreBranding(videoID, nil, nil);
            return;
        }
        NSDictionary *payload = json;
        NSArray *titles = [payload[@"titles"] isKindOfClass:NSArray.class]
            ? payload[@"titles"] : @[];
        NSArray *thumbnails = [payload[@"thumbnails"] isKindOfClass:NSArray.class]
            ? payload[@"thumbnails"] : @[];

        NSString *useTitle = nil;
        NSDictionary *bestTitle = titles.firstObject;
        if ([bestTitle isKindOfClass:NSDictionary.class]) {
            BOOL trusted = [bestTitle[@"locked"] boolValue] ||
                [bestTitle[@"votes"] integerValue] >= 0;
            id text = bestTitle[@"title"];
            if (trusted && ![bestTitle[@"original"] boolValue] &&
                [text isKindOfClass:NSString.class]) {
                NSString *cleaned = [(NSString *)text
                    stringByReplacingOccurrencesOfString:@">" withString:@""];
                cleaned = [cleaned stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (cleaned.length != 0) useTitle = cleaned;
            }
        }

        NSNumber *useTimestamp = nil;
        NSDictionary *bestThumb = thumbnails.firstObject;
        if ([bestThumb isKindOfClass:NSDictionary.class]) {
            BOOL trusted = [bestThumb[@"locked"] boolValue] ||
                [bestThumb[@"votes"] integerValue] >= 0;
            id timestamp = bestThumb[@"timestamp"];
            if (trusted && ![bestThumb[@"original"] boolValue] &&
                [timestamp isKindOfClass:NSNumber.class]) {
                useTimestamp = timestamp;
            }
        }

        YTMACEStoreBranding(videoID, useTimestamp, useTitle);
        if (useTitle.length != 0) YTMACEApplyPendingTitle(videoID);
        if (useTimestamp != nil) {
            YTMACEFetchThumbnail(videoID, useTimestamp.doubleValue, weakNode);
        }
    }] resume];
}

static void YTMACEPumpQueue(void) {
    while (YES) {
        NSString *videoID = nil;
        id node = nil;
        os_unfair_lock_lock(&YTMACELock);
        while (YTMACEPendingIDs.count != 0 && videoID == nil) {
            NSString *candidate = YTMACEPendingIDs.firstObject;
            [YTMACEPendingIDs removeObjectAtIndex:0];
            if (YTMACEFreshEntryLocked(candidate) != nil ||
                [YTMACEInFlight containsObject:candidate]) {
                [YTMACEPendingNodes removeObjectForKey:candidate];
                continue;
            }
            if (!YTMACEClaimSlotLocked()) {
                [YTMACEPendingIDs insertObject:candidate atIndex:0];
                break;
            }
            [YTMACEInFlight addObject:candidate];
            node = [YTMACEPendingNodes objectForKey:candidate];
            [YTMACEPendingNodes removeObjectForKey:candidate];
            videoID = candidate;
        }
        os_unfair_lock_unlock(&YTMACELock);
        if (videoID == nil) return;
        YTMACEFetchBranding(videoID, node);
    }
}

static void YTMACEEnqueueLookup(NSString *videoID, id node) {
    os_unfair_lock_lock(&YTMACELock);
    BOOL known = YTMACEFreshEntryLocked(videoID) != nil ||
        [YTMACEInFlight containsObject:videoID] ||
        [YTMACEPendingIDs containsObject:videoID];
    if (!known) {
        if (YTMACEPendingIDs.count >= YTMACEPendingLimit) {
            [YTMACEPendingIDs removeObjectAtIndex:0];
        }
        [YTMACEPendingIDs addObject:videoID];
        if (node != nil) [YTMACEPendingNodes setObject:node forKey:videoID];
    }
    os_unfair_lock_unlock(&YTMACELock);
    if (!known) YTMACEPumpQueue();
}

static void YTMACEConsiderVideo(id node, NSString *videoID) {
    BOOL replacing = YTMACEReplacingThumbs();
    os_unfair_lock_lock(&YTMACELock);
    YTMACELoadStore();
    UIImage *ready = replacing ? [YTMACEImageCache objectForKey:videoID] : nil;
    NSDictionary *known = YTMACEFreshEntryLocked(videoID);
    os_unfair_lock_unlock(&YTMACELock);

    if (ready != nil) {
        YTMACEApplyImage(node, videoID, ready);
        return;
    }
    if (known != nil) {
        NSNumber *timestamp = known[@"t"];
        if (replacing && [timestamp isKindOfClass:NSNumber.class]) {
            YTMACEFetchThumbnail(videoID, timestamp.doubleValue, node);
        }
        return;
    }
    YTMACEEnqueueLookup(videoID, node);
}

static void YTMACENoteImage(id receiver, id URL) {
    NSString *videoID = YTMACEVideoIDFromURL(YTMACEURLString(URL));
    if (videoID.length == 0) return;

    objc_setAssociatedObject(receiver, YTMACENodeVideoIDKey, videoID,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    id root = YTMACECellRoot(receiver);
    if (root != nil) {
        objc_setAssociatedObject(root, YTMACECellVideoIDKey, videoID,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    YTMACEConsiderVideo(receiver, videoID);
    if (root != nil) YTMACEApplyTitleToCell(root, videoID);
}

static id YTMACEDownloadImage(id receiver, SEL selector, id URL, BOOL shouldRetry,
                              id callbackQueue, id progress, id completion) {
    if (YTMACEAnyFeatureOn()) YTMACENoteImage(receiver, URL);
    if (OriginalDownloadImage == NULL) return nil;
    return ((id (*)(id, SEL, id, BOOL, id, id, id))OriginalDownloadImage)(
        receiver, selector, URL, shouldRetry, callbackQueue, progress, completion);
}

static void YTMACECachedImage(id receiver, SEL selector, id URL,
                              id callbackQueue, id completion) {
    if (YTMACEAnyFeatureOn()) YTMACENoteImage(receiver, URL);
    if (OriginalCachedImage == NULL) return;
    ((void (*)(id, SEL, id, id, id))OriginalCachedImage)(
        receiver, selector, URL, callbackQueue, completion);
}

static void YTMACEApplyProperties(id receiver, SEL selector) {
    if (OriginalApplyProperties != NULL) {
        ((void (*)(id, SEL))OriginalApplyProperties)(receiver, selector);
    }
    if (!YTMACEReplacingTitles()) return;
    id root = YTMACECellRoot(receiver);
    if (root == nil) return;
    id stored = objc_getAssociatedObject(root, YTMACECellVideoIDKey);
    if (![stored isKindOfClass:NSString.class]) return;
    if (YTMACEStoredTitle(stored).length == 0) return;
    YTMACEApplyTitleToCell(root, stored);
}

void YTMACEDeArrowClearCache(void) {
    os_unfair_lock_lock(&YTMACELock);
    [YTMACEStore removeAllObjects];
    [YTMACEImageCache removeAllObjects];
    [YTMACEPendingIDs removeAllObjects];
    [YTMACEPendingCells removeAllObjects];
    os_unfair_lock_unlock(&YTMACELock);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:YTMACEBrandingStoreKey];
}

void YTMACEInstallDeArrow(void) {
    os_unfair_lock_lock(&YTMACELock);
    YTMACELoadStore();
    os_unfair_lock_unlock(&YTMACELock);

    YTMACEInstallInstanceHook(@"ELMImageNode",
        @"downloadImageWithURL:shouldRetry:callbackQueue:downloadProgress:completion:",
        (IMP)YTMACEDownloadImage, &OriginalDownloadImage);
    YTMACEInstallInstanceHook(@"ELMImageNode",
        @"cachedImageWithURL:callbackQueue:completion:",
        (IMP)YTMACECachedImage, &OriginalCachedImage);
    YTMACEInstallInstanceHook(@"ELMTextNode",
        @"controllerDidApplyProperties", (IMP)YTMACEApplyProperties,
        &OriginalApplyProperties);

    [NSNotificationCenter.defaultCenter
        addObserverForName:YTMACEPreferencesDidChangeNotification
                    object:nil queue:nil
                usingBlock:^(__unused NSNotification *note) {
        atomic_store(&YTMACEModeCache, -1);
        atomic_store(&YTMACETitlesCache, -1);
    }];
}
