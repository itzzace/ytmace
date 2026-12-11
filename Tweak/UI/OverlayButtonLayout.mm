#import "OverlayButtonLayout.h"
#import "../Runtime/Preferences.h"

NSString *const YTMACEOverlayZoneTop = @"top";
NSString *const YTMACEOverlayZoneBelow = @"below";
NSString *const YTMACEOverlayZoneBottom = @"bottom";
NSString *const YTMACEOverlayZoneFullscreen = @"fullscreen";
NSString *const YTMACEOverlayZoneLeft = @"left";
NSString *const YTMACEOverlayZoneMenu = @"menu";

static NSString *const YTMACEOverlayLayoutKey = @"YTMACE.Preference.Player.ButtonLayout";
static NSString *const YTMACEDownloadPlacementKey = @"YTMACE.Preference.Downloads.Placement";

NSArray<NSDictionary *> *YTMACEOverlayButtonCatalog(void) {
    return @[
        @{@"id": @"loop", @"title": @"Loop", @"symbol": @"repeat", @"key": YTMACELoopKey},
        @{@"id": @"quality", @"title": @"Quality", @"symbol": @"slider.horizontal.3", @"text": @"720p",
          @"key": @"YTMACE.Preference.Player.QualityButton"},
        @{@"id": @"speed", @"title": @"Speed", @"symbol": @"speedometer", @"key": YTMACESpeedKey},
        @{@"id": @"sponsorblock", @"title": @"SponsorBlock", @"symbol": @"shield.lefthalf.filled",
          @"key": @"YTMACE.Preference.SponsorBlock.OverlayButton"},
        @{@"id": @"sleeptimer", @"title": @"Sleep Timer", @"symbol": @"moon.zzz", @"key": YTMACESleepTimerKey},
        @{@"id": @"pip", @"title": @"Picture in Picture", @"symbol": @"pip", @"key": YTMACEPiPKey},
        @{@"id": @"transcript", @"title": @"Transcript", @"symbol": @"doc.plaintext",
          @"key": @"YTMACE.Preference.Playback.Transcript"},
        @{@"id": @"downloads", @"title": @"Download", @"symbol": @"arrow.down.circle"}
    ];
}

NSArray<NSString *> *YTMACEOverlayZones(void) {
    return @[YTMACEOverlayZoneTop, YTMACEOverlayZoneBelow, YTMACEOverlayZoneBottom, YTMACEOverlayZoneFullscreen,
             YTMACEOverlayZoneLeft, YTMACEOverlayZoneMenu];
}

// Saved layout with every catalog button in exactly one zone; new or
// unknown buttons go in the row under YouTube's, like before.
static NSDictionary<NSString *, NSArray<NSString *> *> *YTMACEOverlayLayout(void) {
    static NSDictionary *cachedStored;
    static NSDictionary *cachedLayout;
    id stored = YTMACEPreferenceObject(YTMACEOverlayLayoutKey);
    if (![stored isKindOfClass:NSDictionary.class]) stored = @{};
    if (cachedLayout != nil && [cachedStored isEqualToDictionary:stored]) return cachedLayout;

    NSMutableSet<NSString *> *known = [NSMutableSet set];
    for (NSDictionary *button in YTMACEOverlayButtonCatalog()) [known addObject:button[@"id"]];
    NSMutableSet<NSString *> *placed = [NSMutableSet set];
    NSMutableDictionary *layout = [NSMutableDictionary dictionary];
    for (NSString *zone in YTMACEOverlayZones()) {
        NSMutableArray *ids = [NSMutableArray array];
        id list = stored[zone];
        for (id identifier in [list isKindOfClass:NSArray.class] ? list : @[]) {
            if (![identifier isKindOfClass:NSString.class] || ![known containsObject:identifier] ||
                [placed containsObject:identifier]) continue;
            [ids addObject:identifier];
            [placed addObject:identifier];
        }
        layout[zone] = ids;
    }
    for (NSDictionary *button in YTMACEOverlayButtonCatalog()) {
        if (![placed containsObject:button[@"id"]]) [layout[YTMACEOverlayZoneBelow] addObject:button[@"id"]];
    }
    cachedStored = [stored copy];
    cachedLayout = [layout copy];
    return cachedLayout;
}

NSString *YTMACEOverlayButtonZone(NSString *identifier) {
    NSDictionary *layout = YTMACEOverlayLayout();
    for (NSString *zone in YTMACEOverlayZones()) {
        if ([layout[zone] containsObject:identifier]) return zone;
    }
    return YTMACEOverlayZoneBelow;
}

NSArray<NSString *> *YTMACEOverlayZoneOrder(NSString *zone) {
    return YTMACEOverlayLayout()[zone] ?: @[];
}

void YTMACESetOverlayLayout(NSDictionary<NSString *, NSArray<NSString *> *> *layout) {
    YTMACESetPreferenceObject(YTMACEOverlayLayoutKey, layout.count != 0 ? layout : nil);
}

static NSString *YTMACEOverlayButtonKey(NSString *identifier) {
    for (NSDictionary *button in YTMACEOverlayButtonCatalog()) {
        if ([button[@"id"] isEqualToString:identifier]) return button[@"key"];
    }
    return nil;
}

// The download button's placement also covers YouTube's own download button.
BOOL YTMACEOverlayButtonEnabled(NSString *identifier) {
    if ([identifier isEqualToString:@"downloads"]) {
        const NSInteger placement = YTMACEDownloadPlacement();
        return placement == 1 || placement == 3;
    }
    NSString *key = YTMACEOverlayButtonKey(identifier);
    return key != nil && [NSUserDefaults.standardUserDefaults boolForKey:key];
}

void YTMACESetOverlayButtonEnabled(NSString *identifier, BOOL enabled) {
    if (YTMACEOverlayButtonEnabled(identifier) == enabled) return;
    if ([identifier isEqualToString:@"downloads"]) {
        // hiding our button keeps downloads on through YouTube's button
        const NSInteger placement = YTMACEDownloadPlacement();
        YTMACESetPreferenceObject(YTMACEDownloadPlacementKey,
                                  @(enabled ? (placement == 2 ? 3 : 1) : 2));
        return;
    }
    NSString *key = YTMACEOverlayButtonKey(identifier);
    if (key != nil) YTMACESetPreference(key, enabled);
}

static NSString *const YTMACENativeTopOrderKey = @"YTMACE.Preference.Player.TopOrder";

NSArray<NSString *> *YTMACENativeTopDefaultOrder(void) {
    return @[@"autoplay", @"cast", @"captions", @"gear"];
}

NSDictionary<NSString *, NSString *> *YTMACENativeTopIdentifiers(void) {
    return @{@"autoplay": @"id.autoplay.toggle.button", @"cast": @"id.mdx.playbackroute.button",
             @"captions": @"id.player.watch.captions.button", @"gear": @"id.player.overflow.button"};
}

NSArray<NSString *> *YTMACENativeTopOrder(void) {
    NSMutableArray *order = [NSMutableArray array];
    id stored = YTMACEPreferenceObject(YTMACENativeTopOrderKey);
    for (id name in [stored isKindOfClass:NSArray.class] ? stored : @[]) {
        if ([YTMACENativeTopDefaultOrder() containsObject:name] && ![order containsObject:name]) [order addObject:name];
    }
    for (NSString *name in YTMACENativeTopDefaultOrder()) {
        if (![order containsObject:name]) [order addObject:name];
    }
    return order;
}

NSArray<NSString *> *YTMACETopRowOrder(void) {
    NSMutableArray *order = [NSMutableArray array];
    id stored = YTMACEPreferenceObject(YTMACENativeTopOrderKey);
    for (id name in [stored isKindOfClass:NSArray.class] ? stored : @[]) {
        if ([name isKindOfClass:NSString.class] && ![order containsObject:name]) [order addObject:name];
    }
    return order;
}

void YTMACESetNativeTopOrder(NSArray<NSString *> *order) {
    const BOOL standard = order == nil || [order isEqualToArray:YTMACENativeTopDefaultOrder()];
    YTMACESetPreferenceObject(YTMACENativeTopOrderKey, standard ? nil : [order copy]);
}
