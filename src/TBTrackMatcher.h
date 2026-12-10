#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NSString *TBNormalizeTrackText(NSString * _Nullable text);
/// DBL_MAX means the candidate cannot be safely identified as this recording.
double TBTrackMatchScore(NSString *title, NSString * _Nullable artist, double duration,
                         NSString *candidateTitle, NSArray<NSString *> *candidateArtists,
                         double candidateDuration);
/// Same rules, with a stable rejection category for local diagnostic logs.
double TBTrackMatchScoreWithReason(NSString *title, NSString * _Nullable artist, double duration,
                                   NSString *candidateTitle, NSArray<NSString *> *candidateArtists,
                                   double candidateDuration, NSString * _Nullable * _Nullable reason);
NS_ASSUME_NONNULL_END
