#import <Foundation/Foundation.h>

// YouTube Music's own volume, 1.0 = 100%. Doesn't touch the phone's volume.
double YTMACEYouTubeVolume(void);
double YTMACEYouTubeVolumeMax(void);
void YTMACESetYouTubeVolume(double level);
void YTMACEInstallYouTubeVolumeHooks(void);
BOOL YTMACEVolumeBoostOn(void);
