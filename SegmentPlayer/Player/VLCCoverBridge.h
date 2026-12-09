#import <UIKit/UIKit.h>
#import <MobileVLCKit/MobileVLCKit.h>

NS_ASSUME_NONNULL_BEGIN

// time < 0 selects an automatic cover; retry advances the automatic target once.
// All calls and completions run on the main thread. No external decoder or download.
void SPGenerateVideoCover(VLCMedia *media, double durationHint, double time, BOOL retry,
                          void (^completion)(UIImage * _Nullable image));
BOOL SPCaptureVideoFrame(VLCMediaPlayer *player, NSString *path, int width, int height);

NS_ASSUME_NONNULL_END

#import "VLCAudioBridge.h"
