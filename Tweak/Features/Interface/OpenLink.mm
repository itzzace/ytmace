// Long-press the search button to open a YouTube link: the copied one, or one
// pasted into a box when the clipboard has none. Videos, playlists and
// channels are sent as YouTube's own commands, so they don't depend on the
// app's URL handler; other links go to it directly.
#import "OpenLink.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const void *YTMACEOpenLinkGestureKey = &YTMACEOpenLinkGestureKey;

static id YTMACEOpenLinkMessage(NSString *className) {
    Class cls = NSClassFromString(className);
    return [cls respondsToSelector:@selector(message)]
        ? ((id (*)(id, SEL))objc_msgSend)(cls, @selector(message)) : nil;
}

static BOOL YTMACEOpenLinkSet(id object, id value, NSString *key) {
    if (object == nil || value == nil) return NO;
    @try {
        [object setValue:value forKey:key];
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL YTMACEOpenLinkIsYouTubeHost(NSString *host) {
    host = host.lowercaseString;
    return [host isEqualToString:@"youtu.be"] || [host isEqualToString:@"youtube.com"] ||
        [host hasSuffix:@".youtube.com"];
}

// "90", "1m30s", "1h2m3s" -> seconds.
static NSInteger YTMACEOpenLinkSeconds(NSString *value) {
    if (value.length == 0) return 0;
    NSScanner *scanner = [NSScanner scannerWithString:value.lowercaseString];
    NSInteger total = 0;
    while (!scanner.isAtEnd) {
        NSInteger number = 0;
        if (![scanner scanInteger:&number]) break;
        NSString *unit = nil;
        [scanner scanCharactersFromSet:[NSCharacterSet characterSetWithCharactersInString:@"hms"] intoString:&unit];
        if ([unit isEqualToString:@"h"]) total += number * 3600;
        else if ([unit isEqualToString:@"m"]) total += number * 60;
        else total += number;
    }
    return MAX(0, total);
}

static NSURL *YTMACEOpenLinkURLInText(NSString *text) {
    if (text.length == 0) return nil;
    NSDataDetector *detector = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil];
    for (NSTextCheckingResult *match in [detector matchesInString:text options:0
                                                            range:NSMakeRange(0, text.length)]) {
        if (YTMACEOpenLinkIsYouTubeHost(match.URL.host)) return match.URL;
    }
    // A bare link without a scheme, like youtu.be/abc.
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL *guess = [NSURL URLWithString:[@"https://" stringByAppendingString:trimmed]];
    return YTMACEOpenLinkIsYouTubeHost(guess.host) ? guess : nil;
}

static id YTMACEOpenLinkCommand(NSURL *URL) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:URL resolvingAgainstBaseURL:NO];
    NSMutableDictionary<NSString *, NSString *> *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) {
        if (item.value != nil) query[item.name] = item.value;
    }
    NSArray<NSString *> *path = [URL.path.pathComponents filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"SELF != '/'"]];
    NSString *videoID = query[@"v"];
    if ([URL.host.lowercaseString isEqualToString:@"youtu.be"] && path.count >= 1) videoID = path[0];
    if (path.count >= 2 && [@[@"shorts", @"live", @"embed", @"v"] containsObject:path[0].lowercaseString]) {
        videoID = path[1];
    }
    id command = YTMACEOpenLinkMessage(@"YTICommand");
    if (command == nil) return nil;
    if (videoID.length == 11) {
        id endpoint = YTMACEOpenLinkMessage(@"YTIWatchEndpoint");
        if (!YTMACEOpenLinkSet(endpoint, videoID, @"videoId")) return nil;
        NSInteger start = YTMACEOpenLinkSeconds(query[@"t"] ?: query[@"start"]);
        if (start > 0) YTMACEOpenLinkSet(endpoint, @(start), @"startTimeSeconds");
        if (query[@"list"].length != 0) YTMACEOpenLinkSet(endpoint, query[@"list"], @"playlistId");
        return YTMACEOpenLinkSet(command, endpoint, @"watchEndpoint") ? command : nil;
    }
    NSString *browseID = nil;
    if (path.count >= 1 && [path[0].lowercaseString isEqualToString:@"playlist"] && query[@"list"].length != 0) {
        browseID = [@"VL" stringByAppendingString:query[@"list"]];
    } else if (path.count >= 2 && [path[0].lowercaseString isEqualToString:@"channel"] && [path[1] hasPrefix:@"UC"]) {
        browseID = path[1];
    }
    if (browseID == nil) return nil;
    id endpoint = YTMACEOpenLinkMessage(@"YTIBrowseEndpoint");
    if (!YTMACEOpenLinkSet(endpoint, browseID, @"browseId")) return nil;
    return YTMACEOpenLinkSet(command, endpoint, @"browseEndpoint") ? command : nil;
}

static UIViewController *YTMACEOpenLinkController(UIView *view) {
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        if ([responder isKindOfClass:UIViewController.class]) return (UIViewController *)responder;
    }
    return view.window.rootViewController;
}

static void YTMACEOpenLinkURL(NSURL *URL, UIView *view) {
    id command = YTMACEOpenLinkCommand(URL);
    Class eventClass = NSClassFromString(@"YTCommandResponderEvent");
    SEL eventSelector = @selector(eventWithCommand:fromView:displayTitle:firstResponder:);
    if (command != nil && [eventClass respondsToSelector:eventSelector]) {
        @try {
            id event = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
                eventClass, eventSelector, command, view, nil, YTMACEOpenLinkController(view));
            if (event != nil) {
                ((void (*)(id, SEL))objc_msgSend)(event, @selector(send));
                YTMACEDebugLog(@"openlink", @"sent command for %@", URL.absoluteString);
                return;
            }
        } @catch (__unused NSException *exception) {
        }
    }
    // Channel handles and anything else: hand the link to the app directly.
    id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
    if ([delegate respondsToSelector:@selector(application:openURL:options:)]) {
        [delegate application:UIApplication.sharedApplication openURL:URL options:@{}];
        YTMACEDebugLog(@"openlink", @"handed %@ to the app", URL.absoluteString);
    }
}

void YTMACEOpenYouTubeLink(NSURL *URL, UIView *view) {
    if (URL != nil) YTMACEOpenLinkURL(URL, view);
}

static void YTMACEOpenLinkAskForLink(UIView *view) {
    UIViewController *controller = YTMACEOpenLinkController(view);
    while (controller.presentedViewController != nil) controller = controller.presentedViewController;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:YTMACELocalized(@"Open Link")
        message:YTMACELocalized(@"Paste a YouTube link.") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"youtube.com/watch?v=…";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak UIView *weakView = view;
    [alert addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Open")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        NSURL *URL = YTMACEOpenLinkURLInText(weakAlert.textFields.firstObject.text);
        if (URL != nil) YTMACEOpenLinkURL(URL, weakView);
    }]];
    [controller presentViewController:alert animated:YES completion:nil];
}

@interface YTMACEOpenLinkTarget : NSObject <UIGestureRecognizerDelegate>
@end

@implementation YTMACEOpenLinkTarget

+ (instancetype)shared {
    static YTMACEOpenLinkTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [YTMACEOpenLinkTarget new]; });
    return target;
}

// Off: the hold never starts, so the button works as it normally does.
- (BOOL)gestureRecognizerShouldBegin:(__unused UIGestureRecognizer *)gesture {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Navigation.HoldSearchOpenLink");
}

- (void)held:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIView *view = gesture.view;
    UIPasteboard *board = UIPasteboard.generalPasteboard;
    NSURL *URL = nil;
    if (board.hasURLs && YTMACEOpenLinkIsYouTubeHost(board.URL.host)) URL = board.URL;
    if (URL == nil && board.hasStrings) URL = YTMACEOpenLinkURLInText(board.string);
    YTMACEDebugLog(@"openlink", @"held search, clipboard link=%@", URL.absoluteString ?: @"none");
    if (URL != nil) {
        [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
        YTMACEOpenLinkURL(URL, view);
    } else {
        YTMACEOpenLinkAskForLink(view);
    }
}

@end

void YTMACEAttachOpenLink(UIView *searchButton) {
    if (![searchButton isKindOfClass:UIView.class]) return;
    if (objc_getAssociatedObject(searchButton, YTMACEOpenLinkGestureKey) != nil) return;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc]
        initWithTarget:YTMACEOpenLinkTarget.shared action:@selector(held:)];
    hold.minimumPressDuration = 0.45;
    hold.delegate = YTMACEOpenLinkTarget.shared;
    [searchButton addGestureRecognizer:hold];
    objc_setAssociatedObject(searchButton, YTMACEOpenLinkGestureKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
