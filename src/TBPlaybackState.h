#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
/// Main-thread state. Wall time interprets MediaRemote timestamps; uptime advances playback.
@interface TBPlaybackState : NSObject
@property (nonatomic, copy, readonly, nullable) NSString *title;
@property (nonatomic, copy, readonly, nullable) NSString *artist;
@property (nonatomic, readonly) double duration;
@property (nonatomic, readonly) BOOL playing;
- (BOOL)updateInfo:(nullable NSDictionary *)info wallTime:(double)wallTime uptime:(double)uptime;
- (double)positionAtUptime:(double)uptime;
@end
NS_ASSUME_NONNULL_END
