#import <AppKit/AppKit.h>
#import <sqlite3.h>
#import <float.h>
#import "TBLyrics.h"
#import "TBLRCParser.h"
#import "TBTrackMatcher.h"
#import "TBPlaybackState.h"
#import "TBTouchBarController.h"

static NSUInteger checks, failures;
static void Check(BOOL condition, NSString *message) {
    checks++;
    if (!condition) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
}
static void Near(double actual, double expected, NSString *message) {
    Check(fabs(actual - expected) < 0.01, [NSString stringWithFormat:@"%@ (%.3f vs %.3f)", message, actual, expected]);
}
static BOOL Wait(BOOL (^condition)(void), double timeout) {
    double deadline = NSProcessInfo.processInfo.systemUptime + timeout;
    while (!condition() && NSProcessInfo.processInfo.systemUptime < deadline)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return condition();
}
static void Drain(void) { Wait(^BOOL { return NO; }, 0.05); }
static NSDictionary *Info(NSString *title, NSString *artist, double elapsed, BOOL playing, double stamp) {
    return @{@"title": title, @"artist": artist, @"elapsed": @(elapsed), @"duration": @180,
             @"playing": @(playing), @"rate": @1, @"timestamp": [NSDate dateWithTimeIntervalSince1970:stamp]};
}

static void TestParserAndMatching(void) {
    NSArray<TBLyricLine *> *lines = [TBLRCParser parse:@"[ar:artist]\n[00:20.5][00:30.050] chorus\n[00:01:125] first\n[00:02]\n[00:99]bad"];
    Check(lines.count == 4, @"LRC parses repeated timestamps, ignores metadata and invalid seconds");
    Near(lines[0].time, 1.125, @"millisecond timestamp");
    Check([lines[1].text isEqualToString:@"♪"], @"blank timed line clears the old text");
    Near(lines[2].time, 20.5, @"fractional seconds");
    Near(lines[3].time, 30.05, @"second timestamp expands to a second line");
    Check([[TBLRCParser parse:@"[123:00] long"] firstObject].time == 7380, @"three digit minutes");
    Check([TBLRCParser parse:@"plain text"] == nil, @"untimed lyric is not accepted as synced lyrics");
    Check([TBLRCParser parse:(id)NSNull.null] == nil, @"invalid LRC type is safe");
    Check(TBTrackMatchScore(@"晴天", @"周杰伦", 269, @"晴天", @[@"周杰伦"], 269.5) < DBL_MAX, @"exact recording accepted");
    Check(TBTrackMatchScore(@"晴天", @"周杰伦", 269, @"雨天", @[@"周杰伦"], 269) == DBL_MAX, @"wrong title rejected");
    Check(TBTrackMatchScore(@"晴天", @"周杰伦", 269, @"晴天", @[@"其他歌手"], 269) == DBL_MAX, @"cover rejected");
    for (NSString *version in @[@"Live", @"Remix", @"伴奏", @"加速版", @"Cover"]) {
        Check(TBTrackMatchScore(@"晴天", @"周杰伦", 269, [NSString stringWithFormat:@"晴天 (%@)", version], @[@"周杰伦"], 269) == DBL_MAX,
              [NSString stringWithFormat:@"%@ cannot be silently selected", version]);
    }
    Check(TBTrackMatchScore(@"晴天 (Live)", @"周杰伦", 269, @"晴天（LIVE）", @[@"周杰伦"], 269) < DBL_MAX, @"requested Live recording accepted");
    Check(TBTrackMatchScore(@"晴天", @"周杰伦", 269, @"晴天", @[@"周杰伦"], 200) == DBL_MAX, @"different duration rejected");
    Check(TBTrackMatchScore(@"晴天", @"周杰伦", 269, @"晴天", @[@"周杰伦"], 0) == DBL_MAX, @"missing candidate duration rejected when duration is known");
    Check(TBTrackMatchScore(@"晴天", nil, 0, @"晴天", @[], 0) == DBL_MAX, @"a title alone is insufficient");
    Check(TBTrackMatchScore(@"歌", @"A / B", 180, @"歌", @[@"B", @"A"], 180) < DBL_MAX, @"joint artists ignore order");
    Check(TBTrackMatchScore(@"百变酒精", @"法老", 223.424, @"上学威龙", @[@"法老"], 223.364) == DBL_MAX,
          @"reported bug: 百变酒精 cannot select 上学威龙 even with identical artist and duration");
    Check(TBTrackMatchScore(@"歌", @"A", 180, @"歌", @[@"AB"], 180) == DBL_MAX, @"artist substring is not an identity match");
    Check(TBTrackMatchScore(@"九九八十一", @"洛天依Official", 282.5404375, @"九九八十一", @[@"洛天依Official", @"乐正绫"], 282.488) < DBL_MAX,
          @"real case: single MediaRemote singer matches a timed collaboration");
    Check(TBTrackMatchScore(@"是你的心里有愧", @"格雷西西西", 180, @"是你的心里有愧", @[@"格雷西西西", @"邦邦"], 180) < DBL_MAX,
          @"real log: reducing displayed credits does not lose the song");
    Check(TBTrackMatchScore(@"歌", @"A", 0, @"歌", @[@"A", @"B"], 180) == DBL_MAX, @"partial artists need duration evidence");
    Check(TBTrackMatchScore(@"歌", @"A", 180, @"歌", @[@"A", @"B"], 183) == DBL_MAX, @"partial artists use a tighter duration tolerance");
    Check(TBTrackMatchScore(@"歌", @"A / B", 180, @"歌", @[@"A"], 180) == DBL_MAX, @"candidate cannot drop an explicitly requested singer");
    Check(TBTrackMatchScore(@"歌", @"A", 180, @"歌 (Live)", @[@"A", @"B"], 180) == DBL_MAX, @"partial artist support preserves version rejection");
    NSString *reason = nil;
    TBTrackMatchScoreWithReason(@"歌", @"A", 180, @"歌", @[@"B"], 180, &reason);
    Check([reason isEqualToString:@"artist"], @"diagnostics identify an artist mismatch");
}

static void TestPlayback(void) {
    TBPlaybackState *state = [TBPlaybackState new];
    Check([state updateInfo:Info(@"A", @"one", 10, YES, 995) wallTime:1000 uptime:100], @"initial track starts a lookup");
    Near([state positionAtUptime:102], 17, @"initial timestamp extrapolation");
    [state updateInfo:Info(@"A", @"one", 10, NO, 995) wallTime:1002 uptime:102];
    Near([state positionAtUptime:200], 17, @"pause freezes position despite stale rate");
    [state updateInfo:Info(@"A", @"one", 30, NO, 1005) wallTime:1020 uptime:120];
    Near([state positionAtUptime:130], 30, @"paused seek never adds time since timestamp");
    [state updateInfo:Info(@"A", @"one", 30, YES, 1005) wallTime:1050 uptime:150];
    Near([state positionAtUptime:152], 32, @"resume from unchanged snapshot excludes paused time");
    [state updateInfo:Info(@"A", @"one", 30, NO, 1005) wallTime:1052 uptime:152];
    [state updateInfo:Info(@"A", @"one", 50, YES, 1060) wallTime:1060 uptime:160];
    Near([state positionAtUptime:161], 51, @"fresh seek on resume is not overwritten by old position");
    Check([state updateInfo:Info(@"A", @"two", 0, YES, 1061) wallTime:1061 uptime:161], @"same title different artist is a new track");
    Near([state positionAtUptime:162], 1, @"new track clears old clock");
    NSMutableDictionary *info = [Info(@"A", @"two", 0, YES, 1061) mutableCopy];
    info[@"duration"] = @240;
    Check([state updateInfo:info wallTime:1062 uptime:162], @"same title and artist with a different duration is a new recording");
    info[@"elapsed"] = @(NAN); info[@"duration"] = @(NAN);
    [state updateInfo:info wallTime:1063 uptime:163];
    Check(isfinite([state positionAtUptime:164]), @"nonfinite metadata cannot poison the clock");
    Check([state updateInfo:nil wallTime:1070 uptime:170], @"player disappearance clears the track");
    Near([state positionAtUptime:171], 0, @"empty state clears playback position");
    TBPlaybackState *unknown = [TBPlaybackState new];
    [unknown updateInfo:@{@"title": @"A", @"artist": @"one"} wallTime:1000 uptime:100];
    Check([unknown updateInfo:Info(@"A", @"one", 0, YES, 1000) wallTime:1000 uptime:100], @"late duration retries ambiguous lookup");
}

// All HTTP tests use this protocol. No actual provider traffic is sent by the test suite.
@interface MockProtocol : NSURLProtocol
@end
static NSDictionary *(^mockHandler)(NSURLRequest *);
static NSUInteger requestCount, stopCount;
@implementation MockProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { (void)request; return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    NSDictionary *reply;
    @synchronized (MockProtocol.class) { requestCount++; reply = mockHandler(self.request); }
    if ([reply[@"hold"] boolValue]) return;
    if (reply[@"error"]) { [self.client URLProtocol:self didFailWithError:reply[@"error"]]; return; }
    NSInteger status = reply[@"status"] ? [reply[@"status"] integerValue] : 200;
    NSData *data = reply[@"raw"] ?: [NSJSONSerialization dataWithJSONObject:reply[@"json"] ?: @{}
        options:NSJSONWritingFragmentsAllowed error:NULL];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:status
        HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type": @"application/json"}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:data];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading { @synchronized (MockProtocol.class) { stopCount++; } }
@end
static NSUInteger Requests(void) { @synchronized (MockProtocol.class) { return requestCount; } }
static NSDictionary *Query(NSURLRequest *request) {
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO].queryItems)
        query[item.name] = item.value ?: @"";
    return query;
}
static TBLyrics *Service(NSString *historyPath, NSDictionary *(^handler)(NSURLRequest *)) {
    @synchronized (MockProtocol.class) { mockHandler = [handler copy]; requestCount = 0; stopCount = 0; }
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.protocolClasses = @[MockProtocol.class];
    return [[TBLyrics alloc] initWithSession:[NSURLSession sessionWithConfiguration:configuration] historyPath:historyPath];
}
static NSDictionary *Song(NSNumber *identifier, NSString *title, NSString *artist, double duration) {
    return @{@"id": identifier, @"name": title, @"artists": @[@{@"name": artist}], @"duration": @(duration * 1000)};
}
static NSDictionary *SearchReply(NSArray *songs) { return @{@"json": @{@"code": @200, @"result": @{@"songs": songs}}}; }
static NSDictionary *LyricReply(NSString *text) { return @{@"json": @{@"code": @200, @"lrc": @{@"lyric": text}}}; }
static NSArray *Lookup(TBLyrics *service, NSString *title, NSString *artist, double duration, double timeout) {
    __block BOOL done = NO;
    __block NSArray *result;
    __block NSUInteger callbacks = 0;
    TBLyricsRequest *request = [service lyricsForTitle:title artist:artist duration:duration completion:^(NSArray *lines) {
        Check(NSThread.isMainThread, @"lookup callback is on the main thread");
        callbacks++; result = lines; done = YES;
    }];
    BOOL completed = Wait(^BOOL { return done; }, timeout);
    Check(completed, @"lookup completes within the expected bound");
    if (!completed) [request cancel];
    Drain();
    Check(callbacks == 1, @"lookup completes exactly once");
    return result;
}

static void TestNetworkAndCache(void) {
    NSString *title = @"A&B + #中文";
    __block BOOL queryOK = NO, exactID = NO;
    TBLyrics *service = Service(nil, ^NSDictionary *(NSURLRequest *request) {
        if ([request.URL.path containsString:@"search"]) {
            queryOK = [Query(request)[@"s"] isEqualToString:[title stringByAppendingString:@" Artist"]]
                && ![request.URL.absoluteString containsString:@"+"];
            return SearchReply(@[Song(@1, @"wrong", @"Artist", 180), Song(@2, title, @"Other", 180),
                Song(@3, [title stringByAppendingString:@" (Live)"], @"Artist", 180),
                Song(@4, title, @"Artist", 250), Song(@5, title, @"Artist", 180)]);
        }
        exactID = [Query(request)[@"id"] isEqualToString:@"5"];
        return LyricReply(@"[00:00]correct");
    });
    NSArray *lines = Lookup(service, title, @"Artist", 180, 2);
    Check([[(TBLyricLine *)lines.firstObject text] isEqualToString:@"correct"], @"matching result is displayed");
    Check(queryOK, @"query preserves ampersand, plus, hash and Unicode without injection");
    Check(exactID && Requests() == 2, @"only the correct recording is fetched");
    NSUInteger before = Requests();
    Lookup(service, title, @"Artist", 180, 1);
    Check(Requests() == before, @"successful lyrics are cached");
    Check(Lookup(service, title, @"Artist", 240, 2) == nil, @"a different recording cannot reuse the cache");
    Check(Requests() > before, @"duration participates in cache identity");

    service = Service(nil, ^NSDictionary *(NSURLRequest *request) {
        if ([request.URL.path containsString:@"search"]) return SearchReply(@[Song(@10, @"Song", @"Artist", 180), Song(@11, @"Song", @"Artist", 181)]);
        return LyricReply([Query(request)[@"id"] isEqualToString:@"10"] ? @"" : @"[00:00]second candidate");
    });
    Check(Lookup(service, @"Song", @"Artist", 180, 2) != nil, @"missing lyrics on one matching ID tries the next matching candidate");

    __block BOOL qqID = NO;
    service = Service(nil, ^NSDictionary *(NSURLRequest *request) {
        if ([request.URL.host isEqualToString:@"music.163.com"])
            return [request.URL.path containsString:@"search"] ? SearchReply(@[Song(@1, @"Song", @"Artist", 180)]) : LyricReply(@"");
        if ([request.URL.path containsString:@"search"]) return @{@"json": @{@"code": @0, @"data": @{@"song": @{@"list": @[
            @{@"songmid": @"mid&x=1", @"songname": @"Song", @"singer": @[@{@"name": @"Artist"}], @"interval": @180}]}}}};
        qqID = [Query(request)[@"songmid"] isEqualToString:@"mid&x=1"] && Query(request)[@"x"] == nil;
        return @{@"json": @{@"code": @0, @"lyric": [[@"[00:00]QQ lyric" dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]}};
    });
    lines = Lookup(service, @"Song", @"Artist", 180, 2);
    Check([[(TBLyricLine *)lines.firstObject text] isEqualToString:@"QQ lyric"] && qqID, @"QQ fallback validates identity and decodes base64");

    for (NSDictionary *reply in @[
        @{@"json": NSNull.null}, @{@"json": @[@1, @2]}, @{@"json": @{@"result": NSNull.null, @"data": @[@1]}},
        @{@"json": @{@"result": @{@"songs": @[@1, NSNull.null, @{@"id": NSNull.null}]}, @"data": @{@"song": @{@"list": @[@1]}}}},
        @{@"raw": [@"not JSON" dataUsingEncoding:NSUTF8StringEncoding]},
        @{@"status": @500, @"json": @{@"result": @{@"songs": @[Song(@1, @"Song", @"Artist", 180)]}}},
        @{@"error": [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil]}]) {
        service = Service(nil, ^NSDictionary *(NSURLRequest *request) { (void)request; return reply; });
        Check(Lookup(service, @"Song", @"Artist", 180, 2) == nil, @"malformed response or HTTP/network failure terminates safely");
    }
    service = Service(nil, ^NSDictionary *(NSURLRequest *request) {
        (void)request; return SearchReply(@[Song(@1, @"Song", @"A", 180), Song(@2, @"Song", @"B", 180)]);
    });
    Check(Lookup(service, @"Song", nil, 180, 2) == nil, @"ambiguous same-name candidates without an artist are rejected");
}

static void Insert(sqlite3 *db, NSDictionary *song, int playtime) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:song options:0 error:NULL];
    sqlite3_stmt *statement = NULL;
    sqlite3_prepare_v2(db, "INSERT INTO historyTracks VALUES (?, ?)", -1, &statement, NULL);
    sqlite3_bind_int(statement, 1, playtime);
    sqlite3_bind_text(statement, 2, data.bytes, (int)data.length, SQLITE_TRANSIENT);
    Check(sqlite3_step(statement) == SQLITE_DONE, @"history fixture inserted");
    sqlite3_finalize(statement);
}
static void TestHistory(void) {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [directory stringByAppendingPathComponent:@"history.sqlite3"];
    sqlite3 *db = NULL;
    sqlite3_open(path.fileSystemRepresentation, &db);
    sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE historyTracks(playtime INTEGER, jsonStr TEXT)", NULL, NULL, NULL);
    Insert(db, Song(@11, @"Song", @"Artist", 180), 1);
    Insert(db, Song(@22, @"Song", @"Wrong Artist", 180), 2);
    Insert(db, Song(@33, @"Song", @"Artist", 250), 3);
    NSMutableDictionary *actualTrack = [Song(@1488990357, @"百变酒精", @"法老", 223.364) mutableCopy];
    actualTrack[@"id"] = @"1488990357";
    Insert(db, actualTrack, 4);
    __block BOOL actualID = NO;
    TBLyrics *actualService = Service(path, ^NSDictionary *(NSURLRequest *request) {
        actualID = [Query(request)[@"id"] isEqualToString:@"1488990357"];
        return LyricReply(@"[00:00]correct track");
    });
    Check(Lookup(actualService, @"百变酒精", @"法老", 223.42403125, 2) != nil && actualID && Requests() == 1,
          @"reported bug: real string ID and duration select 百变酒精 directly from history");
    NSMutableDictionary *collaboration = [Song(@404543406, @"九九八十一", @"洛天依Official", 282.488) mutableCopy];
    collaboration[@"id"] = @"404543406";
    collaboration[@"artists"] = @[@{@"name": @"洛天依Official"}, @{@"name": @"乐正绫"}];
    Insert(db, collaboration, 5);
    __block BOOL collaborationID = NO;
    TBLyrics *collaborationService = Service(path, ^NSDictionary *(NSURLRequest *request) {
        collaborationID = [Query(request)[@"id"] isEqualToString:@"404543406"];
        return LyricReply(@"[00:00]collaboration");
    });
    Check(Lookup(collaborationService, @"九九八十一", @"洛天依Official", 282.5404375, 2) != nil && collaborationID && Requests() == 1,
          @"single system singer resolves full-credit collaboration directly through history ID");
    __block BOOL exactID = NO;
    TBLyrics *service = Service(path, ^NSDictionary *(NSURLRequest *request) {
        exactID = [Query(request)[@"id"] isEqualToString:@"11"];
        return LyricReply(@"[00:00]history");
    });
    Check(Lookup(service, @"Song", @"Artist", 180, 2) != nil && exactID && Requests() == 1,
          @"read-only history sees WAL and rejects newer wrong artists/versions");
    service = Service(path, ^NSDictionary *(NSURLRequest *request) {
        if ([request.URL.path containsString:@"search"]) return SearchReply(@[Song(@44, @"Song", @"New Artist", 180)]);
        return LyricReply(@"[00:00]search");
    });
    Check(Lookup(service, @"Song", @"New Artist", 180, 2) != nil && Requests() == 2, @"wrong history ID cannot preempt a correct search match");
    service = Service(path, ^NSDictionary *(NSURLRequest *request) {
        return [request.URL.path containsString:@"search"] ? SearchReply(@[]) : LyricReply(@"[00:00]late history");
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        Insert(db, Song(@55, @"Late", @"Artist", 180), 4);
    });
    Check(Lookup(service, @"Late", @"Artist", 180, 4) != nil, @"one bounded retry can discover a delayed history write");
    service = Service([directory stringByAppendingPathComponent:@"missing.sqlite3"], ^NSDictionary *(NSURLRequest *request) {
        (void)request; return SearchReply(@[]);
    });
    Check(Lookup(service, @"Missing", @"Artist", 180, 4) == nil, @"missing history database terminates after bounded fallback");
    sqlite3_close(db);
    [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];
}

@interface TBTouchBarController (TestAccess)
- (void)onNowPlaying:(NSDictionary *)info;
@end
@interface FakeRequest : TBLyricsRequest
@property (nonatomic) BOOL cancelled;
@end
@implementation FakeRequest
- (void)cancel { self.cancelled = YES; }
@end
@interface FakeService : TBLyrics
@property (nonatomic, strong) NSMutableArray *callbacks, *requests;
@end
@implementation FakeService
- (instancetype)init { if ((self = [super init])) { _callbacks = [NSMutableArray array]; _requests = [NSMutableArray array]; } return self; }
- (TBLyricsRequest *)lyricsForTitle:(NSString *)title artist:(NSString *)artist duration:(double)duration completion:(TBLyricsCallback)completion {
    (void)title; (void)artist; (void)duration;
    FakeRequest *request = [FakeRequest new];
    [self.callbacks addObject:[completion copy]]; [self.requests addObject:request];
    return request;
}
@end
@interface TestController : TBTouchBarController
@property (nonatomic, copy) NSString *rendered;
@end
@implementation TestController
- (void)render:(NSString *)text { self.rendered = text; }
- (void)presentLyrics:(id)sender { (void)sender; }
@end
static void TestControllerSwitches(void) {
    TestController *controller = [TestController new];
    FakeService *service = [FakeService new];
    [controller setValue:service forKey:@"lyricService"];
    [controller onNowPlaying:Info(@"A", @"one", 0, YES, NSDate.date.timeIntervalSince1970)];
    [controller onNowPlaying:Info(@"B", @"one", 0, YES, NSDate.date.timeIntervalSince1970)];
    Check(service.requests.count == 2 && [(FakeRequest *)service.requests[0] cancelled], @"switching during a pending lookup cancels A and immediately requests B");
    ((TBLyricsCallback)service.callbacks[0])(@[[[TBLyricLine alloc] initWithTime:0 text:@"OLD A"]]);
    Check([controller.rendered containsString:@"B"] && ![controller.rendered containsString:@"OLD"], @"late callback for A cannot replace B");
    [controller onNowPlaying:Info(@"A", @"one", 0, YES, NSDate.date.timeIntervalSince1970)];
    ((TBLyricsCallback)service.callbacks[0])(@[[[TBLyricLine alloc] initWithTime:0 text:@"OLD A"]]);
    Check(![controller.rendered containsString:@"OLD"], @"A to B to A rejects a stale same-title callback");
    ((TBLyricsCallback)service.callbacks[2])(@[[[TBLyricLine alloc] initWithTime:0 text:@"NEW A"]]);
    Check([controller.rendered containsString:@"NEW A"], @"current generation can complete normally");
    [controller onNowPlaying:Info(@"A", @"two", 0, YES, NSDate.date.timeIntervalSince1970)];
    Check(service.requests.count == 4, @"same title different artist triggers a new lookup");
    ((TBLyricsCallback)service.callbacks[3])(nil);
    Check([controller.rendered containsString:@"暂无可靠歌词"], @"nil completion leaves the loading state");
    [controller onNowPlaying:nil];
    Check([controller.rendered isEqualToString:@"未在播放"], @"player exit clears stale lyrics");
}
static void TestCancellationAndDeadline(void) {
    TBLyrics *service = Service(nil, ^NSDictionary *(NSURLRequest *request) { (void)request; return @{@"hold": @YES}; });
    __block NSUInteger callbacks = 0;
    TBLyricsRequest *request = [service lyricsForTitle:@"A" artist:@"Artist" duration:180 completion:^(NSArray *lines) { (void)lines; callbacks++; }];
    [request cancel]; Drain();
    Check(Requests() == 0 && callbacks == 0, @"cancel before start sends no HTTP and no completion");
    request = [service lyricsForTitle:@"B" artist:@"Artist" duration:180 completion:^(NSArray *lines) { (void)lines; callbacks++; }];
    Check(Wait(^BOOL { return Requests() > 0; }, 1), @"active request started");
    [request cancel];
    Check(Wait(^BOOL { @synchronized(MockProtocol.class) { return stopCount > 0; } }, 1) && callbacks == 0,
          @"cancel stops outstanding HTTP and suppresses callback");
    // Several valid candidates keep the request active beyond the sum of four search timeouts.
    service = Service(nil, ^NSDictionary *(NSURLRequest *http) {
        if ([http.URL.host isEqualToString:@"music.163.com"] && [http.URL.path containsString:@"search"])
            return SearchReply(@[Song(@71, @"Hung", @"Artist", 180), Song(@72, @"Hung", @"Artist", 180), Song(@73, @"Hung", @"Artist", 180)]);
        return @{@"hold": @YES};
    });
    fprintf(stdout, "Checking the real 25-second request deadline...\n"); fflush(stdout);
    double start = NSProcessInfo.processInfo.systemUptime;
    Check(Lookup(service, @"Hung", @"Artist", 180, 26) == nil, @"hung transport finishes with nil");
    double elapsed = NSProcessInfo.processInfo.systemUptime - start;
    Check(elapsed >= 24.9 && elapsed < 26, @"total deadline fires at 25 seconds while a transport is still pending");
}
int main(void) {
    @autoreleasepool {
        TestParserAndMatching(); TestPlayback(); TestNetworkAndCache(); TestHistory(); TestControllerSwitches(); TestCancellationAndDeadline();
        fprintf(stdout, "%lu checks, %lu failures\n", (unsigned long)checks, (unsigned long)failures);
    }
    return failures ? 1 : 0;
}
