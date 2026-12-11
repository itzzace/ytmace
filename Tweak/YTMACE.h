#import <Foundation/Foundation.h>

@class UIView;
@class CALayer;
@class UIImage;
@class UIColor;

NS_ASSUME_NONNULL_BEGIN

void YTMACERouteSpeedMenuItem(id _Nullable renderers, id _Nullable actions, UIView *_Nullable view, id _Nullable responder);

FOUNDATION_EXPORT NSString * const YTMACEVersion;

void YTMACEInstallAdsHooks(void);
NSArray *YTMACEFilterAdSections(NSArray *sections);
void YTMACEInstallPromoHooks(void);
void YTMACEInstallSponsorBlockHooks(void);
void YTMACEInstallDownloadHooks(void);
void YTMACEInstallQueueHooks(void);
void YTMACEQueuePrepareMenuRenderers(id _Nullable renderers);
void YTMACEQueueWrapMenuActions(id _Nullable renderers, id _Nullable actions);
NSAttributedString *_Nullable YTMACEQueuePremiumText(NSAttributedString *_Nullable value);
BOOL YTMACEQueueHasItems(void);
BOOL YTMACEQueueOwnsCurrentVideo(void);
NSString * _Nullable YTMACELastVideoID(void);
void YTMACEInstallGlobalDownloadMiniPlayer(void);
void YTMACEInstallOLEDHooks(void);
void YTMACEInstallStartupHooks(void);
void YTMACEInstallFontHooks(void);
void YTMACEInstallCommentGIFHooks(void);
void YTMACEInstallPremiumLogoHooks(void);
void YTMACEInstallBackgroundPlaybackHooks(void);
void YTMACEInstallPiPHooks(void);
void YTMACEInstallSpeedHooks(void);
double YTMACEStartPlaybackRate(void);
UIImage *YTMACESpeedButtonImage(BOOL plus);
void YTMACEInstallLoopHooks(void);
void YTMACEInstallQualityButtonHooks(void);
void YTMACEInstallFullscreenHooks(void);
void YTMACEInstallPreviousNextSeekHooks(void);
NSInteger YTMACEPreviousNextSeekSeconds(void);
void YTMACEInstallSponsorMenu(void);
void YTMACEInstallLinkCleaningHooks(void);
void YTMACEInstallHapticHooks(void);
void YTMACEInstallAutoplayHooks(void);
void YTMACEOpenPausedVideoActivated(id player);
void YTMACEFullscreenVideoActivated(id player);
id _Nullable YTMACESponsorActiveController(void);
BOOL YTMACEQueueVideoIsLive(NSString * _Nullable videoID, id _Nullable player);
void YTMACEInstallCaptionHooks(void);
void YTMACEInstallAirPlayCaptionHooks(void);
void YTMACEInstallTranscriptHooks(void);
NSArray<NSDictionary *> *_Nullable YTMACEParseCaptionCues(NSData *data);
NSArray *_Nullable YTMACECaptionTracksForResponse(id playerResponse);
NSArray<NSDictionary *> *_Nullable YTMACECaptionChoicesForResponse(id playerResponse);
NSString *YTMACECaptionTrackLabel(id track);
NSString *_Nullable YTMACECaptionTrackLanguage(id track);
NSURL *_Nullable YTMACECaptionTrackURL(id track);
void YTMACEFetchCuesForURL(NSURL *_Nullable url,
                           void (^completion)(NSArray<NSDictionary *> *_Nullable cues));
void YTMACEFetchCaptionCues(id playerResponse,
                            void (^completion)(NSArray<NSDictionary *> *_Nullable cues,
                                               NSString *_Nullable language));
void YTMACECaptionsSnapshot(id player);
void YTMACECaptionsRestore(id player);
void YTMACEApplyPreferredCaptionLanguage(id player);
NSInteger YTMACECaptionsMode(void);
void YTMACEInstallSleepTimerHooks(void);
void YTMACEInstallDoubleTapHooks(void);
void YTMACEInstallVideoZoomHooks(void);
void YTMACEPauseYouTubePlayer(void);
void YTMACEConfigureTapToSeek(UIView *view);
void YTMACEInstallShortsLimitHooks(void);
void YTMACEInstallShortsStartupHooks(void);
void YTMACEInstallShortsPinchHooks(void);
void YTMACEInstallShortsPiPHooks(void);
void YTMACESetShortsOverlayFullscreen(UIView *overlay, BOOL fullscreen);
void YTMACESetShortsElementsFullscreen(UIView *container, BOOL fullscreen);
UIView *YTMACEShortsContainerForView(UIView *view, UIView *fallbackRoot);
BOOL YTMACEShortsNewFullscreenActive(void);
void YTMACERegisterFadedShortsContainer(UIView *container);
void YTMACEFadeShortsElement(UIView *element);
BOOL YTMACEShortsPivotShowBlocked(void);
void YTMACESetShortsNewFullscreen(UIView *_Nullable container, BOOL fullscreen);
BOOL YTMACEShortsLimitReached(void);
BOOL YTMACEPlayerIsShorts(id player);
NSInteger YTMACERealUserInterfaceIdiom(void);
void YTMACEInstallProgressBarHooks(void);
void YTMACEApplyProgressStyleToBar(UIView *bar);
void YTMACEStyleProgressLayer(CALayer *layer, CGFloat trackWidth);
UIImage *YTMACEProgressFillImage(CGFloat width, CGFloat height);
UIColor *YTMACEProgressScrubberTint(void);
void YTMACEInstallStreamingHooks(void);
void YTMACEInstallHLSPlaybackHooks(void);
void YTMACEInstallTVPlaybackHooks(void);
BOOL YTMACETVPlaybackEnabled(void);
void YTMACETVPrefetch(NSString * _Nullable videoID);
NSURLRequest * _Nullable YTMACETVRewriteStreamRequest(NSURLRequest * _Nullable request, NSData * _Nullable rawBody);
NSInteger YTMACEPlaybackFixMode(void);
id _Nullable YTMACEHLSOriginalResponse(NSString * _Nullable videoID);
BOOL YTMACEHLSBeginFallback(NSString * _Nullable videoID, void (^ _Nonnull ready)(BOOL available));
void YTMACEInstallShortsHooks(void);
void YTMACEInstallShortsFeedFilterHooks(void);
void YTMACEInstallSideloadCompatibilityHooks(void);
void YTMACEInstallCastCompatibilityHooks(void);
void YTMACEStartCastDiscovery(void);
void YTMACEInstallTabBarHooks(void);
void YTMACEInstallDuoTabBarHooks(void);
void YTMACEInstallDuoDeskPlayerHooks(void);
void YTMACEInstallDuoDeskPanelHooks(void);
// The laptop panel below the crease (CGRectNull for the crease hides it).
void YTMACEDuoDeskPanelUpdate(UIView *player, CGRect fold);
// Crops the laptop layout's picture to fill the half above the crease.
extern NSString * const YTMACEDuoDeskFillKey;
void YTMACEInstallDuoStatusBarHooks(void);
void YTMACERefreshPivotBarBackground(void);
BOOL YTMACELiquidGlassAvailable(void);
void YTMACEPrepareNativeMenu(UIView * _Nullable source);
void YTMACESetSheetRowImages(NSDictionary<NSString *, UIImage *> * _Nullable images);
UIImage * _Nullable YTMACESheetRowImage(NSString * _Nullable title);
NSInteger YTMACETabBarGlassMode(void);
BOOL YTMACETabBarOwnGlass(void);
NSInteger YTMACEFrostedTabBarMode(void);
void YTMACEApplyTopNavigationGlass(UIView *container);
UIView *YTMACEMakeSettingsGlass(void);
void YTMACEInstallNavigationBehaviorHooks(void);
void YTMACEInstallPlayerGestureHooks(void);
void YTMACEInstallSettingsEntryHooks(void);
void YTMACEInstallNativeSettingsHooks(void);
void YTMACEInstallOverlayVisibilityHooks(void);
void YTMACEInstallContentVisibilityHooks(void);
void YTMACEInstallNavigationVisibilityHooks(void);
void YTMACEInstallMiscellaneousHooks(void);
void YTMACEInstallCopyCommentHooks(void);
void YTMACEInstallProfilePictureHooks(void);
void YTMACEInstallPostImageSaverHooks(void);
void YTMACEInstallPlaylistDownloaderHooks(void);
BOOL YTMACEProductIdentifierMatches(NSString * _Nullable identifier);
BOOL YTMACEViewIsInsidePlayerOverlay(UIView *view);
void YTMACEHideProductSubtree(UIView *view);
BOOL YTMACEProductOverlayMatches(id overlay);
NSAttributedString * _Nullable YTMACESubtitleWithoutProductCount(id _Nullable node,
    NSAttributedString * _Nullable text);
void YTMACEInstallNativeShareHooks(void);
void YTMACEReturnDislikeConsiderView(UIView *view);
NSAttributedString *YTMACEDislikeMetaText(id node, NSAttributedString *value);
void YTMACEInstallReturnDislikeHooks(void);
void YTMACEProfileConsiderDisplayView(UIView *view, id node);
void YTMACEScheduleFirstLaunch(void);
void YTMACEInstallMusicPlaybackHooks(void);
void YTMACEInstallMusicSettingsEntryHooks(void);
void YTMACEInstallMusicPlayerHooks(void);
void YTMACEInstallMusicInterfaceHooks(void);
void YTMACEInstallMusicExtrasHooks(void);
void YTMACEInstallMusicDownloadHooks(void);
void YTMACEPresentMusicDownloads(id _Nullable from);
void YTMACESetLibraryDownloadsShown(id bar, BOOL shown);
void YTMACEInstallMusicActionBarHooks(void);
void YTMACEMusicDislikePrefetch(NSString * _Nullable videoID);
void YTMACEInstallMusicMenuHooks(void);
void YTMACEPresentSleepTimerFromView(UIView *source);

NS_ASSUME_NONNULL_END
void YTMACEInstallPlaybackFixHooks(void);
BOOL YTMACEShouldBlockPlaybackHeartbeat(NSURL * _Nullable URL);
NSDictionary<NSString *, NSString *> * _Nullable YTMACESolveChallenges(NSString * _Nullable playerID,
    NSString * _Nullable playerJS, NSString * _Nonnull type, NSArray<NSString *> * _Nonnull challenges);
NSData * _Nonnull YTMACETVClientInfo(void);
NSString * _Nonnull YTMACETVUserAgentForResponse(id _Nullable response);
BOOL YTMACETVResponseSignedIn(id _Nullable response);
NSString * _Nullable YTMACEYouTubeAuthHeader(void);
NSDictionary<NSString *, NSString *> * _Nonnull YTMACETVHeaders(NSString * _Nullable visitor);
void YTMACETVFetchPlayerResponse(NSString * _Nonnull videoID,
    void (^ _Nonnull completion)(id _Nullable response, NSString * _Nullable visitor, NSError * _Nullable error));
NSString * _Nonnull YTMACESolveURLParameterN(NSString * _Nullable playerID, NSString * _Nullable playerJS,
    NSString * _Nonnull URLString);
