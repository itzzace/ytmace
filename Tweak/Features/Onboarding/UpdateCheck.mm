#import "../../YTMACE.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>

// Update Alerts: once a day, ask GitHub which release is the latest and say so
// when it's newer than this build. github.com/<repo>/releases/latest redirects
// to the newest tag, which avoids the API and its 60 requests an hour limit.

static NSString * const YTMACEUpdateAlertsKey = @"YTMACE.Preference.App.UpdateAlerts";
static NSString * const YTMACEUpdateLastCheckKey = @"YTMACE.State.UpdateLastCheck";
static NSString * const YTMACEUpdateShownVersionKey = @"YTMACE.State.UpdateShownVersion";
static NSString * const YTMACELatestReleaseURL = @"https://github.com/itzzace/ytmace/releases/latest";
static const NSTimeInterval YTMACEUpdateCheckInterval = 24.0 * 60.0 * 60.0;

static BOOL YTMACEUpdateCheckRunning;

static void YTMACEShowUpdateAlert(NSString *latest, NSURL *page, NSInteger attempt) {
    NSString *title = YTMACELocalized(@"Update Available");
    NSString *message = [NSString stringWithFormat:YTMACELocalized(@"YTMACE %@ is out. You have %@."),
                         latest, YTMACEVersion];
    BOOL shown = YTMACEShowYouTubeConfirmation(title, message, YTMACELocalized(@"View"), ^{
        [UIApplication.sharedApplication openURL:page options:@{} completionHandler:nil];
    });
    if (shown) {
        [NSUserDefaults.standardUserDefaults setObject:latest forKey:YTMACEUpdateShownVersionKey];
        YTMACEDebugLog(@"update", @"showed alert for %@", latest);
        return;
    }
    // YouTube's dialog isn't ready yet right after launch; try a few more times.
    if (attempt >= 5) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        YTMACEShowUpdateAlert(latest, page, attempt + 1);
    });
}

static void YTMACECheckForUpdate(void) {
    if (!YTMACEMasterEnabled() || !YTMACEFeatureEnabled(YTMACEUpdateAlertsKey) || YTMACEUpdateCheckRunning) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDate *last = [defaults objectForKey:YTMACEUpdateLastCheckKey];
    if ([last isKindOfClass:NSDate.class] && -last.timeIntervalSinceNow < YTMACEUpdateCheckInterval) return;
    YTMACEUpdateCheckRunning = YES;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:YTMACELatestReleaseURL]];
    request.HTTPMethod = @"HEAD";
    request.timeoutInterval = 15.0;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(__unused NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            YTMACEUpdateCheckRunning = NO;
            // The redirect lands on .../releases/tag/v1.2.3.
            NSURL *page = response.URL;
            NSString *tag = page.lastPathComponent;
            if (error != nil || ![page.path containsString:@"/releases/tag/"] || tag.length == 0) {
                YTMACEDebugLog(@"update", @"check failed: %@", error.localizedDescription ?: page.absoluteString);
                return;
            }
            [defaults setObject:NSDate.date forKey:YTMACEUpdateLastCheckKey];
            NSString *latest = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
            BOOL newer = [latest compare:YTMACEVersion options:NSNumericSearch] == NSOrderedDescending;
            BOOL alreadyShown = [[defaults stringForKey:YTMACEUpdateShownVersionKey] isEqualToString:latest];
            YTMACEDebugLog(@"update", @"latest=%@ current=%@ newer=%d shown=%d", latest, YTMACEVersion, newer, alreadyShown);
            if (newer && !alreadyShown) YTMACEShowUpdateAlert(latest, page, 0);
        });
    }] resume];
}

void YTMACEInstallUpdateCheck(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            // Give the home screen a moment before any alert.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ YTMACECheckForUpdate(); });
        }];
    });
}
