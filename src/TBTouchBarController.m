#import "TBTouchBarController.h"
#import "TBPrivate.h"
#import "TBMediaRemote.h"
#import "TBLyrics.h"
#import "TBPlaybackState.h"
#import "TBDiagnostics.h"
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CGEvent.h>

// NX 媒体键码(IOKit/hidsystem/ev_keymap.h 摘录)
enum {
    NX_KEYTYPE_PLAY = 16, NX_KEYTYPE_NEXT = 17, NX_KEYTYPE_PREVIOUS = 18,
};

static NSString * const StripID   = @"com.github.alty.tbl.strip";
static NSString * const PrevID    = @"com.github.alty.tbl.prev";
static NSString * const PlayID    = @"com.github.alty.tbl.play";
static NSString * const NextID    = @"com.github.alty.tbl.next";
static NSString * const LyricsID  = @"com.github.alty.tbl.lyrics";

NS_ASSUME_NONNULL_BEGIN

// 固定尺寸的歌词条容器:系统的 item 布局按顶层视图的 intrinsicContentSize 定宽。
// 文本用 CATextLayer 渲染,超出宽度时来回滚动(marquee)。
@interface TBLyricsContainer : NSView
@property (nonatomic, strong) CATextLayer *textLayer;
@property (nonatomic, strong) NSFont *font;
@property (nonatomic, copy) NSString *currentText;
- (void)setLyricsText:(NSString *)text;
@end
@implementation TBLyricsContainer
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.wantsLayer = YES;
        self.layer.masksToBounds = YES;
        self.textLayer = [CATextLayer layer];
        self.textLayer.contentsScale = 2;   // Touch Bar 屏为 2x
        self.textLayer.anchorPoint = CGPointMake(0, 0.5);
        [self.layer addSublayer:self.textLayer];
        self.font = [NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightRegular];
    }
    return self;
}
- (CGSize)intrinsicContentSize { return CGSizeMake(360, 30); }

- (void)setLyricsText:(NSString *)s {
    if (!s || [s isEqualToString:self.currentText]) return;
    self.currentText = s;
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:s attributes:@{
        NSFontAttributeName: self.font,
        NSForegroundColorAttributeName: NSColor.whiteColor,
    }];
    CGFloat w = ceil(as.size.width) + 4, h = ceil(as.size.height);
    CGFloat barW = self.bounds.size.width, pad = 8;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];   // 换行时禁止隐式动画
    self.textLayer.string = as;
    self.textLayer.bounds = CGRectMake(0, 0, w, h);
    self.textLayer.position = CGPointMake(pad, 15);   // anchor(0,0.5) → 纵向居中
    [self.textLayer removeAnimationForKey:@"marquee"];
    if (w <= barW - pad * 2) {
        // 放得下:水平居中
        self.textLayer.position = CGPointMake((barW - w) / 2, 15);
    } else {
        // 放不下:从左缘滚到露出尾部,再滚回来,循环
        CGFloat travel = w - (barW - pad * 2);
        self.textLayer.position = CGPointMake(pad, 15);
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"position.x"];
        a.fromValue = @(pad);
        a.toValue = @(pad - travel);
        a.duration = MAX(4, travel / 25.0);   // 约 25pt/s,过快看不清
        a.autoreverses = YES;
        a.repeatCount = HUGE_VALF;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [self.textLayer addAnimation:a forKey:@"marquee"];
    }
    [CATransaction commit];
}
@end

@interface TBTouchBarController ()
@property (nonatomic, strong) NSTouchBar *touchBar;
@property (nonatomic, strong) NSCustomTouchBarItem *lyricsItem;
@property (nonatomic, strong) TBLyricsContainer *lyricsView;
@property (nonatomic, strong) TBPlaybackState *playback;
@property (nonatomic, strong) TBLyrics *lyricService;
@property (nonatomic, strong, nullable) TBLyricsRequest *lyricsRequest;
@property (nonatomic, copy, nullable) NSArray<TBLyricLine *> *lines;
@property (nonatomic) BOOL lyricsLoaded, started, registrationPending;
@property (nonatomic) NSUInteger trackRevision, registrationGeneration, registrationAttempts;
@property (nonatomic, copy) NSArray *observers;
@property (nonatomic, strong, nullable) NSCustomTouchBarItem *stripItem;
@end

@implementation TBTouchBarController

- (instancetype)init {
    if ((self = [super init])) {
        _playback = [[TBPlaybackState alloc] init];
        _lyricService = TBLyrics.shared;
    }
    return self;
}

- (void)start {
    if (self.started) return;
    self.started = YES;
    [NSTouchBarItem class]; // 确保链接 AppKit 后私有类别生效
    // 歌词条:[⏮][⏯][⏭][ ——— 歌词 ——— ];收起用左侧系统 ✕ 或再点 ♪
    self.touchBar = [[NSTouchBar alloc] init];
    self.touchBar.templateItems = [NSSet setWithArray:@[
        [self prevItem], [self playItem],
        [self nextItem], self.lyricsItem = [self buildLyricsItem],
    ]];
    self.touchBar.defaultItemIdentifiers = @[PrevID, PlayID, NextID, LyricsID];

    // Control Strip ♪ 注册 + 展开:开机瞬间 DFR 服务可能未就绪导致注册
    // 静默失败,故注册后自检 presence,未生效则重试
    [self registerStripAndPresent];

    [self render:@"未在播放"];
    __weak typeof(self) weakSelf = self;
    NSNotificationCenter *center = NSWorkspace.sharedWorkspace.notificationCenter;
    NSMutableArray *observers = [NSMutableArray array];
    for (NSString *name in @[NSWorkspaceSessionDidBecomeActiveNotification, NSWorkspaceScreensDidWakeNotification]) {
        [observers addObject:[center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *notification) {
                (void)notification;
                [weakSelf registerStripAndPresent];
            }]];
    }
    self.observers = observers;
    [TBMediaRemote.shared startWithHandler:^(NSDictionary *_Nullable info) {
        [weakSelf onNowPlaying:info];
    }];
}

- (void)stop {
    self.started = NO;
    self.registrationGeneration++;
    self.registrationPending = NO;
    self.trackRevision++;
    [self.lyricsRequest cancel];
    self.lyricsRequest = nil;
    [TBMediaRemote.shared stop];
    for (id token in self.observers) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:token];
    self.observers = @[];
    if (self.stripItem) {
        tbl_DFRSetControlStripPresence(StripID, NO);
        [NSTouchBarItem removeSystemTrayItem:self.stripItem];
        self.stripItem = nil;
    }
    if (self.touchBar && [NSTouchBar respondsToSelector:@selector(dismissSystemModalTouchBar:)])
        [NSTouchBar dismissSystemModalTouchBar:self.touchBar];
}

/// Only one registration retry chain may be active.
- (void)registerStripAndPresent {
    if (!self.started) return;
    if (!self.stripItem) {
        self.stripItem = [[NSCustomTouchBarItem alloc] initWithIdentifier:StripID];
        self.stripItem.view = [NSButton buttonWithTitle:@"♪" target:self action:@selector(presentLyrics:)];
        [NSTouchBarItem addSystemTrayItem:self.stripItem];
    }
    tbl_DFRSetControlStripPresence(StripID, YES);
    [self presentLyrics:nil];
    BOOL present = tbl_DFRGetControlStripPresence ? tbl_DFRGetControlStripPresence(StripID) : YES;
    if (present) { self.registrationAttempts = 0; return; }
    if (self.registrationPending || self.registrationAttempts >= 30) return;
    self.registrationPending = YES;
    self.registrationAttempts++;
    NSUInteger generation = self.registrationGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || !self.started || generation != self.registrationGeneration) return;
        self.registrationPending = NO;
        [self registerStripAndPresent];
    });
}

#pragma mark - Touch Bar item 组装

- (NSButtonTouchBarItem *)prevItem {
    return [NSButtonTouchBarItem buttonTouchBarItemWithIdentifier:PrevID
        title:@"⏮" target:self action:@selector(prevTrack:)];
}
- (NSButtonTouchBarItem *)playItem {
    return [NSButtonTouchBarItem buttonTouchBarItemWithIdentifier:PlayID
        title:@"⏯" target:self action:@selector(togglePlay:)];
}
- (NSButtonTouchBarItem *)nextItem {
    return [NSButtonTouchBarItem buttonTouchBarItemWithIdentifier:NextID
        title:@"⏭" target:self action:@selector(nextTrack:)];
}
- (NSCustomTouchBarItem *)buildLyricsItem {
    NSCustomTouchBarItem *item = [[NSCustomTouchBarItem alloc] initWithIdentifier:LyricsID];
    TBLyricsContainer *container = [[TBLyricsContainer alloc]
        initWithFrame:NSMakeRect(0, 0, 360, 30)];
    self.lyricsView = container;
    item.view = container;
    return item;
}

- (void)presentLyrics:(nullable id)sender {
    (void)sender;
    if (self.touchBar) [NSTouchBar presentSystemModalTouchBar:self.touchBar systemTrayItemIdentifier:StripID];
}

#pragma mark - 播放控制(MRMediaRemoteSendCommand,HID 媒体键兜底)

// MRCommand 枚举(LyricsX mediaremote-adapter-framework 同款):
// kMRPlay=0 kMRPause=1 kMRTogglePlayPause=2 kMRNextTrack=4 kMRPreviousTrack=5
// 注意:HID 媒体键(16/17-20)对网易云的切歌无效,必须走 SendCommand。
static void postMediaKey(int key) {
    for (int down = 1; down >= 0; down--) {
        NSEvent *e = [NSEvent otherEventWithType:NSEventTypeSystemDefined
                                        location:NSZeroPoint modifierFlags:0
                                       timestamp:0 windowNumber:0 context:nil
                                         subtype:8
                                           data1:(key << 16) | ((down ? 0xA : 0xB) << 8)
                                           data2:-1];
        if (e.CGEvent) CGEventPost(kCGHIDEventTap, e.CGEvent);
    }
}
- (void)sendOrKey:(int)cmd key:(int)key {
    if (![TBMediaRemote sendCommand:cmd]) postMediaKey(key);
}
- (void)togglePlay:(id)sender { (void)sender; [self sendOrKey:2 key:NX_KEYTYPE_PLAY];   }
- (void)nextTrack:(id)sender  { (void)sender; [self sendOrKey:4 key:NX_KEYTYPE_NEXT];   }
- (void)prevTrack:(id)sender  { (void)sender; [self sendOrKey:5 key:NX_KEYTYPE_PREVIOUS]; }

#pragma mark - 播放信息 → 歌词同步

- (void)onNowPlaying:(NSDictionary *)info {
    BOOL wasPlaying = self.playback.playing;
    BOOL changed = [self.playback updateInfo:info wallTime:NSDate.date.timeIntervalSince1970
                                    uptime:NSProcessInfo.processInfo.systemUptime];
    if (changed) {
        TBLog(@"now playing: %@ — %@ duration=%.3f", self.playback.title, self.playback.artist, self.playback.duration);
        self.trackRevision++;
        [self.lyricsRequest cancel];
        self.lyricsRequest = nil;
        self.lines = nil;
        self.lyricsLoaded = NO;
        if (self.playback.title.length) {
            [self fetchLyrics];
            [self presentLyrics:nil];
        }
    } else if (!wasPlaying && self.playback.playing) {
        [self presentLyrics:nil];
    }
    [self refreshLine];
}

- (void)fetchLyrics {
    if (!self.playback.title.length) return;
    NSUInteger revision = self.trackRevision;
    __weak typeof(self) weakSelf = self;
    self.lyricsRequest = [self.lyricService lyricsForTitle:self.playback.title artist:self.playback.artist
        duration:self.playback.duration completion:^(NSArray<TBLyricLine *> *_Nullable lines) {
        typeof(self) self = weakSelf;
        // The revision also rejects an old A result after A → B → A.
        if (!self || revision != self.trackRevision) return;
        self.lyricsRequest = nil;
        self.lyricsLoaded = YES;
        self.lines = lines;
        [self refreshLine];
    }];
}

- (void)refreshLine {
    if (!self.playback.title.length) { [self render:@"未在播放"]; return; }
    NSString *songLabel = self.playback.artist.length
        ? [NSString stringWithFormat:@"%@ — %@", self.playback.title, self.playback.artist] : self.playback.title;
    if (!self.lines.count) {
        [self render:[NSString stringWithFormat:@"🎵 %@ · %@", songLabel,
                      self.lyricsLoaded ? @"暂无可靠歌词" : @"查词中…"]];
        return;
    }
    double position = [self.playback positionAtUptime:NSProcessInfo.processInfo.systemUptime] + 0.15;
    NSUInteger low = 0, high = self.lines.count;
    while (low < high) {
        NSUInteger middle = low + (high - low) / 2;
        if (self.lines[middle].time <= position) low = middle + 1;
        else high = middle;
    }
    NSString *text = low > 0 ? self.lines[low - 1].text : @"♪";
    [self render:[NSString stringWithFormat:@"  %@  ", text]];
}

- (void)render:(NSString *)text {
    [self.lyricsView setLyricsText:text];
}


@end

NS_ASSUME_NONNULL_END
