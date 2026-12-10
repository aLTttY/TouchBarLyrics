#import "TBLyrics.h"
#import "TBTrackMatcher.h"
#import "TBDiagnostics.h"
#import <sqlite3.h>
#import <float.h>
#import <math.h>
#import <limits.h>

static NSDictionary *TBDictionary(id value) {
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}
static NSArray *TBArray(id value) {
    return [value isKindOfClass:NSArray.class] ? value : @[];
}
static NSString *TBString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}
static double TBDouble(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? [value doubleValue] : 0;
}
static NSNumber *TBNetEaseID(id value) {
    // The desktop history database stores IDs as strings; HTTP search usually uses numbers.
    NSString *text = [value isKindOfClass:NSNumber.class] ? [value stringValue] : TBString(value);
    if (!text.length || text.length > 19 || [text rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location != NSNotFound) return nil;
    unsigned long long identifier = 0;
    NSScanner *scanner = [NSScanner scannerWithString:text];
    if (![scanner scanUnsignedLongLong:&identifier] || !scanner.isAtEnd || identifier == 0 || identifier > LLONG_MAX) return nil;
    return @(identifier);
}
static NSArray<NSString *> *TBArtistList(id value) {
    NSMutableArray *names = [NSMutableArray array];
    for (id item in TBArray(value)) {
        NSString *name = TBString(TBDictionary(item)[@"name"]);
        if (name.length) [names addObject:name];
    }
    return names;
}

@interface TBLyrics ()
@property (nonatomic, strong) NSCache<NSString *, NSArray<TBLyricLine *> *> *cache;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, copy) NSString *historyPath;
@property (nonatomic, strong) dispatch_queue_t historyQueue;
@end

@interface TBLyricsRequest ()
@property (nonatomic, strong) TBLyrics *service;
@property (nonatomic, copy) NSString *title, *artist, *key;
@property (nonatomic) double duration;
@property (nonatomic, copy) TBLyricsCallback completion;
@property (nonatomic, strong) NSMutableSet<NSURLSessionDataTask *> *tasks;
@property (nonatomic, strong) NSMutableSet<NSString *> *triedIDs;
@property (nonatomic, strong) dispatch_source_t deadline;
@property (nonatomic) BOOL finished, retriedHistory;
@property (nonatomic, copy) NSString *requestID, *outcome;
@property (nonatomic) double startedAt;
- (void)start;
@end

@implementation TBLyrics
+ (instancetype)shared {
    static TBLyrics *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[self alloc] init]; });
    return instance;
}
- (instancetype)init {
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.timeoutIntervalForRequest = 6;
    configuration.timeoutIntervalForResource = 8;
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:
                     @"Library/Application Support/com.netease.163music/Documents/storage/sqlite_storage.sqlite3"];
    return [self initWithSession:[NSURLSession sessionWithConfiguration:configuration] historyPath:path];
}
- (instancetype)initWithSession:(NSURLSession *)session historyPath:(NSString *)historyPath {
    if ((self = [super init])) {
        _session = session;
        _historyPath = [historyPath copy];
        _historyQueue = dispatch_queue_create("com.tbl.history", DISPATCH_QUEUE_SERIAL);
        _cache = [[NSCache alloc] init];
        _cache.countLimit = 128;
    }
    return self;
}
- (TBLyricsRequest *)lyricsForTitle:(NSString *)title artist:(NSString *)artist
                          duration:(double)duration completion:(TBLyricsCallback)completion {
    NSAssert(NSThread.isMainThread, @"Lyrics requests must start on the main thread");
    TBLyricsRequest *request = [[TBLyricsRequest alloc] init];
    request.service = self;
    request.requestID = [NSUUID.UUID.UUIDString substringToIndex:8];
    request.title = [title copy];
    request.artist = artist ?: @"";
    request.duration = isfinite(duration) ? MAX(0, duration) : 0;
    // Structured keys avoid delimiter collisions and distinguish recordings by duration.
    NSData *key = [NSJSONSerialization dataWithJSONObject:
                   @[TBNormalizeTrackText(title), request.artist.lowercaseString, @(round(request.duration))]
                                                   options:0 error:NULL];
    request.key = [[NSString alloc] initWithData:key encoding:NSUTF8StringEncoding];
    request.completion = completion;
    request.tasks = [NSMutableSet set];
    request.triedIDs = [NSMutableSet set];
    dispatch_async(dispatch_get_main_queue(), ^{ [request start]; });
    return request;
}
@end

@implementation TBLyricsRequest
- (void)start {
    if (self.finished) return;
    self.startedAt = NSProcessInfo.processInfo.systemUptime;
    TBLog(@"[%@] lookup %@ — %@ duration=%.3f", self.requestID, self.title, self.artist, self.duration);
    NSArray *cached = [self.service.cache objectForKey:self.key];
    if (cached) { self.outcome = @"cache"; [self finish:cached]; return; }
    if (!self.title.length) { [self finish:nil]; return; }
    self.deadline = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(self.deadline, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER, 100 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(self.deadline, ^{
        typeof(self) request = weakSelf;
        request.outcome = @"timeout";
        [request finish:nil];
    });
    dispatch_resume(self.deadline);
    [self readHistory:^(NSNumber *songID) {
        if (songID) {
            [self fetchLyric:songID provider:0 completion:^(NSArray *lines) {
                if (lines.count) [self finish:lines]; else [self searchAttempt:0];
            }];
        } else [self searchAttempt:0];
    }];
}
- (void)cancel {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self cancel]; });
        return;
    }
    if (self.finished) return;
    self.completion = nil;
    self.outcome = @"cancelled";
    [self finish:nil];
}
- (void)finish:(NSArray<TBLyricLine *> *)lines {
    if (self.finished) return;
    self.finished = YES;
    TBLog(@"[%@] finish outcome=%@ lines=%lu after=%.2fs", self.requestID,
          self.outcome ?: (lines.count ? @"success" : @"no-reliable-lyrics"), (unsigned long)lines.count,
          self.startedAt ? NSProcessInfo.processInfo.systemUptime - self.startedAt : 0);
    if (self.deadline) { dispatch_source_cancel(self.deadline); self.deadline = nil; }
    for (NSURLSessionDataTask *task in self.tasks) [task cancel];
    [self.tasks removeAllObjects];
    if (lines.count) [self.service.cache setObject:lines forKey:self.key];
    TBLyricsCallback completion = self.completion;
    self.completion = nil;
    if (completion) completion(lines.count ? lines : nil);
}

/// Read the live database read-only, including its WAL. Never copy to a shared temporary filename.
- (void)readHistory:(void (^)(NSNumber *songID))completion {
    NSString *path = self.service.historyPath;
    if (!path.length) { completion(nil); return; }
    dispatch_async(self.service.historyQueue, ^{
        NSNumber *bestID = nil;
        double bestScore = DBL_MAX;
        double secondScore = DBL_MAX;
        NSMutableDictionary *rejections = [NSMutableDictionary dictionary];
        int databaseStatus = SQLITE_OK;
        sqlite3 *db = NULL;
        databaseStatus = sqlite3_open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, NULL);
        if (databaseStatus == SQLITE_OK) {
            sqlite3_busy_timeout(db, 100);
            sqlite3_stmt *statement = NULL;
            databaseStatus = sqlite3_prepare_v2(db, "SELECT jsonStr FROM historyTracks ORDER BY playtime DESC LIMIT 100", -1,
                                               &statement, NULL);
            if (databaseStatus == SQLITE_OK) {
                while (sqlite3_step(statement) == SQLITE_ROW) {
                    const void *bytes = sqlite3_column_blob(statement, 0);
                    int length = sqlite3_column_bytes(statement, 0);
                    if (!bytes || length <= 0 || length > 1024 * 1024) continue;
                    NSDictionary *song = TBDictionary([NSJSONSerialization JSONObjectWithData:
                                          [NSData dataWithBytes:bytes length:(NSUInteger)length] options:0 error:NULL]);
                    NSArray *artists = TBArtistList(song[@"ar"] ?: song[@"artists"]);
                    double duration = TBDouble(song[@"dt"] ?: song[@"duration"]) / 1000;
                    NSString *reason = nil;
                    double score = TBTrackMatchScoreWithReason(self.title, self.artist, self.duration,
                                                               TBString(song[@"name"]), artists, duration, &reason);
                    if (reason) rejections[reason] = @([rejections[reason] unsignedIntegerValue] + 1);
                    NSNumber *songID = TBNetEaseID(song[@"id"]);
                    if (songID && score < DBL_MAX) {
                        if (score < bestScore) {
                            secondScore = bestScore;
                            bestID = songID;
                            bestScore = score;
                        } else if (![songID isEqual:bestID]) secondScore = MIN(secondScore, score);
                    }
                }
            }
            if (statement) sqlite3_finalize(statement);
        }
        if (db) sqlite3_close(db);
        if (!self.artist.length && secondScore - bestScore < 1) bestID = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.finished) return;
            TBLog(@"[%@] history id=%@ sqlite=%d rejected=%@", self.requestID, bestID ?: @"none", databaseStatus, rejections);
            completion(bestID);
        });
    });
}

- (void)searchAttempt:(NSUInteger)attempt {
    if (self.finished) return;
    NSUInteger queryCount = self.artist.length ? 2 : 1;
    if (attempt >= queryCount * 2) {
        // The client can publish history after metadata. One bounded retry, without delaying all searches.
        if (self.retriedHistory || !self.service.historyPath.length) { [self finish:nil]; return; }
        self.retriedHistory = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (self.finished) return;
            [self readHistory:^(NSNumber *songID) {
                if (!songID) { [self finish:nil]; return; }
                [self fetchLyric:songID provider:0 completion:^(NSArray *lines) { [self finish:lines]; }];
            }];
        });
        return;
    }
    NSUInteger provider = attempt / queryCount;
    NSString *query = (attempt % queryCount == 0 && self.artist.length)
        ? [NSString stringWithFormat:@"%@ %@", self.title, self.artist] : self.title;
    NSString *url = provider == 0 ? @"https://music.163.com/api/search/get/web"
                                  : @"https://c.y.qq.com/soso/fcgi-bin/client_search_cp";
    NSDictionary *parameters = provider == 0 ? @{@"s": query, @"type": @1, @"limit": @20}
                                              : @{@"w": query, @"format": @"json", @"p": @1, @"n": @20};
    [self getJSON:url parameters:parameters provider:provider completion:^(NSDictionary *json) {
        id payload = provider == 0 ? TBDictionary(json[@"result"])[@"songs"]
                                   : TBDictionary(TBDictionary(json[@"data"])[@"song"])[@"list"];
        NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
        NSMutableDictionary *rejections = [NSMutableDictionary dictionary];
        for (id item in TBArray(payload)) {
            NSDictionary *song = TBDictionary(item);
            NSString *name = TBString(song[provider == 0 ? @"name" : @"songname"]);
            NSArray *artists = TBArtistList(song[provider == 0 ? @"artists" : @"singer"]);
            double duration = TBDouble(song[provider == 0 ? @"duration" : @"interval"]) / (provider == 0 ? 1000 : 1);
            NSString *reason = nil;
            double score = TBTrackMatchScoreWithReason(self.title, self.artist, self.duration, name, artists, duration, &reason);
            if (reason) rejections[reason] = @([rejections[reason] unsignedIntegerValue] + 1);
            id identifier = provider == 0 ? TBNetEaseID(song[@"id"]) : song[@"songmid"];
            BOOL validID = provider == 0 ? identifier != nil : TBString(identifier).length > 0;
            if (validID && score < DBL_MAX) [candidates addObject:@{@"id": identifier, @"score": @(score)}];
        }
        [candidates sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"score"] compare:b[@"score"]];
        }];
        // Without artist metadata, equally plausible recordings must not be guessed.
        if (!self.artist.length && candidates.count > 1
            && fabs([candidates[0][@"score"] doubleValue] - [candidates[1][@"score"] doubleValue]) < 1) {
            [candidates removeAllObjects];
        }
        TBLog(@"[%@] search %@ attempt=%lu returned=%lu accepted=%lu rejected=%@", self.requestID,
              provider == 0 ? @"NetEase" : @"QQ", (unsigned long)attempt,
              (unsigned long)TBArray(payload).count, (unsigned long)candidates.count, rejections);
        [self tryCandidates:candidates index:0 provider:provider completion:^(NSArray *lines) {
            if (lines.count) [self finish:lines]; else [self searchAttempt:attempt + 1];
        }];
    }];
}
- (void)tryCandidates:(NSArray<NSDictionary *> *)candidates index:(NSUInteger)index provider:(NSUInteger)provider
            completion:(TBLyricsCallback)completion {
    if (self.finished) return;
    if (index >= MIN(candidates.count, (NSUInteger)3)) { completion(nil); return; }
    [self fetchLyric:candidates[index][@"id"] provider:provider completion:^(NSArray *lines) {
        if (lines.count) completion(lines);
        else [self tryCandidates:candidates index:index + 1 provider:provider completion:completion];
    }];
}
- (void)fetchLyric:(id)identifier provider:(NSUInteger)provider completion:(TBLyricsCallback)completion {
    if (self.finished) return;
    NSString *key = [NSString stringWithFormat:@"%lu:%@", (unsigned long)provider, identifier];
    if ([self.triedIDs containsObject:key]) { completion(nil); return; }
    [self.triedIDs addObject:key];
    NSString *url = provider == 0 ? @"https://music.163.com/api/song/lyric"
                                  : @"https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg";
    NSDictionary *parameters = provider == 0 ? @{@"id": identifier, @"lv": @1, @"kv": @1, @"tv": @-1}
                                              : @{@"songmid": identifier, @"g_tk": @5381, @"format": @"json"};
    [self getJSON:url parameters:parameters provider:provider completion:^(NSDictionary *json) {
        NSString *text = provider == 0 ? TBString(TBDictionary(json[@"lrc"])[@"lyric"]) : TBString(json[@"lyric"]);
        if (provider == 1 && text.length) {
            NSData *data = [[NSData alloc] initWithBase64EncodedString:text options:NSDataBase64DecodingIgnoreUnknownCharacters];
            text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        }
        NSArray *lines = [TBLRCParser parse:text ?: @""];
        TBLog(@"[%@] lyric %@ id=%@ text=%lu lines=%lu", self.requestID, provider == 0 ? @"NetEase" : @"QQ",
              identifier, (unsigned long)text.length, (unsigned long)lines.count);
        completion(lines);
    }];
}
- (void)getJSON:(NSString *)url parameters:(NSDictionary *)parameters provider:(NSUInteger)provider
     completion:(void (^)(NSDictionary *json))completion {
    if (self.finished) return;
    NSURLComponents *components = [NSURLComponents componentsWithString:url];
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *key in parameters) [items addObject:[NSURLQueryItem queryItemWithName:key value:[parameters[key] description]]];
    components.queryItems = items;
    components.percentEncodedQuery = [components.percentEncodedQuery stringByReplacingOccurrencesOfString:@"+" withString:@"%2B"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:components.URL];
    request.timeoutInterval = 6;
    [request setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];
    [request setValue:provider == 0 ? @"https://music.163.com/" : @"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    __block __weak NSURLSessionDataTask *weakTask;
    NSURLSessionDataTask *task = [self.service.session dataTaskWithRequest:request completionHandler:
        ^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (id)response : nil;
        NSDictionary *json = @{};
        NSError *jsonError = nil;
        NSString *rejection = @"none";
        if (!error && http.statusCode >= 200 && http.statusCode < 300 && data.length && data.length <= 4 * 1024 * 1024) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
            json = TBDictionary(root);
            if (![root isKindOfClass:NSDictionary.class]) rejection = @"json-shape";
            NSNumber *code = [json[@"code"] isKindOfClass:NSNumber.class] ? json[@"code"] : nil;
            if (code && code.integerValue != (provider == 0 ? 200 : 0)) {
                rejection = [NSString stringWithFormat:@"business-code-%@", code];
                json = @{};
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURLSessionDataTask *completedTask = weakTask;
            if (completedTask) [self.tasks removeObject:completedTask];
            if (!self.finished) {
                TBLog(@"[%@] HTTP %@%@ status=%ld bytes=%lu error=%@ parse=%@ rejection=%@", self.requestID,
                      components.host, components.path, (long)http.statusCode, (unsigned long)data.length,
                      error ? [NSString stringWithFormat:@"%@/%ld", error.domain, (long)error.code] : @"none",
                      jsonError ? @(jsonError.code).stringValue : @"ok", rejection);
                completion(json);
            }
        });
    }];
    weakTask = task;
    [self.tasks addObject:task];
    [task resume];
}
@end
