#import <Foundation/Foundation.h>

void AACLogMessage(NSString *level, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);

#define AACLogI(fmt, ...) AACLogMessage(@"INFO", fmt, ##__VA_ARGS__)
#define AACLogD(fmt, ...) AACLogMessage(@"DEBUG", fmt, ##__VA_ARGS__)
#define AACLogE(fmt, ...) AACLogMessage(@"ERROR", fmt, ##__VA_ARGS__)

/// Absolute path of today's log file.
NSString *AACLogTodayPath(void);

/// Last N lines of today's log file.
NSString *AACLogRecentLines(NSUInteger maxLines);

/// Delete every log file written by the plugin inside this app's sandbox (today's .log, .old
/// rotation and older dates). Config / rules are untouched. Returns number of files removed.
NSUInteger AACLogClearAll(void);
