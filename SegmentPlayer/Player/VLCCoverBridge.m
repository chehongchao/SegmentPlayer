#import "VLCCoverBridge.h"
#import <QuartzCore/QuartzCore.h>
#import <MobileVLCKit/VLCMediaThumbnailer.h>
#import <math.h>

/// The ObjC boundary keeps the pinned VLCKit delegate API and snapshot exceptions
/// out of Swift. Each thumbnailer is retained through its asynchronous completion.
@interface SPCoverJob : NSObject <VLCMediaThumbnailerDelegate>
@property (nonatomic, strong) VLCMedia *media;
@property (nonatomic, strong) VLCMediaThumbnailer *thumbnailer;
@property (nonatomic, strong) NSTimer *parseTimer;
@property (nonatomic, strong) SPCoverJob *keepAlive;
@property (nonatomic, copy) void (^completion)(UIImage *);
@property (nonatomic) double durationHint;
@property (nonatomic) double time;
@property (nonatomic) BOOL retry;
@property (nonatomic) CFTimeInterval parseStarted;
- (void)start;
@end

@implementation SPCoverJob
- (void)start {
    self.keepAlive = self;
    if (self.media.parsedStatus == VLCMediaParsedStatusDone || self.media.parsedStatus == VLCMediaParsedStatusFailed) {
        [self startThumbnail];
        return;
    }
    self.parseStarted = CACurrentMediaTime();
    if ([self.media parseWithOptions:(VLCMediaParseLocal | VLCMediaParseNetwork) timeout:8000] != 0) {
        [self startThumbnail];
        return;
    }
    // Parse off the UI thread in VLC; poll only its status so no blocking length call.
    self.parseTimer = [NSTimer timerWithTimeInterval:0.15 target:self selector:@selector(checkParse:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.parseTimer forMode:NSRunLoopCommonModes];
}
- (void)checkParse:(NSTimer *)timer {
    VLCMediaParsedStatus status = self.media.parsedStatus;
    if (status == VLCMediaParsedStatusInit && CACurrentMediaTime() - self.parseStarted < 10) return;
    [timer invalidate];
    self.parseTimer = nil;
    // If network preparsing never returned, stop that request before starting thumbnailing.
    if (status == VLCMediaParsedStatusInit) { [self.media parseStop]; [self finish:nil]; return; }
    [self startThumbnail];
}
- (void)startThumbnail {
    double duration = self.media.length.intValue / 1000.0;
    if (!(duration > 0)) duration = self.durationHint;
    double fraction = self.retry ? 0.18 : 0.10;
    if (isfinite(duration) && duration > 0) {
        double seconds = self.time >= 0 ? self.time : fmin(duration * 0.10, 300.0);
        if (self.retry && self.time < 0) seconds += fmin(30.0, duration * 0.08);
        seconds = fmax(0.0, fmin(seconds, fmax(0.0, duration - 0.15)));
        // The thumbnailer seeks by a fraction. Also give VLC the target start time,
        // especially for long movies where the target is near the beginning.
        fraction = fmax(0.0001, fmin(0.999, seconds / duration));
        [self.media addOption:[NSString stringWithFormat:@":start-time=%.3f", seconds]];
    }
    self.thumbnailer = [VLCMediaThumbnailer thumbnailerWithMedia:self.media andDelegate:self];
    self.thumbnailer.thumbnailWidth = 480;
    self.thumbnailer.thumbnailHeight = 270;
    // Avoid the native special-case default position of exactly 0.3.
    if (fabs(fraction - 0.3) < 0.0001) fraction += 0.0002;
    self.thumbnailer.snapshotPosition = (float)fraction;
    [self.thumbnailer fetchThumbnail];
}
- (void)mediaThumbnailerDidTimeOut:(VLCMediaThumbnailer *)thumbnailer {
    [self finish:nil];
}
- (void)mediaThumbnailer:(VLCMediaThumbnailer *)thumbnailer didFinishThumbnail:(CGImageRef)thumbnail {
    [self finish:thumbnail ? [UIImage imageWithCGImage:thumbnail] : nil];
}
- (void)finish:(UIImage *)image {
    // Keep self and the thumbnailer alive until this callback returns.
    SPCoverJob * __attribute__((objc_precise_lifetime)) job = self;
    [self.parseTimer invalidate];
    self.parseTimer = nil;
    void (^callback)(UIImage *) = self.completion;
    self.completion = nil;
    self.thumbnailer.delegate = nil;
    self.thumbnailer = nil;
    self.keepAlive = nil;
    if (callback) callback(image);
    (void)job;
}
@end

void SPGenerateVideoCover(VLCMedia *media, double durationHint, double time, BOOL retry,
                          void (^completion)(UIImage *)) {
    SPCoverJob *job = [SPCoverJob new];
    job.media = media;
    job.durationHint = durationHint;
    job.time = time;
    job.retry = retry;
    job.completion = completion;
    [job start];
}

BOOL SPCaptureVideoFrame(VLCMediaPlayer *player, NSString *path, int width, int height) {
    @try {
        if (!player.hasVideoOut) return NO;
        [player saveVideoSnapshotAt:path withWidth:width andHeight:height];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
