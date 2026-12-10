#import "TBPlaybackState.h"
#import <math.h>

static NSNumber *TBFiniteNumber(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? value : nil;
}

@interface TBPlaybackState ()
@property (nonatomic, copy, readwrite) NSString *title, *artist;
@property (nonatomic, readwrite) double duration;
@property (nonatomic, readwrite) BOOL playing;
@property (nonatomic) double anchorPosition, anchorUptime, rate, rawElapsed, rawTimestamp;
@property (nonatomic) BOOL hasSnapshot;
@end

@implementation TBPlaybackState
- (double)positionAtUptime:(double)uptime {
    if (!self.hasSnapshot) return 0;
    double position = self.anchorPosition;
    if (self.playing) position += MAX(0, uptime - self.anchorUptime) * self.rate;
    return MAX(0, self.duration > 0 ? MIN(self.duration, position) : position);
}

- (BOOL)updateInfo:(NSDictionary *)info wallTime:(double)wallTime uptime:(double)uptime {
    NSString *title = [info[@"title"] isKindOfClass:NSString.class] ? info[@"title"] : nil;
    NSString *artist = [info[@"artist"] isKindOfClass:NSString.class] ? info[@"artist"] : @"";
    if (!title.length) {
        BOOL changed = self.title != nil;
        self.title = nil; self.artist = nil; self.duration = 0;
        self.playing = NO; self.hasSnapshot = NO;
        return changed;
    }
    NSNumber *duration = TBFiniteNumber(info[@"duration"]);
    double newDuration = MAX(0, duration.doubleValue);
    BOOL changed = ![title isEqualToString:self.title] || ![artist isEqualToString:self.artist]
                || (newDuration > 0 && self.duration > 0 && fabs(newDuration - self.duration) > 1.5);
    // Learning the duration allows a previously ambiguous lyric lookup to be retried.
    if (!changed && self.duration == 0 && newDuration > 0) changed = YES;
    double position = changed ? 0 : [self positionAtUptime:uptime];
    BOOL wasPlaying = changed ? NO : self.playing;
    if (changed) {
        self.hasSnapshot = NO;
        self.duration = 0;
    }
    self.title = title; self.artist = artist;
    if (duration) self.duration = newDuration;
    NSNumber *playing = TBFiniteNumber(info[@"playing"]);
    NSNumber *rate = TBFiniteNumber(info[@"rate"]);
    BOOL isPlaying = playing ? playing.boolValue : (rate ? rate.doubleValue > 0 : wasPlaying);
    double speed = rate.doubleValue > 0 ? rate.doubleValue : (self.rate > 0 ? self.rate : 1);
    NSNumber *elapsed = TBFiniteNumber(info[@"elapsed"]);
    NSDate *timestamp = [info[@"timestamp"] isKindOfClass:NSDate.class] ? info[@"timestamp"] : nil;
    double stamp = timestamp ? timestamp.timeIntervalSince1970 : 0;
    if (!isfinite(stamp)) stamp = 0;
    BOOL fresh = elapsed && (!self.hasSnapshot || fabs(elapsed.doubleValue - self.rawElapsed) > 0.001
                            || fabs(stamp - self.rawTimestamp) > 0.001);
    if (fresh) {
        position = MAX(0, elapsed.doubleValue);
        // A paused seek is an absolute position, never elapsed + time spent paused.
        if (isPlaying && stamp > 0) position += MAX(0, wallTime - stamp) * speed;
        self.rawElapsed = elapsed.doubleValue;
        self.rawTimestamp = stamp;
        self.hasSnapshot = YES;
    }
    self.anchorPosition = position;
    self.anchorUptime = uptime;
    self.rate = speed;
    self.playing = isPlaying;
    return changed;
}
@end
