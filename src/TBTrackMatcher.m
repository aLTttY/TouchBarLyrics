#import "TBTrackMatcher.h"
#import <float.h>
#import <math.h>

NSString *TBNormalizeTrackText(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return @"";
    NSString *folded = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSWidthInsensitiveSearch
                                               locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    return [[[folded lowercaseString] componentsSeparatedByCharactersInSet:
             NSCharacterSet.alphanumericCharacterSet.invertedSet] componentsJoinedByString:@""];
}

static NSSet<NSString *> *TBArtistNames(NSArray<NSString *> *artists) {
    NSMutableSet *names = [NSMutableSet set];
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@"/、,，;&"];
    for (id artist in artists) {
        if (![artist isKindOfClass:NSString.class]) continue;
        for (NSString *part in [artist componentsSeparatedByCharactersInSet:separators]) {
            NSString *name = TBNormalizeTrackText(part);
            if (name.length) [names addObject:name];
        }
    }
    return names;
}

double TBTrackMatchScoreWithReason(NSString *title, NSString *artist, double duration,
                                   NSString *candidateTitle, NSArray<NSString *> *candidateArtists,
                                   double candidateDuration, NSString **reason) {
    if (reason) *reason = nil;
    NSString *wanted = TBNormalizeTrackText(title);
    if (!wanted.length || ![wanted isEqualToString:TBNormalizeTrackText(candidateTitle)]) {
        if (reason) *reason = @"title/version";
        return DBL_MAX;
    }
    NSSet *wantedArtists = TBArtistNames(artist.length ? @[artist] : @[]);
    NSSet *actualArtists = TBArtistNames(candidateArtists);
    // MediaRemote often reports only one singer from a collaboration's full credits.
    if (wantedArtists.count && ![wantedArtists isSubsetOfSet:actualArtists]) {
        if (reason) *reason = @"artist";
        return DBL_MAX;
    }
    BOOL partialArtists = wantedArtists.count && ![wantedArtists isEqualToSet:actualArtists];
    BOOL hasDuration = isfinite(duration) && duration > 1;
    BOOL hasCandidateDuration = isfinite(candidateDuration) && candidateDuration > 1;
    if ((!wantedArtists.count || partialArtists) && (!hasDuration || !hasCandidateDuration)) {
        if (reason) *reason = @"insufficient-identity";
        return DBL_MAX;
    }
    if (hasDuration && !hasCandidateDuration) {
        if (reason) *reason = @"missing-duration";
        return DBL_MAX;
    }
    double difference = hasDuration ? fabs(duration - candidateDuration) : 0;
    double tolerance = partialArtists ? 2.0 : MAX(2.0, MIN(5.0, duration * 0.015));
    if (hasDuration && difference > tolerance) {
        if (reason) *reason = @"duration";
        return DBL_MAX;
    }
    return difference + (partialArtists ? 1.0 : 0);
}

double TBTrackMatchScore(NSString *title, NSString *artist, double duration,
                         NSString *candidateTitle, NSArray<NSString *> *candidateArtists,
                         double candidateDuration) {
    return TBTrackMatchScoreWithReason(title, artist, duration, candidateTitle, candidateArtists, candidateDuration, NULL);
}
