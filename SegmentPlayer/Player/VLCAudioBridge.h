#import <Foundation/Foundation.h>
#import <MobileVLCKit/MobileVLCKit.h>

NS_ASSUME_NONNULL_BEGIN
VLCMediaPlayer *SPCreatePlaybackPlayer(void);
void SPAppendPlaybackAudioLog(VLCMediaPlayer *player, NSString *message);
NSString *SPPlaybackAudioLog(VLCMediaPlayer *player);
NS_ASSUME_NONNULL_END
