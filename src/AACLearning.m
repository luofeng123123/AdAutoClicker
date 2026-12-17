#import "AACLearning.h"
#import "AACUtil.h"
#import "AACLogger.h"

static NSString *const kAACLearnFileName = @"learn.json";
static const NSUInteger kAACLearnMaxEntries = 60;

@interface AACLearning ()
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary *> *entries;
@end

@implementation AACLearning

+ (instancetype)shared {
    static AACLearning *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AACLearning alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _path = [AACDataDirectory() stringByAppendingPathComponent:kAACLearnFileName];
        _entries = [NSMutableDictionary dictionary];
        [self load];
    }
    return self;
}

- (BOOL)isValidSignature:(NSString *)signature {
    return [signature isKindOfClass:[NSString class]] && signature.length > 0 && signature.length <= 240;
}

- (BOOL)isAllowedChannel:(NSString *)channel {
    static NSSet<NSString *> *allowed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSSet setWithArray:@[
            @"realtouch", @"realtouch-retap", @"gesture-feed", @"direct-touch", @"semantic",
            @"control", @"control-chain", @"gesture", @"gesture-chain", @"gesture-feed+realtouch"
        ]];
    });
    return [channel isKindOfClass:[NSString class]] && [allowed containsObject:channel];
}

- (void)load {
    NSData *data = [NSData dataWithContentsOfFile:self.path];
    if (data.length == 0) {
        return;
    }
    id object = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
    if (![object isKindOfClass:[NSDictionary class]]) {
        return;
    }
    id stored = [(NSDictionary *)object objectForKey:@"entries"];
    if (![stored isKindOfClass:[NSDictionary class]]) {
        return;
    }
    [(NSDictionary *)stored enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSDictionary class]]
            && [(NSString *)key length] <= 240) {
            self.entries[(NSString *)key] = [(NSDictionary *)value mutableCopy];
        }
    }];
}

- (void)saveLocked {
    NSDictionary *payload = @{ @"version": @1, @"entries": [self.entries copy] };
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:nil];
    if (data) {
        [[NSFileManager defaultManager] createDirectoryAtPath:[self.path stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        [data writeToFile:self.path atomically:YES];
    }
}

- (NSMutableDictionary *)entryForSignatureLocked:(NSString *)signature {
    NSMutableDictionary *entry = self.entries[signature];
    if (!entry) {
        entry = [NSMutableDictionary dictionary];
        entry[@"successes"] = [NSMutableDictionary dictionary];
        entry[@"failures"] = [NSMutableDictionary dictionary];
        entry[@"createdAt"] = @([[NSDate date] timeIntervalSince1970]);
        self.entries[signature] = entry;
    }
    if (![entry[@"successes"] isKindOfClass:[NSMutableDictionary class]]) {
        entry[@"successes"] = [NSMutableDictionary dictionary];
    }
    if (![entry[@"failures"] isKindOfClass:[NSMutableDictionary class]]) {
        entry[@"failures"] = [NSMutableDictionary dictionary];
    }
    return entry;
}

- (void)trimIfNeededLocked {
    if (self.entries.count <= kAACLearnMaxEntries) {
        return;
    }
    NSArray<NSString *> *sorted = [self.entries.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        double ta = [self.entries[a][@"updatedAt"] doubleValue];
        double tb = [self.entries[b][@"updatedAt"] doubleValue];
        if (ta < tb) {
            return NSOrderedAscending;
        }
        if (ta > tb) {
            return NSOrderedDescending;
        }
        return NSOrderedSame;
    }];
    NSUInteger removeCount = self.entries.count - kAACLearnMaxEntries;
    for (NSUInteger i = 0; i < removeCount && i < sorted.count; i++) {
        [self.entries removeObjectForKey:sorted[i]];
    }
}

- (NSString *)preferredChannelForSignature:(NSString *)signature {
    if (![self isValidSignature:signature]) {
        return nil;
    }
    @synchronized (self) {
        NSDictionary *entry = self.entries[signature];
        NSString *preferred = entry[@"preferred"];
        if ([preferred isKindOfClass:[NSString class]] && preferred.length > 0
            && [self isAllowedChannel:preferred]) {
            return preferred;
        }
    }
    return nil;
}

- (void)recordSuccessForSignature:(NSString *)signature channel:(NSString *)channel {
    if (![self isValidSignature:signature] || ![self isAllowedChannel:channel]) {
        return;
    }
    long okCount = 0;
    long failCount = 0;
    @synchronized (self) {
        NSMutableDictionary *entry = [self entryForSignatureLocked:signature];
        NSMutableDictionary *successes = entry[@"successes"];
        NSMutableDictionary *failures = entry[@"failures"];
        okCount = [successes[channel] integerValue] + 1;
        successes[channel] = @(okCount);
        failCount = [failures[channel] integerValue];
        entry[@"preferred"] = channel;
        entry[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
        [self trimIfNeededLocked];
        [self saveLocked];
    }
    AACLogI(@"learn: %@ channel=%@ -> preferred=%@ (ok=%ld fail=%ld)",
            signature, channel, channel, okCount, failCount);
}

- (void)recordFailureForSignature:(NSString *)signature channel:(NSString *)channel {
    if (![self isValidSignature:signature] || ![self isAllowedChannel:channel]) {
        return;
    }
    long okCount = 0;
    long failCount = 0;
    BOOL cleared = NO;
    @synchronized (self) {
        NSMutableDictionary *entry = [self entryForSignatureLocked:signature];
        NSMutableDictionary *successes = entry[@"successes"];
        NSMutableDictionary *failures = entry[@"failures"];
        failCount = [failures[channel] integerValue] + 1;
        failures[channel] = @(failCount);
        okCount = [successes[channel] integerValue];
        if (entry[@"preferred"] && [entry[@"preferred"] isEqualToString:channel] && failCount >= okCount + 2) {
            [entry removeObjectForKey:@"preferred"];
            cleared = YES;
        }
        entry[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
        [self trimIfNeededLocked];
        [self saveLocked];
    }
    AACLogD(@"learn failure: %@ channel=%@ (ok=%ld fail=%ld)%@",
            signature, channel, okCount, failCount, cleared ? @" preference cleared" : @"");
}

@end
