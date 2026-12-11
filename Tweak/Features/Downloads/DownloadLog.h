#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void YTMACEDownloadLog(NSString *identifier,
                                         NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT BOOL YTMACEDebugLogsEnabled(void);
FOUNDATION_EXPORT void YTMACESetDebugLogsEnabled(BOOL enabled);
FOUNDATION_EXPORT void YTMACEDebugLogWrite(NSString *identifier,
                                           NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT NSString *YTMACEDownloadLogContents(void);
FOUNDATION_EXPORT void YTMACEClearDownloadLog(void);

NS_ASSUME_NONNULL_END

// Debug lines cost nothing while debug logging is off: the check comes first,
// so the message and its arguments are never built.
#define YTMACEDebugLog(identifier, ...) \
    do { \
        if (YTMACEDebugLogsEnabled()) YTMACEDebugLogWrite(identifier, __VA_ARGS__); \
    } while (0)
