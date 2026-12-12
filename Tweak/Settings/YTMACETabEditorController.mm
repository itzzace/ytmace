#import "YTMACETabEditorController.h"
#import "../UI/Notice.h"
#import "YTMACERootOptionsController.h"
#import "YTMACESettingsPages.h"
#import "../YTMACE.h"
#import "../Runtime/Preferences.h"
#import "../Runtime/Localization.h"
#import "../UI/Assets.h"
#import "DuoKit.h"

#import <objc/runtime.h>

static const void *YTMACETabSwitchKey = &YTMACETabSwitchKey;

static UIImage *YTMACETabEditorIcon(NSString *token, NSString *fallback) {
    if ([token isEqualToString:@"shorts"]) {
        return [YTMACEShortsImage(NO)
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    NSDictionary *assets = @{
        @"music": @"yt_outline_music_24pt_3x_Normal",
        @"live": @"live_24pt_3x_Normal",
        @"gaming": @"gaming_24pt_3x_Normal",
        @"news": @"news_24pt_3x_Normal",
        @"sports": @"G_sport",
        @"learning": @"G_Learning",
        @"fashion": @"fashion_24pt_3x_Normal",
        @"playlists": @"playlist",
        @"history": @"history",
        @"notifications": @"ic_notifications_none_3x_Normal",
        @"watchlater": @"clock_24pt_3x_Normal"
    };
    return YTMACEAssetImage(assets[token], fallback);
}

@interface YTMACETabEditorController ()
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *activeTabs;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *inactiveTabs;
@end

static NSArray<NSString *> *YTMACETintTitles(void) {
    return @[YTMACELocalized(@"Off"), YTMACELocalized(@"Text Only"), YTMACELocalized(@"Text and Icon")];
}

static NSArray<NSString *> *YTMACEFrostedTitles(void) {
    return @[YTMACELocalized(@"Default"), YTMACELocalized(@"On"), YTMACELocalized(@"Off")];
}

static NSUInteger YTMACETintIndex(void) {
    NSInteger mode = [YTMACEPreferenceObject(@"YTMACE.Preference.Tabs.SelectedTint") integerValue];
    return (NSUInteger)MAX(0, MIN(2, mode));
}

static NSString *YTMACETintHex(void) {
    id stored = YTMACEPreferenceObject(@"YTMACE.Preference.Tabs.SelectedTintColor");
    return [stored isKindOfClass:NSString.class] ? stored : @"#0A84FF";
}

static UIColor *YTMACETintSwatchColor(void) {
    NSString *value = [[YTMACETintHex() stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
    unsigned int rgb = 0x0A84FF;
    if (value.length == 6) [[NSScanner scannerWithString:value] scanHexInt:&rgb];
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

static NSString *YTMACETintHexFromColor(UIColor *color) {
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) return @"#0A84FF";
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (int)lround(red * 255.0), (int)lround(green * 255.0),
            (int)lround(blue * 255.0)];
}

@interface YTMACETabEditorController () <UIColorPickerViewControllerDelegate>
@end

static NSString *const YTMACECustomPlaylistKey = @"YTMACE.Preference.Tabs.CustomPlaylist";

static NSString *YTMACECustomPlaylistID(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:YTMACECustomPlaylistKey];
    return [stored isKindOfClass:NSString.class] ? stored : @"";
}

// A playlist link (list=...) or a bare playlist id; VL ids are browse ids.
static NSString *YTMACEPlaylistIDFromText(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURLComponents *components = [NSURLComponents componentsWithString:trimmed];
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"list"] && item.value.length != 0) trimmed = item.value;
    }
    if ([trimmed hasPrefix:@"VL"] && trimmed.length > 12) trimmed = [trimmed substringFromIndex:2];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    if (trimmed.length < 2 || [trimmed rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) return nil;
    return trimmed;
}

@implementation YTMACETabEditorController

- (NSArray<NSString *> *)mainRows {
    NSMutableArray<NSString *> *rows = [@[@"labels", @"frosted"] mutableCopy];
    [rows addObject:@"tint"];
    [rows addObject:@"tintColor"];
    return rows;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = YTMACELocalized(@"Tabs");
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = 48.0;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 0.0;
    }
    [self loadTabs];
    [self setEditing:YES animated:NO];
    self.tableView.allowsSelectionDuringEditing = YES;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:NO];
    YTMACEApplyAppearance(self);
    self.tableView.backgroundColor =
        YTMACEInterfaceBackgroundColor(self.traitCollection);
    [self.tableView reloadData];
}

- (NSMutableDictionary *)tab:(NSString *)token
                       title:(NSString *)title
                      symbol:(NSString *)symbol
                         key:(NSString *)key {
    return [@{
        @"token": token,
        @"title": title,
        @"symbol": symbol,
        @"key": key
    } mutableCopy];
}

- (void)loadTabs {
    NSArray *defaults = @[
        [self tab:@"home" title:YTMACELocalized(@"Home") symbol:@"house" key:@"YTMACE.Preference.Tabs.Hidden.Home"],
        [self tab:@"search" title:YTMACELocalized(@"Search") symbol:@"magnifyingglass" key:@"YTMACE.Preference.Tabs.Hidden.Search"],
        [self tab:@"explore" title:YTMACELocalized(@"Explore") symbol:@"safari" key:@"YTMACE.Preference.Tabs.Hidden.ExploreTab"],
        [self tab:@"samples" title:YTMACELocalized(@"Samples") symbol:@"play.square.stack" key:@"YTMACE.Preference.Tabs.Hidden.Samples"],
        [self tab:@"library" title:YTMACELocalized(@"Library") symbol:@"bookmark" key:@"YTMACE.Preference.Tabs.Hidden.Library"],
        [self tab:@"upgrade" title:YTMACELocalized(@"Upgrade") symbol:@"play.circle" key:@"YTMACE.Preference.Tabs.Hidden.Upgrade"]
    ];
    // Only list tabs Music actually sent this account (recorded by the tab
    // bar hook); Explore and Samples don't exist for most accounts.
    NSArray *known = [NSUserDefaults.standardUserDefaults arrayForKey:@"YTMACE.Preference.Tabs.Known"];
    if (known.count != 0) {
        defaults = [defaults filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
            ^BOOL(NSDictionary *tab, __unused NSDictionary *bindings) {
                // Explore can always be added; YTMACE builds it if Music doesn't.
                return [known containsObject:tab[@"token"]] || [tab[@"token"] isEqualToString:@"explore"];
            }]];
    }
    self.activeTabs = [NSMutableArray array];
    self.inactiveTabs = [NSMutableArray array];
    for (NSMutableDictionary *tab in defaults) {
        // Explore starts off unless Music already sends it.
        BOOL initiallyInactive = [tab[@"token"] isEqualToString:@"explore"] && ![known containsObject:@"explore"];
        id stored = YTMACEPreferenceObject(tab[@"key"]);
        BOOL hidden = [stored respondsToSelector:@selector(boolValue)] ? [stored boolValue] : initiallyInactive;
        YTMACESetPreference(tab[@"key"], hidden);
        [(hidden ? self.inactiveTabs : self.activeTabs) addObject:tab];
    }
    NSArray *order = [NSUserDefaults.standardUserDefaults arrayForKey:@"YTMACE.Preference.Tabs.Order"];
    if (order.count != 0) {
        [self.activeTabs sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
            NSUInteger leftIndex = [order indexOfObject:left[@"token"]];
            NSUInteger rightIndex = [order indexOfObject:right[@"token"]];
            leftIndex = leftIndex == NSNotFound ? NSUIntegerMax : leftIndex;
            rightIndex = rightIndex == NSNotFound ? NSUIntegerMax : rightIndex;
            return leftIndex < rightIndex ? NSOrderedAscending : (leftIndex > rightIndex ? NSOrderedDescending : NSOrderedSame);
        }];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return (NSInteger)[self mainRows].count;
    if (section == 1) return 1;
    if (section == 2) return (NSInteger)self.activeTabs.count;
    return (NSInteger)self.inactiveTabs.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return YTMACELocalized(@"MAIN");
    if (section == 2) return YTMACELocalized(@"ACTIVE TABS");
    if (section == 3) return YTMACELocalized(@"INACTIVE TABS");
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return section == 1 ? 24.0 : 38.0;
}

- (void)tableView:(UITableView *)tableView
willDisplayHeaderView:(UIView *)view
        forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    header.textLabel.font = [UIFont systemFontOfSize:11.0];
    header.textLabel.textColor = UIColor.secondaryLabelColor;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *identifier = indexPath.section < 2 ? @"YTMACETabOption" : @"YTMACETabItem";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:identifier];
    }
    cell.textLabel.text = nil;
    cell.detailTextLabel.text = nil;
    cell.imageView.image = nil;
    cell.accessoryView = nil;
    cell.editingAccessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.editingAccessoryType = UITableViewCellAccessoryNone;
    cell.textLabel.font = [UIFont systemFontOfSize:17.0];
    cell.backgroundColor = YTMACEInterfaceBackgroundColor(self.traitCollection);
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.indentationLevel = 0;
    cell.indentationWidth = 0.0;

    NSString *row = indexPath.section == 0 ? [self mainRows][(NSUInteger)indexPath.row] : nil;
    if ([row isEqualToString:@"tint"]) {
        cell.textLabel.text = YTMACELocalized(@"Selected Tab Color");
        cell.detailTextLabel.text = YTMACETintTitles()[YTMACETintIndex()];
        cell.detailTextLabel.textColor = YTMACEAccentColor();
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if ([row isEqualToString:@"frosted"]) {
        cell.textLabel.text = YTMACELocalized(@"Frosted Tab Bar");
        cell.detailTextLabel.text = YTMACEFrostedTitles()[(NSUInteger)YTMACEFrostedTabBarMode()];
        cell.detailTextLabel.textColor = YTMACEAccentColor();
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if ([row isEqualToString:@"tintColor"]) {
        cell.textLabel.text = YTMACELocalized(@"Color");
        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 28.0, 28.0)];
        dot.backgroundColor = YTMACETintSwatchColor();
        dot.layer.cornerRadius = 14.0;
        dot.layer.borderWidth = 2.0;
        dot.layer.borderColor = UIColor.secondaryLabelColor.CGColor;
        cell.accessoryView = dot;
        cell.editingAccessoryView = dot;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    if (indexPath.section == 0) {
        NSDictionary *titles = @{@"labels": YTMACELocalized(@"Hide Tab Labels"),
                                 @"shorts": YTMACELocalized(@"Don't Open App in Shorts"),
                                 @"duo": YTMACELocalized(@"iPhone Duo System Tab Bar"),
                                 };
        NSDictionary *keys = @{@"labels": @"YTMACE.Preference.Tabs.LabelsHidden",
                               @"shorts": @"YTMACE.Preference.Shorts.PreventAutoOpen",
                               @"duo": @"YTMACE.Preference.Tabs.DuoNativeBar",
                               };
        cell.textLabel.text = titles[row];
        UISwitch *toggle = [UISwitch new];
        toggle.transform = CGAffineTransformMakeScale(0.95, 0.95);
        toggle.onTintColor = YTMACEAccentColor();
        NSString *key = keys[row];
        toggle.on = [YTMACEPreferenceObject(key) boolValue];
        objc_setAssociatedObject(toggle, YTMACETabSwitchKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [toggle addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.editingAccessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    if (indexPath.section == 1) {
        cell.textLabel.text = YTMACELocalized(@"Default Startup Tab");
        NSArray<NSString *> *startupTitles = nil;
        NSArray<NSString *> *startupValues = nil;
        YTMACEStartupDestinations(&startupTitles, &startupValues);
        cell.detailTextLabel.text = YTMACEPickerSummary(
            @"YTMACE.Preference.Tabs.Startup", startupTitles, startupValues, 0);
        cell.detailTextLabel.textColor = YTMACEAccentColor();
        return cell;
    }

    NSDictionary *tab = indexPath.section == 2
        ? self.activeTabs[(NSUInteger)indexPath.row]
        : self.inactiveTabs[(NSUInteger)indexPath.row];
    NSString *token = tab[@"token"];
    NSDictionary *customNames = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"YTMACE.Preference.Tabs.Names"];
    NSString *custom = customNames[token];
    if (custom.length != 0 && ![custom isEqualToString:tab[@"title"]]) {
        cell.textLabel.text = [NSString stringWithFormat:@"%@ (%@)",
                               tab[@"title"], custom];
    } else {
        cell.textLabel.text = tab[@"title"];
    }
    UIImage *image = nil;
    if ([token isEqualToString:@"shorts"]) {
        image = YTMACEShortsImage(NO);
    } else if ([token isEqualToString:@"ytmace"]) {
        image = YTMACEDownloadTabImage(NO);
    } else {
        image = YTMACETabEditorIcon(token, tab[@"symbol"]);
    }
    cell.imageView.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    cell.imageView.tintColor = UIColor.labelColor;
    cell.showsReorderControl = indexPath.section == 2;
    return cell;
}

- (void)saveTintColor:(UIColor *)color {
    if (color == nil) return;
    YTMACESetPreferenceObject(@"YTMACE.Preference.Tabs.SelectedTintColor", YTMACETintHexFromColor(color));
    NSUInteger row = [[self mainRows] indexOfObject:@"tintColor"];
    if (row != NSNotFound) {
        [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:(NSInteger)row inSection:0]]
                              withRowAnimation:UITableViewRowAnimationNone];
    }
    YTMACERefreshPivotBarBackground();
}

- (void)colorPickerViewController:(UIColorPickerViewController *)viewController
                   didSelectColor:(UIColor *)color
                     continuously:(BOOL)continuously {
    (void)viewController;
    if (!continuously) [self saveTintColor:color];
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    [self saveTintColor:viewController.selectedColor];
}

- (void)toggleChanged:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, YTMACETabSwitchKey);
    YTMACESetPreference(key, sender.isOn);
    if ([key isEqualToString:@"YTMACE.Preference.Tabs.GlassMode"] ||
        [key isEqualToString:@"YTMACE.Preference.Tabs.GlassMinimize"]) {
        YTMACERefreshPivotBarBackground();
        return;
    }
    YTMACEShowRestartNotice(self);
}

- (BOOL)tableView:(UITableView *)tableView
shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    return indexPath.section >= 2;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView
           editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (indexPath.section == 2) return UITableViewCellEditingStyleDelete;
    if (indexPath.section == 3) return UITableViewCellEditingStyleInsert;
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    return indexPath.section == 2;
}

- (NSIndexPath *)tableView:(UITableView *)tableView
targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)sourceIndexPath
       toProposedIndexPath:(NSIndexPath *)proposedDestinationIndexPath {
    (void)tableView;
    if (proposedDestinationIndexPath.section != 2) {
        return [NSIndexPath indexPathForRow:MAX(0, (NSInteger)self.activeTabs.count - 1) inSection:2];
    }
    return proposedDestinationIndexPath;
}

- (void)tableView:(UITableView *)tableView
moveRowAtIndexPath:(NSIndexPath *)sourceIndexPath
      toIndexPath:(NSIndexPath *)destinationIndexPath {
    (void)tableView;
    NSMutableDictionary *tab = self.activeTabs[(NSUInteger)sourceIndexPath.row];
    [self.activeTabs removeObjectAtIndex:(NSUInteger)sourceIndexPath.row];
    [self.activeTabs insertObject:tab atIndex:(NSUInteger)destinationIndexPath.row];
    [self saveOrder];
    YTMACEShowRestartNotice(self);
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    NSMutableDictionary *tab = editingStyle == UITableViewCellEditingStyleDelete
        ? self.activeTabs[(NSUInteger)indexPath.row]
        : self.inactiveTabs[(NSUInteger)indexPath.row];
    if (editingStyle == UITableViewCellEditingStyleDelete) {
        NSString *key = tab[@"key"];
        // Settings open from the avatar menu, so no tab has to stay.
        BOOL isSettingsRoute = NO;
        (void)key;
        if (isSettingsRoute) {
            NSString *other = [key isEqualToString:
                @"YTMACE.Preference.Tabs.Hidden.YTMACETab"]
                ? @"YTMACE.Preference.Tabs.Hidden.Library"
                : @"YTMACE.Preference.Tabs.Hidden.YTMACETab";
            BOOL otherHidden = NO;
            for (NSMutableDictionary *entry in self.inactiveTabs) {
                if ([entry[@"key"] isEqualToString:other]) {
                    otherHidden = YES;
                    break;
                }
            }
            if (otherHidden) {
                [tableView setEditing:NO animated:YES];
                YTMACEShowNotice(YTMACELocalized(
                    @"Keep the YTMACE or Library tab so settings stay reachable."));
                return;
            }
        }
        [self.activeTabs removeObjectAtIndex:(NSUInteger)indexPath.row];
        [self.inactiveTabs addObject:tab];
    } else if (editingStyle == UITableViewCellEditingStyleInsert) {
        if ([tab[@"token"] isEqualToString:@"customplaylist"] && YTMACECustomPlaylistID().length == 0) {
            [self askForPlaylistThen:^{
                [self tableView:tableView commitEditingStyle:editingStyle forRowAtIndexPath:indexPath];
            }];
            return;
        }
        [self.inactiveTabs removeObjectAtIndex:(NSUInteger)indexPath.row];
        [self.activeTabs addObject:tab];
    }
    YTMACESetPreference(tab[@"key"], editingStyle == UITableViewCellEditingStyleDelete);
    [self saveOrder];
    [tableView reloadSections:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(2, 2)]
             withRowAnimation:UITableViewRowAnimationAutomatic];
    YTMACEShowRestartNotice(self);
}

// The Playlist tab: its name and which playlist it opens.
- (void)askForPlaylistThen:(dispatch_block_t)done {
    NSDictionary *names = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"YTMACE.Preference.Tabs.Names"];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:YTMACELocalized(@"Playlist Tab")
        message:YTMACELocalized(@"Paste a playlist link. Private playlists work when you're signed in.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = YTMACELocalized(@"Playlist link");
        field.text = YTMACECustomPlaylistID();
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.keyboardType = UIKeyboardTypeURL;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = YTMACELocalized(@"Name");
        field.text = names[@"customplaylist"];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Save")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            NSString *playlist = YTMACEPlaylistIDFromText(alert.textFields[0].text);
            if (playlist == nil) {
                YTMACEShowNotice(YTMACELocalized(@"That isn't a playlist link."));
                return;
            }
            [NSUserDefaults.standardUserDefaults setObject:playlist forKey:YTMACECustomPlaylistKey];
            NSMutableDictionary *updated = [names mutableCopy] ?: [NSMutableDictionary dictionary];
            NSString *name = [alert.textFields[1].text
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (name.length == 0) [updated removeObjectForKey:@"customplaylist"];
            else updated[@"customplaylist"] = name;
            [NSUserDefaults.standardUserDefaults setObject:updated forKey:@"YTMACE.Preference.Tabs.Names"];
            [NSNotificationCenter.defaultCenter postNotificationName:@"YTMACETabConfigDidChange" object:nil];
            if (done != nil) done();
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)saveOrder {
    NSMutableArray *order = [NSMutableArray array];
    for (NSDictionary *tab in self.activeTabs) {
        [order addObject:tab[@"token"]];
    }
    [NSUserDefaults.standardUserDefaults setObject:order forKey:@"YTMACE.Preference.Tabs.Order"];
    [NSNotificationCenter.defaultCenter postNotificationName:@"YTMACETabConfigDidChange" object:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *row = indexPath.section == 0 ? [self mainRows][(NSUInteger)indexPath.row] : nil;
    if ([row isEqualToString:@"tint"]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        YTMACEPresentSelectionMenu(self, cell, YTMACELocalized(@"Selected Tab Color"), YTMACETintTitles(),
            YTMACETintIndex(), ^(NSUInteger index) {
                YTMACESetPreferenceObject(@"YTMACE.Preference.Tabs.SelectedTint", @(index));
                [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationNone];
                YTMACERefreshPivotBarBackground();
            });
        return;
    }
    if ([row isEqualToString:@"frosted"]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        YTMACEPresentSelectionMenu(self, cell, YTMACELocalized(@"Frosted Tab Bar"), YTMACEFrostedTitles(),
            (NSUInteger)YTMACEFrostedTabBarMode(), ^(NSUInteger index) {
                YTMACESetPreferenceObject(@"YTMACE.Preference.Tabs.Frosted", @(index));
                [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationNone];
                YTMACERefreshPivotBarBackground();
                YTMACEShowRestartNotice(self);
            });
        return;
    }
    if ([row isEqualToString:@"tintColor"]) {
        UIColorPickerViewController *picker = [UIColorPickerViewController new];
        picker.title = YTMACELocalized(@"Selected Tab Color");
        picker.supportsAlpha = NO;
        picker.selectedColor = YTMACETintSwatchColor();
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 1) {
        NSArray<NSString *> *titles = nil;
        NSArray<NSString *> *values = nil;
        YTMACEStartupDestinations(&titles, &values);
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        YTMACEPresentChoiceMenu(self, cell, @"Default Startup Tab", titles, values,
            @"YTMACE.Preference.Tabs.Startup", 0, ^(__unused NSUInteger position) {
                [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationNone];
                YTMACEShowRestartNotice(self);
            });
    } else if (indexPath.section == 2) {
        NSMutableDictionary *tab = self.activeTabs[(NSUInteger)indexPath.row];
        NSString *token = tab[@"token"];
        if ([token isEqualToString:@"customplaylist"]) {
            [self askForPlaylistThen:^{
                [self.tableView reloadData];
                YTMACEShowRestartNotice(self);
            }];
            return;
        }
        NSDictionary *names = [NSUserDefaults.standardUserDefaults
            dictionaryForKey:@"YTMACE.Preference.Tabs.Names"];
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:YTMACELocalized(@"Rename Tab")
            message:YTMACELocalized(@"Leave blank to restore the default name.")
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = tab[@"title"];
            field.text = names[token];
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];
        [alert addAction:[UIAlertAction actionWithTitle:YTMACELocalized(@"Cancel")
            style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction
            actionWithTitle:YTMACELocalized(@"Save")
            style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                NSMutableDictionary *updated = [names mutableCopy] ?:
                    [NSMutableDictionary dictionary];
                NSString *value = [alert.textFields.firstObject.text
                    stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (value.length == 0) {
                    [updated removeObjectForKey:token];
                } else {
                    updated[token] = value;
                }
                [NSUserDefaults.standardUserDefaults setObject:updated
                                                        forKey:@"YTMACE.Preference.Tabs.Names"];
                [NSNotificationCenter.defaultCenter
                    postNotificationName:@"YTMACETabConfigDidChange"
                    object:nil];
                [self.tableView reloadData];
            }]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end
