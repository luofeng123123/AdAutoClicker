#import <Foundation/Foundation.h>

@interface AACConfig : NSObject

+ (instancetype)shared;

@property (nonatomic, copy, readonly) NSString *bundleId;
@property (nonatomic, copy, readonly) NSString *dataDir;
@property (nonatomic, copy, readonly) NSString *configPath;
@property (nonatomic, copy, readonly) NSString *rulesPath;

- (void)loadIfNeeded;
- (void)saveConfig;
- (void)saveRules;
- (void)reloadRules;

- (BOOL)boolForKey:(NSString *)key;
- (NSInteger)integerForKey:(NSString *)key;
- (double)doubleForKey:(NSString *)key;
- (NSArray *)arrayForKey:(NSString *)key;
- (NSString *)stringForKey:(NSString *)key;
- (id)objectForKey:(NSString *)key;
/// Sets a value, saves config.json and returns immediately.
- (void)setObject:(id)value forKey:(NSString *)key;

/// Mutable rule dictionaries currently stored in rules.json.
- (NSArray<NSMutableDictionary *> *)rules;
- (void)addRule:(NSMutableDictionary *)rule;
- (void)removeAllRules;

@end
