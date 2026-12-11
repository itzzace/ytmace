#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <objc/message.h>

// Hide items in the song and album ⋯ menus. Plain items are matched by icon
// type; Music's element items (the button grid, Download, toggles) by their
// template and icon name, so it works in every language.

static NSString *YTMACEMenuKey(NSString *name) {
    return [NSString stringWithFormat:@"YTMACE.Preference.Menu.%@Hidden", name];
}

static NSString *YTMACEMenuIconType(NSString *text) {
    NSRange range = [text rangeOfString:@"icon_type: "];
    if (range.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(range), end = start;
    while (end < text.length) {
        unichar c = [text characterAtIndex:end];
        if (!((c >= 'A' && c <= 'Z') || c == '_' || (c >= '0' && c <= '9'))) break;
        end++;
    }
    return end > start ? [text substringWithRange:NSMakeRange(start, end - start)] : nil;
}

static NSString *YTMACEMusicMenuItemName(id item) {
    NSString *text = nil;
    @try { text = [item description]; } @catch (__unused id e) { return nil; }
    if ([text containsString:@"element_renderer"]) {
        if ([text containsString:@"panel_header.eml"]) return nil;
        if ([text containsString:@"tile_button_carousel.eml"]) return @"TopButtons";
        if ([text containsString:@"/download"] || [text containsString:@"/offline"]) return @"Download";
        if ([text containsString:@"toggleable_list_item.eml"]) return @"HideArtist";
        return nil;
    }
    static NSDictionary<NSString *, NSString *> *icons;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        icons = @{
            @"MIX": @"StartMix",
            @"QUEUE_MUSIC": @"AddToQueue",
            @"QUEUE_PLAY_NEXT": @"PlayNext",
            @"BOOKMARK_BORDER": @"SaveToLibrary",
            @"LIBRARY_ADD": @"SaveToLibrary",
            @"LIBRARY_REMOVE": @"SaveToLibrary",
            @"ADD_TO_PLAYLIST": @"SaveToPlaylist",
            @"SHARE": @"Share",
            @"ALBUM": @"GoToAlbum",
            @"ARTIST": @"GoToArtist",
            @"PIN_OUTLINE": @"SpeedDial",
            @"KEEP": @"SpeedDial",
            @"NOT_INTERESTED": @"NotInterested",
            @"PEOPLE_GROUP": @"Credits",
            @"FLAG": @"Report",
            @"OFFLINE_DOWNLOAD": @"Download",
            @"OFFLINE_ADD": @"Download"
        };
    });
    return icons[YTMACEMenuIconType(text) ?: @""];
}

static id YTMACEFilteredMusicMenuItems(id items) {
    if (![items isKindOfClass:NSArray.class] || [items count] == 0) return items;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[items count]];
    for (id item in (NSArray *)items) {
        NSString *name = YTMACEMusicMenuItemName(item);
        if (name != nil && YTMACEFeatureEnabled(YTMACEMenuKey(name))) continue;
        [kept addObject:item];
    }
    // Never leave a menu empty.
    return kept.count == 0 || kept.count == [items count] ? items : kept;
}

static void YTMACEFilterMenuRenderer(id renderer) {
    SEL getter = NSSelectorFromString(@"itemsArray");
    SEL setter = NSSelectorFromString(@"setItemsArray:");
    if (![renderer respondsToSelector:getter] || ![renderer respondsToSelector:setter]) return;
    id items = ((id (*)(id, SEL))objc_msgSend)(renderer, getter);
    id filtered = YTMACEFilteredMusicMenuItems(items);
    if (filtered != items) {
        ((void (*)(id, SEL, id))objc_msgSend)(renderer, setter, [filtered mutableCopy]);
    }
}

static IMP OriginalShowMusicMenu;
static void YTMACEShowMusicMenu(id self, SEL _cmd, id renderer, id view, id entry, id responder) {
    YTMACEFilterMenuRenderer(renderer);
    ((void (*)(id, SEL, id, id, id, id))OriginalShowMusicMenu)(self, _cmd, renderer, view, entry, responder);
}

static IMP OriginalShowUpdatedMusicMenu;
static void YTMACEShowUpdatedMusicMenu(id self, SEL _cmd, id renderer, id items, id view, id entry, id responder) {
    YTMACEFilterMenuRenderer(renderer);
    ((void (*)(id, SEL, id, id, id, id, id))OriginalShowUpdatedMusicMenu)(
        self, _cmd, renderer, YTMACEFilteredMusicMenuItems(items), view, entry, responder);
}

void YTMACEInstallMusicMenuHooks(void) {
    BOOL show = YTMACEInstallInstanceHook(@"YTMMenuController", @"showMenuWithMenuRenderer:fromView:entry:firstResponder:",
                                          (IMP)YTMACEShowMusicMenu, &OriginalShowMusicMenu);
    BOOL updated = YTMACEInstallInstanceHook(@"YTMMenuController",
        @"showUpdatedMenuWithOriginalMenuRenderer:updatedMenuItems:fromView:entry:firstResponder:",
        (IMP)YTMACEShowUpdatedMusicMenu, &OriginalShowUpdatedMusicMenu);
    YTMACEDownloadLog(@"music", @"menu hooks show=%d updated=%d", show, updated);
}
