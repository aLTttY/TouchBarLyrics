#import "TBLRCParser.h"

@implementation TBLyricLine
- (instancetype)initWithTime:(double)time text:(NSString *)text {
    if ((self = [super init])) { _time = time; _text = [text copy]; }
    return self;
}
@end

@implementation TBLRCParser
+ (NSArray<TBLyricLine *> *)parse:(NSString *)lrc {
    if (![lrc isKindOfClass:NSString.class] || !lrc.length || lrc.length > 2 * 1024 * 1024) return nil;
    static NSRegularExpression *timestamp;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        timestamp = [NSRegularExpression regularExpressionWithPattern:
                     @"\\[(\\d{1,3}):([0-5]?\\d)(?:[.:](\\d{1,3}))?\\]" options:0 error:NULL];
    });
    NSMutableArray<TBLyricLine *> *lines = [NSMutableArray array];
    [lrc enumerateLinesUsingBlock:^(NSString *raw, BOOL *stop) {
        (void)stop;
        NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSMutableArray<NSNumber *> *times = [NSMutableArray array];
        NSUInteger cursor = 0;
        while (cursor < line.length) {
            NSTextCheckingResult *match = [timestamp firstMatchInString:line options:NSMatchingAnchored
                                                                 range:NSMakeRange(cursor, line.length - cursor)];
            if (!match) break;
            double time = [[line substringWithRange:[match rangeAtIndex:1]] doubleValue] * 60
                        + [[line substringWithRange:[match rangeAtIndex:2]] doubleValue];
            NSRange fraction = [match rangeAtIndex:3];
            if (fraction.location != NSNotFound) {
                double value = [[line substringWithRange:fraction] doubleValue];
                for (NSUInteger i = 0; i < fraction.length; i++) value /= 10;
                time += value;
            }
            [times addObject:@(time)];
            cursor = NSMaxRange(match.range);
        }
        if (!times.count) return;
        NSString *text = [[line substringFromIndex:cursor]
                         stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        for (NSNumber *time in times)
            [lines addObject:[[TBLyricLine alloc] initWithTime:time.doubleValue text:text.length ? text : @"♪"]];
    }];
    [lines sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(TBLyricLine *a, TBLyricLine *b) {
        return a.time < b.time ? NSOrderedAscending : (a.time > b.time ? NSOrderedDescending : NSOrderedSame);
    }];
    return lines.count ? [lines copy] : nil;
}
@end
