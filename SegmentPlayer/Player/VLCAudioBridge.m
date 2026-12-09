#import "VLCAudioBridge.h"
#import <MobileVLCKit/VLCLibrary.h>
#import <MobileVLCKit/VLCLogging.h>

// Only keep a small, per-player audio diagnostic history. VLC invokes the logger
// from native threads, so neither SwiftUI state nor disk IO belongs in this callback.
@interface SPAudioLogger : NSObject <VLCLogging>
@property (nonatomic) VLCLogLevel level;
@property (nonatomic, strong) NSMutableArray<NSString *> *lines;
- (void)append:(NSString *)message;
- (NSString *)report;
@end

@implementation SPAudioLogger
- (instancetype)init {
    if ((self = [super init])) {
        _level = kVLCLogLevelDebug;
        _lines = [NSMutableArray new];
    }
    return self;
}
- (void)append:(NSString *)message {
    @synchronized (self) {
        if (message.length > 1000) message = [message substringToIndex:1000];
        [_lines addObject:[NSString stringWithFormat:@"%@ %@", [NSDate date], message]];
        if (_lines.count > 250) [_lines removeObjectsInRange:NSMakeRange(0, _lines.count - 250)];
    }
}
- (void)handleMessage:(NSString *)message logLevel:(VLCLogLevel)level context:(VLCLogContext * _Nullable)context {
    NSString *type = context.objectType.lowercaseString ?: @"";
    NSString *module = context.module.lowercaseString ?: @"";
    // Keep decoder warnings/errors and audio pipeline details, not SMB access logs.
    BOOL audio = [type containsString:@"audio"] || [type isEqualToString:@"aout"] ||
                 [module containsString:@"audiounit"] || [module containsString:@"coreaudio"] ||
                 [module containsString:@"mlp"] || [module containsString:@"truehd"];
    BOOL decoder = [type containsString:@"decoder"] || [module isEqualToString:@"avcodec"];
    if (audio || (decoder && level <= kVLCLogLevelWarning)) {
        [self append:[NSString stringWithFormat:@"[%@/%@:%d] %@", module, type, (int)level, message]];
    }
}
- (NSString *)report {
    @synchronized (self) { return [_lines componentsJoinedByString:@"\n"]; }
}
@end

VLCMediaPlayer *SPCreatePlaybackPlayer(void) {
    // VLCKit 3.x stereo-mode=1 selects stereo before AudioUnit opens. Decode
    // compressed tracks into PCM, then let VLC mix to two physical channels.
    // This is a single mobile playback policy, not a second decoder/player.
    VLCMediaPlayer *player = [[VLCMediaPlayer alloc] initWithOptions:@[@"--no-spdif", @"--stereo-mode=1"]];
    SPAudioLogger *logger = [SPAudioLogger new];
    player.libraryInstance.loggers = @[logger];
    [logger append:[NSString stringWithFormat:@"VLC %@ (%@); SegmentPlayer custom TrueHD/MLP build; PCM stereo, passthrough disabled", player.libraryInstance.version, player.libraryInstance.changeset]];
    return player;
}

static SPAudioLogger *SPGetAudioLogger(VLCMediaPlayer *player) {
    for (id<VLCLogging> logger in player.libraryInstance.loggers) {
        if ([logger isKindOfClass:[SPAudioLogger class]]) return (SPAudioLogger *)logger;
    }
    return nil;
}
void SPAppendPlaybackAudioLog(VLCMediaPlayer *player, NSString *message) {
    [SPGetAudioLogger(player) append:message];
}
NSString *SPPlaybackAudioLog(VLCMediaPlayer *player) {
    return [SPGetAudioLogger(player) report] ?: @"";
}
