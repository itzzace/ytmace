#import "../../YTMACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

// ReelVideoType values on YTIReelWatchEndpoint and YTReelModel.
// 2 = video, 3 = ad, 4 = live, 7 = live preview, 10 = post.
enum {
    YTMACEReelVideoTypeLive = 4,
    YTMACEReelVideoTypeLivePreview = 7,
    YTMACEReelVideoTypePost = 10
};

static IMP OriginalMakeContentModelForEntry;
static IMP OriginalShouldDisplay;
static IMP OriginalSetReels;
static IMP OriginalInsertContentModel;
static IMP OriginalInsertEndpoint;

static Class YTMACEReelModelClass(void) {
    static Class reelModelClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reelModelClass = NSClassFromString(@"YTReelModel");
    });
    return reelModelClass;
}

static BOOL YTMACEHidesLiveShorts(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.LiveHidden");
}

static BOOL YTMACEHidesPostShorts(void) {
    return YTMACEFeatureEnabled(@"YTMACE.Preference.Shorts.PostsHidden");
}

static BOOL YTMACEFiltersAnything(void) {
    return YTMACEHidesLiveShorts() || YTMACEHidesPostShorts();
}

static BOOL YTMACEFiltersVideoType(NSInteger videoType) {
    if (videoType == YTMACEReelVideoTypeLive ||
        videoType == YTMACEReelVideoTypeLivePreview) {
        return YTMACEHidesLiveShorts();
    }
    if (videoType == YTMACEReelVideoTypePost) return YTMACEHidesPostShorts();
    return NO;
}

static id YTMACESafeObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSInteger YTMACEVideoTypeOf(id object) {
    SEL selector = NSSelectorFromString(@"videoType");
    if (![object respondsToSelector:selector]) return 0;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTMACEFiltersModel(id model) {
    if (!YTMACEFiltersAnything()) return NO;
    if (![model isKindOfClass:YTMACEReelModelClass()]) return NO;
    return YTMACEFiltersVideoType(YTMACEVideoTypeOf(model));
}

static BOOL YTMACEFiltersEndpoint(id endpoint) {
    if (!YTMACEFiltersAnything()) return NO;
    id reelEndpoint = [endpoint respondsToSelector:NSSelectorFromString(@"videoType")]
        ? endpoint : YTMACESafeObject(endpoint, @"reelWatchEndpoint");
    return YTMACEFiltersVideoType(YTMACEVideoTypeOf(reelEndpoint));
}

static BOOL YTMACEFiltersEntry(id entry) {
    if (!YTMACEFiltersAnything()) return NO;
    return YTMACEFiltersEndpoint(YTMACESafeObject(entry, @"command"));
}

static id YTMACEMakeContentModelForEntry(id receiver, SEL selector, id entry) {
    if (YTMACEFiltersEntry(entry)) return nil;
    return ((id (*)(id, SEL, id))OriginalMakeContentModelForEntry)(
        receiver, selector, entry);
}

static BOOL YTMACEShouldDisplay(id receiver, SEL selector) {
    if (YTMACEFiltersModel(receiver)) return NO;
    return ((BOOL (*)(id, SEL))OriginalShouldDisplay)(receiver, selector);
}

static void YTMACESetReels(id receiver, SEL selector, NSOrderedSet *reels) {
    if (!YTMACEFiltersAnything()) {
        ((void (*)(id, SEL, id))OriginalSetReels)(receiver, selector, reels);
        return;
    }
    NSMutableOrderedSet *filtered =
        [NSMutableOrderedSet orderedSetWithCapacity:reels.count];
    for (id reel in reels) {
        if (!YTMACEFiltersModel(reel)) [filtered addObject:reel];
    }
    ((void (*)(id, SEL, id))OriginalSetReels)(receiver, selector, filtered);
}

static BOOL YTMACEInsertContentModel(id receiver,
                                     SEL selector,
                                     id model,
                                     NSUInteger index) {
    if (YTMACEFiltersModel(model)) return NO;
    return ((BOOL (*)(id, SEL, id, NSUInteger))OriginalInsertContentModel)(
        receiver, selector, model, index);
}

static BOOL YTMACEInsertEndpoint(id receiver,
                                 SEL selector,
                                 id endpoint,
                                 NSUInteger index) {
    if (YTMACEFiltersEndpoint(endpoint)) return NO;
    return ((BOOL (*)(id, SEL, id, NSUInteger))OriginalInsertEndpoint)(
        receiver, selector, endpoint, index);
}

void YTMACEInstallShortsFeedFilterHooks(void) {
    YTMACEInstallClassHook(@"YTReelContentModel",
                           @"makeContentModelForEntry:",
                           (IMP)YTMACEMakeContentModelForEntry,
                           &OriginalMakeContentModelForEntry);
    YTMACEInstallInstanceHook(@"YTReelContentModel",
                              @"shouldDisplay",
                              (IMP)YTMACEShouldDisplay,
                              &OriginalShouldDisplay);
    YTMACEInstallInstanceHook(@"YTReelDataSource",
                              @"setReels:",
                              (IMP)YTMACESetReels,
                              &OriginalSetReels);
    YTMACEInstallInstanceHook(@"YTReelDataSource",
                              @"insertContentModel:atIndex:",
                              (IMP)YTMACEInsertContentModel,
                              &OriginalInsertContentModel);
    YTMACEInstallInstanceHook(@"YTReelDataSource",
                              @"insertEndpoint:atIndex:",
                              (IMP)YTMACEInsertEndpoint,
                              &OriginalInsertEndpoint);
}
