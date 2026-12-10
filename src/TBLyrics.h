#pragma once
#import <Foundation/Foundation.h>
#import "TBLRCParser.h"

NS_ASSUME_NONNULL_BEGIN
typedef void (^TBLyricsCallback)(NSArray<TBLyricLine *> *_Nullable lines);

@interface TBLyricsRequest : NSObject
/// Cancellation suppresses the callback and cancels outstanding network tasks.
- (void)cancel;
@end

@interface TBLyrics : NSObject
+ (instancetype)shared;
/// Dependency injection for offline tests; nil history path disables local history.
- (instancetype)initWithSession:(NSURLSession *)session historyPath:(nullable NSString *)historyPath;
/// Main-thread API. Completes once on the main thread within 25s, unless cancelled.
/// nil means no sufficiently reliable timed lyrics were found (including network failure).
- (TBLyricsRequest *)lyricsForTitle:(NSString *)title artist:(nullable NSString *)artist
                          duration:(double)duration completion:(TBLyricsCallback)completion;
@end
NS_ASSUME_NONNULL_END
