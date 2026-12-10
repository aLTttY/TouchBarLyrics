#import "TBMediaRemote.h"
#import <AppKit/AppKit.h>
#import <dlfcn.h>

// ---- MediaRemote 私有函数类型 ----
typedef void (*MRGetNowPlayingInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef _Nullable));
typedef void (*MRRegisterNotificationsFn)(dispatch_queue_t);
typedef void (*MRGetPlayingFn)(dispatch_queue_t, void (^)(Boolean));

NS_ASSUME_NONNULL_BEGIN

@interface TBMediaRemote ()
@property (nonatomic, copy, nullable) TBNowPlayingHandler handler;
@property (nonatomic, strong, nullable) NSTimer *timer;
@property (nonatomic, copy) NSArray *observers;
@property (nonatomic) BOOL polling;
@property (nonatomic) NSUInteger generation;
@end

NS_ASSUME_NONNULL_END

// NowPlaying info 字典键(MediaRemote 导出的全局 CFStringRef 变量,经 dlsym 解引用)
static NSString *kTitle, *kArtist, *kAlbum, *kElapsed, *kDuration, *kRate, *kTimestamp;
// 函数指针
static MRGetNowPlayingInfoFn mrGetInfo;
static MRRegisterNotificationsFn mrRegister;
static MRGetPlayingFn mrGetPlaying;
// Sonoma 签名:bool MRMediaRemoteSendCommand(int command, id userInfo)
static BOOL (*mrSendCommand)(int, id) = NULL;

@implementation TBMediaRemote

+ (nullable instancetype)shared {
    static TBMediaRemote *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [[TBMediaRemote alloc] init];
    });
    return s;
}

- (nullable instancetype)init {
    self = [super init];
    if (!self) return nil;
    // 解析全局 CFStringRef 变量:dlsym 拿到的是变量的地址,需解引用
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!h) return nil;
    #define TB_KEY(dst, sym) do { \
        CFStringRef *p = (CFStringRef *)dlsym(h, sym); \
        dst = p ? (__bridge NSString *)*p : nil; \
    } while (0)
    TB_KEY(kTitle,   "kMRMediaRemoteNowPlayingInfoTitle");
    TB_KEY(kArtist,  "kMRMediaRemoteNowPlayingInfoArtist");
    TB_KEY(kAlbum,   "kMRMediaRemoteNowPlayingInfoAlbum");
    TB_KEY(kElapsed, "kMRMediaRemoteNowPlayingInfoElapsedTime");
    TB_KEY(kDuration,"kMRMediaRemoteNowPlayingInfoDuration");
    TB_KEY(kRate,    "kMRMediaRemoteNowPlayingInfoPlaybackRate");
    TB_KEY(kTimestamp,"kMRMediaRemoteNowPlayingInfoTimestamp");
    #undef TB_KEY
    mrGetInfo     = (MRGetNowPlayingInfoFn)dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    mrRegister    = (MRRegisterNotificationsFn)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    mrGetPlaying  = (MRGetPlayingFn)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    if (!mrGetInfo || !mrRegister || !kTitle) return nil;
    return self;
}

- (void)startWithHandler:(TBNowPlayingHandler)handler {
    NSAssert(NSThread.isMainThread, @"MediaRemote must start on the main thread");
    [self stop];
    self.handler = handler;
    mrRegister(dispatch_get_main_queue());
    NSMutableArray *observers = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSString *name in @[
            @"MRMediaRemoteNowPlayingInfoDidChangeNotification",
            @"MRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
            @"MRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
        [observers addObject:[NSNotificationCenter.defaultCenter addObserverForName:name object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *notification) {
                (void)notification;
                [weakSelf pollNow];
            }]];
    }
    self.observers = observers;
    self.timer = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        [weakSelf pollNow];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
    [self pollNow];
}

- (void)stop {
    NSAssert(NSThread.isMainThread, @"MediaRemote must stop on the main thread");
    [self.timer invalidate];
    self.timer = nil;
    for (id token in self.observers) [NSNotificationCenter.defaultCenter removeObserver:token];
    self.observers = @[];
    self.handler = nil;
    self.polling = NO;
    self.generation++;
}

- (void)pollNow {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self pollNow]; });
        return;
    }
    if (!self.handler || self.polling) return;
    self.polling = YES;
    NSUInteger generation = ++self.generation;
    // Private frameworks can fail to invoke their callback; allow the next poll to recover.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.polling && self.generation == generation) {
            self.polling = NO;
            self.generation++;
        }
    });
    mrGetInfo(dispatch_get_main_queue(), ^(CFDictionaryRef _Nullable rawInfo) {
        if (generation != self.generation || !self.handler) return;
        NSDictionary *info = (__bridge NSDictionary *)rawInfo;
        if (![info isKindOfClass:NSDictionary.class]) info = @{};
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        // Exported symbols can disappear independently. Validate values before forwarding.
        NSArray *keys = @[kTitle ?: @"", kArtist ?: @"", kAlbum ?: @"", kElapsed ?: @"",
                          kDuration ?: @"", kRate ?: @"", kTimestamp ?: @""];
        NSArray *names = @[@"title", @"artist", @"album", @"elapsed", @"duration", @"rate", @"timestamp"];
        for (NSUInteger i = 0; i < keys.count; i++) {
            id value = info[keys[i]];
            Class expected = i < 3 ? NSString.class : (i == 6 ? NSDate.class : NSNumber.class);
            if ([value isKindOfClass:expected]) out[names[i]] = value;
        }
        BOOL hasTitle = [out[@"title"] length] > 0;
        if (mrGetPlaying && hasTitle) {
            mrGetPlaying(dispatch_get_main_queue(), ^(Boolean playing) {
                out[@"playing"] = @(playing);
                [self deliver:out generation:generation];
            });
        } else {
            if (hasTitle && out[@"rate"]) out[@"playing"] = @([out[@"rate"] doubleValue] > 0);
            [self deliver:out generation:generation];
        }
    });
}

- (void)deliver:(NSDictionary *)out generation:(NSUInteger)generation {
    if (generation != self.generation || !self.handler) return;
    self.polling = NO;
    self.handler([out[@"title"] length] ? [out copy] : nil);
}

+ (BOOL)sendCommand:(int)command {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if (h) mrSendCommand = (BOOL (*)(int, id))dlsym(h, "MRMediaRemoteSendCommand");
    });
    if (!mrSendCommand) return NO;
    return mrSendCommand(command, nil) ? YES : NO;
}

@end
