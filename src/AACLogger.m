#import "AACLogger.h"
#import "AACUtil.h"
#import <os/log.h>
#import <dispatch/dispatch.h>

static dispatch_queue_t AACLogQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.aac.autoclicker.logger", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString *AACLogDirectory(void) {
    return [AACDataDirectory() stringByAppendingPathComponent:@"logs"];
}

static NSString *AACLogDateString(NSString *format) {
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });
    @synchronized (formatter) {
        formatter.dateFormat = format;
        return [formatter stringFromDate:[NSDate date]];
    }
}

NSString *AACLogTodayPath(void) {
    NSString *dir = AACLogDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.log", AACLogDateString(@"yyyy-MM-dd")]];
}

void AACLogMessage(NSString *level, NSString *fmt, ...) {
    @autoreleasepool {
        va_list args;
        va_start(args, fmt);
        NSString *message = [[NSString alloc] initWithFormat:fmt arguments:args];
        va_end(args);

        NSString *stamp = AACLogDateString(@"HH:mm:ss.SSS");
        NSString *line = [NSString stringWithFormat:@"[%@] [%@] %@", stamp, level, message];

        NSLog(@"[AAC] %@", line);
        os_log_info(OS_LOG_DEFAULT, "[AAC] %{public}@", line);

        NSString *path = AACLogTodayPath();
        NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
        dispatch_async(AACLogQueue(), ^{
            @autoreleasepool {
                NSFileManager *fm = [NSFileManager defaultManager];
                NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
                if (handle) {
                    @try {
                        [handle seekToEndOfFile];
                        [handle writeData:data];
                        [handle closeFile];
                    } @catch (NSException *exception) {
                        [handle closeFile];
                    }
                } else {
                    [data writeToFile:path atomically:YES];
                }
                // Trim the log file if it grows beyond ~2 MB by rotating to .old.
                NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
                if (attrs && [attrs[NSFileSize] unsignedLongLongValue] > 2ULL * 1024ULL * 1024ULL) {
                    NSString *oldPath = [path stringByAppendingString:@".old"];
                    [fm removeItemAtPath:oldPath error:nil];
                    [fm moveItemAtPath:path toPath:oldPath error:nil];
                }
            }
        });
    }
}

NSString *AACLogRecentLines(NSUInteger maxLines) {
    __block NSString *result = @"";
    dispatch_sync(AACLogQueue(), ^{
        @autoreleasepool {
            NSString *path = AACLogTodayPath();
            NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
            if (content.length == 0) {
                result = @"（暂无日志）";
                return;
            }
            NSArray<NSString *> *lines = [content componentsSeparatedByString:@"\n"];
            if (maxLines > 0 && lines.count > maxLines) {
                lines = [lines subarrayWithRange:NSMakeRange(lines.count - maxLines, maxLines)];
            }
            result = [lines componentsJoinedByString:@"\n"];
        }
    });
    return result;
}

NSUInteger AACLogClearAll(void) {
    __block NSUInteger removed = 0;
    dispatch_sync(AACLogQueue(), ^{
        @autoreleasepool {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSString *dir = AACLogDirectory();
            NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:nil];
            for (NSString *name in names) {
                if (![name isKindOfClass:[NSString class]]) {
                    continue;
                }
                NSString *lower = name.lowercaseString;
                if (![lower hasSuffix:@".log"] && ![lower hasSuffix:@".log.old"]) {
                    continue;
                }
                NSString *path = [dir stringByAppendingPathComponent:name];
                if ([fm removeItemAtPath:path error:nil]) {
                    removed++;
                }
            }
        }
    });
    return removed;
}
