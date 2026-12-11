#import <UIKit/UIKit.h>

// Adds the hold-to-open-a-link gesture to the top bar's search button (once).
void YTMACEAttachOpenLink(UIView *searchButton);

// Opens a YouTube link inside this app (watch, playlist or channel), without
// going through iOS, which could hand it to another YouTube app.
void YTMACEOpenYouTubeLink(NSURL *URL, UIView *view);
