#import "TBDiagnostics.h"
void TBLog(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    NSLog(@"[TouchBarLyrics] %@", message);
    // Offline tests keep all writes inside their temporary directory.
    if ([NSProcessInfo.processInfo.environment[@"TB_DISABLE_FILE_LOG"] boolValue]) return;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.tbl.diagnostics", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        @autoreleasepool {
            NSFileManager *manager = NSFileManager.defaultManager;
            NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs"];
            if (![manager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL]) return;
            NSString *path = [directory stringByAppendingPathComponent:@"TouchBarLyrics.log"];
            if ([[manager attributesOfItemAtPath:path error:NULL][NSFileSize] unsignedLongLongValue] > 512 * 1024) {
                NSString *previous = [directory stringByAppendingPathComponent:@"TouchBarLyrics.previous.log"];
                [manager removeItemAtPath:previous error:NULL];
                if (![manager moveItemAtPath:path toPath:previous error:NULL]) return;
            }
            if (![manager fileExistsAtPath:path] && ![manager createFileAtPath:path contents:nil
                attributes:@{NSFilePosixPermissions: @0600}]) return;
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingToURL:[NSURL fileURLWithPath:path] error:NULL];
            if (!handle) return;
            if ([handle seekToEndReturningOffset:NULL error:NULL]) {
                NSString *line = [NSString stringWithFormat:@"%@ %@\n", NSDate.date, message];
                [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding] error:NULL];
            }
            [handle closeAndReturnError:NULL];
        }
    });
}
