#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface TBLyricLine : NSObject
@property (nonatomic, readonly) double time;
@property (nonatomic, copy, readonly) NSString *text;
- (instancetype)initWithTime:(double)time text:(NSString *)text;
@end

@interface TBLRCParser : NSObject
+ (nullable NSArray<TBLyricLine *> *)parse:(NSString *)lrc;
@end
NS_ASSUME_NONNULL_END
