#import "DownloadLog.h"



static const NSUInteger YTMACEDownloadLogLimit = 512 * 1024;

static NSURL *YTMACEDownloadLogURL(void) {
    static NSURL *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSNumber *> *candidates = @[@(NSDocumentDirectory),
                                            @(NSApplicationSupportDirectory),
                                            @(NSCachesDirectory)];
        for (NSNumber *candidate in candidates) {
            NSURL *base = [NSFileManager.defaultManager
                URLsForDirectory:(NSSearchPathDirectory)candidate.unsignedIntegerValue
                       inDomains:NSUserDomainMask].firstObject;
            if (base == nil) continue;
            NSURL *directory = [[base URLByAppendingPathComponent:@"YTMACE" isDirectory:YES]
                URLByAppendingPathComponent:@"Logs" isDirectory:YES];
            NSError *error = nil;
            if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&error]) {
                continue;
            }
            NSURL *probe = [directory URLByAppendingPathComponent:@"downloads.log"];
            if (![NSFileManager.defaultManager fileExistsAtPath:probe.path] &&
                ![[NSData data] writeToURL:probe atomically:YES]) {
                continue;
            }
            cached = probe;
            break;
        }
        if (cached == nil) {
            cached = [NSURL fileURLWithPath:
                [NSTemporaryDirectory() stringByAppendingPathComponent:@"ytmace-downloads.log"]];
        }
        [NSUserDefaults.standardUserDefaults setObject:cached.path
                                                forKey:@"YTMACELogPath"];
    });
    return cached;
}

static dispatch_queue_t YTMACEDownloadLogQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.ytmace.download-log", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString * const YTMACEDebugLogsKey = @"YTMACE.Preference.Developer.DebugLogs";

// -1 until read once; the settings toggle is the only thing that changes it.
static _Atomic int YTMACEDebugLogsState = -1;

BOOL YTMACEDebugLogsEnabled(void) {
    int state = YTMACEDebugLogsState;
    if (state < 0) {
        state = [NSUserDefaults.standardUserDefaults boolForKey:YTMACEDebugLogsKey] ? 1 : 0;
        YTMACEDebugLogsState = state;
    }
    return state == 1;
}

void YTMACESetDebugLogsEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:YTMACEDebugLogsKey];
    YTMACEDebugLogsState = enabled ? 1 : 0;
}

static void YTMACEWriteLogLine(NSString *identifier, NSString *message);

void YTMACEDownloadLog(NSString *identifier, NSString *format, ...) {
    if (format.length == 0) return;
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    YTMACEWriteLogLine(identifier, message);
}

void YTMACEDebugLogWrite(NSString *identifier, NSString *format, ...) {
    if (format.length == 0 || !YTMACEDebugLogsEnabled()) return;
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    YTMACEWriteLogLine(identifier, message);
}

// Lines are collected on the log queue and written in batches about every
// half second, so logging never waits on the disk. A line that repeats the
// last one within a second is counted instead of written again.
static NSMutableData *YTMACELogBuffer;
static BOOL YTMACELogFlushScheduled;
static NSString *YTMACELastLogLine;
static CFAbsoluteTime YTMACELastLogTime;
static NSUInteger YTMACELogRepeats;
static const NSUInteger YTMACELogBufferLimit = 32 * 1024;

static NSString *YTMACELogStamp(CFAbsoluteTime time) {
    static NSDateFormatter *formatter;
    if (formatter == nil) {
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss '+0000'";
    }
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:time]];
}

static void YTMACEBufferLogLine(NSString *line) {
    if (YTMACELogBuffer == nil) YTMACELogBuffer = [NSMutableData data];
    [YTMACELogBuffer appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
}

static void YTMACENoteLogRepeats(void) {
    if (YTMACELogRepeats == 0) return;
    YTMACEBufferLogLine([NSString stringWithFormat:@"%@ [log] last line repeated %lu more times\n",
                         YTMACELogStamp(YTMACELastLogTime), (unsigned long)YTMACELogRepeats]);
    YTMACELogRepeats = 0;
}

// Runs on the log queue.
static void YTMACEFlushLog(void) {
    YTMACELogFlushScheduled = NO;
    YTMACENoteLogRepeats();
    NSData *bytes = YTMACELogBuffer;
    if (bytes.length == 0) return;
    YTMACELogBuffer = nil;
    NSURL *URL = YTMACEDownloadLogURL();
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingToURL:URL error:nil];
    unsigned long long size = 0;
    if (handle == nil ||
        ![handle seekToEndReturningOffset:&size error:nil] ||
        ![handle writeData:bytes error:nil]) {
        [handle closeAndReturnError:nil];
        NSMutableData *data = [([NSData dataWithContentsOfURL:URL] ?: NSData.data) mutableCopy];
        [data appendData:bytes];
        [data writeToURL:URL atomically:YES];
        return;
    }
    [handle closeAndReturnError:nil];
    if (size + bytes.length <= YTMACEDownloadLogLimit) return;
    NSData *data = [NSData dataWithContentsOfURL:URL];
    NSUInteger keep = YTMACEDownloadLogLimit * 3 / 4;
    if (data.length > keep) {
        [[data subdataWithRange:NSMakeRange(data.length - keep, keep)] writeToURL:URL atomically:YES];
    }
}

static void YTMACEWriteLogLine(NSString *identifier, NSString *message) {
    CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
    if (message.length > 4096) message = [message substringToIndex:4096];
    dispatch_async(YTMACEDownloadLogQueue(), ^{
        NSString *body = [NSString stringWithFormat:@"[%@] %@",
                          identifier.length == 0 ? @"download" : identifier, message];
        if (YTMACELastLogLine != nil && [body isEqualToString:YTMACELastLogLine] &&
            time - YTMACELastLogTime < 1.0) {
            YTMACELogRepeats++;
            YTMACELastLogTime = time;
            return;
        }
        YTMACENoteLogRepeats();
        YTMACELastLogLine = body;
        YTMACELastLogTime = time;
        YTMACEBufferLogLine([NSString stringWithFormat:@"%@ %@\n", YTMACELogStamp(time), body]);
        if (YTMACELogBuffer.length >= YTMACELogBufferLimit) {
            YTMACEFlushLog();
        } else if (!YTMACELogFlushScheduled) {
            YTMACELogFlushScheduled = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           YTMACEDownloadLogQueue(), ^{ YTMACEFlushLog(); });
        }
    });
}

NSString *YTMACEDownloadLogContents(void) {
    __block NSString *contents = @"No download activity yet.";
    dispatch_sync(YTMACEDownloadLogQueue(), ^{
        YTMACEFlushLog();
        NSString *value = [NSString stringWithContentsOfURL:YTMACEDownloadLogURL()
            encoding:NSUTF8StringEncoding error:nil];
        if (value.length != 0) contents = value;
    });
    return contents;
}

void YTMACEClearDownloadLog(void) {
    dispatch_sync(YTMACEDownloadLogQueue(), ^{
        YTMACELogBuffer = nil;
        YTMACELogRepeats = 0;
        YTMACELastLogLine = nil;
        [NSFileManager.defaultManager removeItemAtURL:YTMACEDownloadLogURL() error:nil];
    });
}
