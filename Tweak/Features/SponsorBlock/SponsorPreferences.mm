#import "SponsorPreferences.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"

NSArray<NSDictionary<NSString *, NSString *> *> *YTMACESponsorCategoryDefinitions(void) {
    static NSArray *definitions;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        definitions = @[
            @{@"id": @"sponsor", @"title": YTMACELocalized(@"Sponsor"), @"color": @"#00D400"},
            @{@"id": @"selfpromo", @"title": YTMACELocalized(@"Self Promotion"), @"color": @"#FFFF00"},
            @{@"id": @"interaction", @"title": YTMACELocalized(@"Interaction Reminder"), @"color": @"#CC00FF"},
            @{@"id": @"intro", @"title": YTMACELocalized(@"Intermission / Intro"), @"color": @"#00FFFF"},
            @{@"id": @"outro", @"title": YTMACELocalized(@"Endcards / Credits"), @"color": @"#0202ED"},
            @{@"id": @"preview", @"title": YTMACELocalized(@"Preview / Recap"), @"color": @"#008FD6"},
            @{@"id": @"music_offtopic", @"title": YTMACELocalized(@"Non-Music Section"), @"color": @"#FF9900"},
            @{@"id": @"filler", @"title": YTMACELocalized(@"Filler"), @"color": @"#7300FF"},
            @{@"id": @"poi_highlight", @"title": YTMACELocalized(@"Highlight"), @"color": @"#FF1684"}
        ];
    });
    return definitions;
}

NSString *YTMACESponsorBehaviorKey(NSString *category) {
    return [@"YTMACE.Preference.SponsorBlock.Behavior."
        stringByAppendingString:category ?: @""];
}

NSString *YTMACESponsorColorKey(NSString *category) {
    return [@"YTMACE.Preference.SponsorBlock.Color."
        stringByAppendingString:category ?: @""];
}

static NSDictionary<NSString *, NSString *> *YTMACESponsorDefinition(NSString *category) {
    for (NSDictionary *definition in YTMACESponsorCategoryDefinitions()) {
        if ([definition[@"id"] isEqualToString:category]) return definition;
    }
    return nil;
}

NSInteger YTMACESponsorCategoryBehavior(NSString *category) {
    id stored = YTMACEPreferenceObject(YTMACESponsorBehaviorKey(category));
    if ([stored respondsToSelector:@selector(integerValue)]) {
        return MAX(0, MIN([stored integerValue], 3));
    }
    if ([category isEqualToString:@"sponsor"]) {
        id legacy = YTMACEPreferenceObject(@"YTMACE.Preference.SponsorBlock.Mode");
        return [legacy respondsToSelector:@selector(integerValue)] &&
            [legacy integerValue] == 1 ? 1 : 0;
    }
    // In Music, skipping the talking and skits in music videos is the point.
    if ([category isEqualToString:@"music_offtopic"]) return 0;
    return 2;
}

NSArray<NSString *> *YTMACESponsorEnabledCategories(void) {
    NSMutableArray *categories = [NSMutableArray array];
    for (NSDictionary *definition in YTMACESponsorCategoryDefinitions()) {
        NSString *category = definition[@"id"];
        if (YTMACESponsorCategoryBehavior(category) != 2) {
            [categories addObject:category];
        }
    }
    return categories;
}

static UIColor *YTMACEColorFromHex(NSString *hex) {
    NSString *value = [[hex ?: @"" stringByReplacingOccurrencesOfString:@"#"
                                                              withString:@""] uppercaseString];
    if (value.length != 6) return UIColor.systemGreenColor;
    unsigned int rgb = 0;
    [[NSScanner scannerWithString:value] scanHexInt:&rgb];
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

UIColor *YTMACESponsorCategoryColor(NSString *category) {
    NSDictionary *definition = YTMACESponsorDefinition(category);
    NSString *stored = YTMACEPreferenceObject(YTMACESponsorColorKey(category));
    NSString *hex = [stored isKindOfClass:NSString.class] && stored.length != 0
        ? stored : definition[@"color"];
    return YTMACEColorFromHex(hex);
}

NSInteger YTMACESponsorNotificationMode(void) {
    id stored = YTMACEPreferenceObject(@"YTMACE.Preference.SponsorBlock.NotificationMode");
    return [stored respondsToSelector:@selector(integerValue)]
        ? MAX(0, MIN([stored integerValue], 2)) : 0;
}

static NSTimeInterval YTMACESponsorDuration(NSString *key) {
    id stored = YTMACEPreferenceObject(key);
    double value = [stored respondsToSelector:@selector(doubleValue)]
        ? [stored doubleValue] : 4.0;
    return MAX(1.0, MIN(value, 10.0));
}

NSTimeInterval YTMACESponsorSkipAlertDuration(void) {
    return YTMACESponsorDuration(@"YTMACE.Preference.SponsorBlock.SkipAlertSeconds");
}

NSTimeInterval YTMACESponsorUnskipAlertDuration(void) {
    return YTMACESponsorDuration(@"YTMACE.Preference.SponsorBlock.UnskipAlertSeconds");
}

NSTimeInterval YTMACESponsorMinimumSegmentLength(void) {
    id stored = YTMACEPreferenceObject(@"YTMACE.Preference.SponsorBlock.MinimumSeconds");
    double value = [stored respondsToSelector:@selector(doubleValue)]
        ? [stored doubleValue] : 0.0;
    return MAX(0.0, MIN(value, 20.0));
}
