#pragma once
#import <Foundation/Foundation.h>
/// Bounded local log, never lyrics text. Failures to write logs do not affect playback.
void TBLog(NSString *format, ...) NS_FORMAT_FUNCTION(1,2);
