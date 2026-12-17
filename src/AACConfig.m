#import "AACConfig.h"
#import "AACLogger.h"
#import "AACUtil.h"
#import <math.h>

@interface AACConfig ()
+ (NSDictionary *)defaultValues;
- (BOOL)isValidRule:(NSDictionary *)rule;
@property (nonatomic, copy) NSString *bundleId;
@property (nonatomic, copy) NSString *dataDir;
@property (nonatomic, copy) NSString *configPath;
@property (nonatomic, copy) NSString *rulesPath;
@property (nonatomic, strong) NSMutableDictionary *defaults;
@property (nonatomic, strong) NSMutableDictionary *values;
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *ruleList;
@end

@implementation AACConfig

+ (instancetype)shared {
    static AACConfig *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AACConfig alloc] init];
        instance.bundleId = [NSBundle mainBundle].bundleIdentifier ?: @"unknown";
        instance.dataDir = AACDataDirectory();
        instance.configPath = [instance.dataDir stringByAppendingPathComponent:@"config.json"];
        instance.rulesPath = [instance.dataDir stringByAppendingPathComponent:@"rules.json"];
        instance.ruleList = [NSMutableArray array];
        instance.defaults = [[[self class] defaultValues] mutableCopy];
        instance.values = [instance.defaults mutableCopy];
        [[NSFileManager defaultManager] createDirectoryAtPath:instance.dataDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    });
    return instance;
}

+ (NSDictionary *)defaultValues {
    return @{
        // Bumped when defaults change in a way existing config.json files should inherit.
        // v3 (v0.4.4): deeper view-tree walk (maxDepth 24 / maxNodes 5000) so React Native modal
        // popups (e.g. small floating ads) are reached instead of hitting the old limits.
        // v4 (v0.5.3): OCR hot window 12s -> 15s and idle OCR off by default (battery saving).
        // v5 (v0.5.4): idle OCR at 3000ms after the 15s hot window (matches the 0.5.2 behaviour
        // that caught every chained popup, with a 3s longer fast window).
        // v6 (v0.5.5): OCR only during the first 20s after returning to foreground, then stops.
        @"configVersion": @6,
        @"enabled": @YES,
        // Observation mode by default: detect + log only, never click.
        @"autoClickEnabled": @NO,
        @"showFloatingBall": @YES,
        @"showToast": @YES,
        @"showLaunchToast": @YES,
        @"allowSystemApps": @NO,
        @"enableGestureFallback": @NO,
        // Structural detection of image-only skip buttons inside a recognised ad layer.
        @"detectImageOnlyButtons": @YES,
        // "auto": use the built-in real-touch synthesizer (v0.3.0+, no external dylib), else control events.
        // "touchsynth": same as auto. "control": always send UIControl events (legacy, easier to detect).
        @"clickMode": @"auto",
        // When a taught rule's text matches, ignore its saved position (roaming skip buttons).
        @"positionFreeRuleMatch": @YES,

        @"scoreThreshold": @5,
        @"scanIntervalMs": @250,
        // v0.3.1 adaptive scanning: when no candidate and no ad layer is seen for 2s, scan this
        // slowly instead of every scanIntervalMs (cuts idle CPU/battery ~6x).
        @"idleScanIntervalMs": @1200,
        // Floating ball auto-hides after this many seconds (0 = never). A three-finger press
        // shows it again for ballRevealSeconds; touching the ball restarts the countdown.
        @"ballAutoHideSeconds": @30,
        @"ballRevealSeconds": @30,
        // Manual timed coordinate taps (v0.4.0). Each item:
        // { "x": 0..1, "y": 0..1, "delaySeconds": 2.5, "trigger": "foreground" | "launch",
        //   "enabled": true, "label": "...", "createdAt": ... }
        // x/y are normalized to the portrait screen size. Configured via the floating-ball menu
        // (coordinate grabber); multiple items let one app tap several ad layers at different times.
        @"coordTaps": @[],
        // Slightly below one scan interval, so the first tap lands on the very next tick.
        @"stableDuration": @0.15,
        // Extra random 0..N ms wait after the candidate becomes stable, so the tap timing is not constant.
        // Kept short (<=350ms) because splash ads live only ~3-5s.
        @"clickDelayJitterMs": @350,
        @"userTouchQuiet": @1.5,
        // Quiet period after a cold launch / returning to foreground (splash ads show immediately).
        @"launchTouchQuiet": @0.5,
        @"clickCooldown": @2.0,
        // Each cooldown is multiplied by a random factor in [1-jitter, 1+jitter].
        @"clickCooldownJitter": @0.4,
        @"verifyDelay": @0.9,
        // Diagnostic: when true, do not tap a "跳过 5" control until its countdown is <= 1.
        @"waitCountdownBeforeClick": @NO,
        // Last-resort strategy: invoke skip/close selectors on ad-SDK objects after synthetic
        // touches and the response-chain strategy both failed to dismiss the ad.
        @"enableSemanticFallback": @YES,
        // Consecutive verify failures after which a warning is logged. Rules are no longer disabled
        // automatically: automatic ad-layer detection keeps working without any rule.
        @"ruleFailureWarnThreshold": @5,
        // Anti-loop guard for chained ad layers: after N clicks within a short window, pause for a while.
        @"maxChainClicks": @6,
        @"chainPauseSeconds": @10.0,
        @"maxPerMinute": @6,
        @"maxDepth": @24,
        @"maxNodes": @5000,
        @"observeLogInterval": @2.0,

        @"targetTexts": @[
            @"跳过", @"关闭", @"Skip", @"Close", @"×", @"✕", @"✖", @"╳",
            @"跳过广告", @"关闭广告", @"我知道了", @"以后再说",
            @"Not now", @"No thanks", @"No, thanks"
        ],
        // v0.4.3: extra regexes (case-insensitive, matched against raw view text <= 64 chars) that
        // mark a countdown-style skip label WITHOUT "跳过/关闭" in it, e.g. React Native ads' "广告5s".
        // Such a label inside an ad layer gets the countdown bonus (+2); when it is also small and
        // sits in a skip corner it gets the corner (+1) / small-button (+1) bonuses too.
        // Fully configurable: replace/extend with your own patterns; invalid regexes are ignored.
        @"countdownPatterns": @[
            @"(?:广告|广告中|ad)\\s*\\d{1,2}\\s*(?:s|秒)",
            @"\\d{1,2}\\s*(?:s|秒)\\s*(?:后)?\\s*(?:跳过|关闭|skip|close)",
            @"(?:跳过|关闭|skip|close)\\s*[:：]?\\s*\\d{1,2}"
        ],
        // Set false to ignore countdownPatterns for scoring and candidate collection.
        @"detectCountdownLabels": @YES,
        // v0.5.0: Vision OCR fallback for skip text that is rendered without readable UIKit text
        // (React Native Fabric paragraphs, WebView, Flutter/canvas, image text). Runs only when the
        // view-tree scan found no candidate, and only during the first ocrForegroundSeconds after
        // the app becomes active (0 = run whenever the scan is idle). Taps use the same generic
        // delivery path as automatic clicks (real touch / gesture feed) and the result is verified
        // by re-running OCR: if the text is still there the phrase is suppressed for a while.
        @"enableOCR": @YES,
        @"ocrForegroundSeconds": @20.0,
        @"ocrIntervalMs": @700,
        // OCR stops after ocrForegroundSeconds (0 = stop after the hot window, lowest battery).
        // Set e.g. 3000 to keep a slower OCR loop for chained popups that appear later on.
        @"ocrIdleIntervalMs": @0,
        @"ocrStableSeconds": @0.35,
        @"ocrFailureSuppressSeconds": @2.0,
        @"riskyWords": @[
            @"支付", @"购买", @"开通", @"订阅", @"续费", @"下载", @"安装", @"允许", @"同意",
            @"授权", @"登录", @"注册", @"领取", @"抽奖", @"立即体验", @"立即下载",
            @"pay", @"buy", @"purchase", @"subscribe", @"subscription", @"order",
            @"install", @"download", @"login", @"signin", @"sign in", @"signup", @"sign up",
            @"register", @"allow", @"continue", @"confirm", @"submit", @"open"
        ],
        @"classKeywords": @[
            @"splash", @"interstitial", @"rewarded", @"appopen", @"appopenad",
            @"gdt", @"csj", @"buad", @"ksad", @"pangle", @"applovin", @"unityads",
            @"vungle", @"mintegral", @"sigmob", @"baidumob", @"mobads", @"admob",
            @"adview", @"advert", @"admanager", @"adcontroller", @"adpresenter",
            @"adwindow", @"adpopup", @"adalert"
        ]
    };
}

- (void)loadIfNeeded {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableDictionary *merged = [self.defaults mutableCopy];
        NSDictionary *fileValues = nil;
        NSData *data = [NSData dataWithContentsOfFile:self.configPath];
        if (data.length > 0) {
            id object = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
            if ([object isKindOfClass:[NSDictionary class]]) {
                fileValues = (NSDictionary *)object;
                [fileValues enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
                    if ([key isKindOfClass:[NSString class]]) {
                        merged[key] = value;
                    }
                }];
            }
        }
        BOOL needsSave = ![[NSFileManager defaultManager] fileExistsAtPath:self.configPath];
        if (fileValues && [fileValues[@"configVersion"] integerValue] < 2) {
            // Migration to configVersion 2 (v0.2.0): tighter tap timing for short splash ads.
            // Only override values that still equal the old defaults, and drop obsolete keys.
            NSNumber *stable = merged[@"stableDuration"];
            if ([stable isKindOfClass:[NSNumber class]] && fabs([stable doubleValue] - 0.25) < 0.001) {
                merged[@"stableDuration"] = @0.15;
            }
            NSNumber *jitter = merged[@"clickDelayJitterMs"];
            if ([jitter isKindOfClass:[NSNumber class]] && [jitter integerValue] > 350) {
                merged[@"clickDelayJitterMs"] = @350;
            }
            [merged removeObjectForKey:@"autoDisableAfterFailures"];
            merged[@"configVersion"] = @2;
            needsSave = YES;
        }
        if (fileValues && [fileValues[@"configVersion"] integerValue] < 3) {
            // Migration to configVersion 3 (v0.4.4): deeper/larger scans for deeply nested popups.
            NSNumber *depth = merged[@"maxDepth"];
            if ([depth isKindOfClass:[NSNumber class]] && [depth integerValue] <= 12) {
                merged[@"maxDepth"] = @24;
            }
            NSNumber *nodes = merged[@"maxNodes"];
            if ([nodes isKindOfClass:[NSNumber class]] && [nodes integerValue] <= 2500) {
                merged[@"maxNodes"] = @5000;
            }
            merged[@"configVersion"] = @3;
            needsSave = YES;
        }
        if (fileValues && [fileValues[@"configVersion"] integerValue] < 4) {
            // Migration to configVersion 4 (v0.5.3): longer OCR hot window.
            NSNumber *fg = merged[@"ocrForegroundSeconds"];
            if ([fg isKindOfClass:[NSNumber class]] && fabs([fg doubleValue] - 12.0) < 0.01) {
                merged[@"ocrForegroundSeconds"] = @15.0;
            }
            merged[@"configVersion"] = @4;
            needsSave = YES;
        }
        if (fileValues && [fileValues[@"configVersion"] integerValue] < 5) {
            // Migration to configVersion 5 (v0.5.4): idle OCR every 3s after the 15s hot window.
            NSNumber *fg = merged[@"ocrForegroundSeconds"];
            if ([fg isKindOfClass:[NSNumber class]] && fabs([fg doubleValue] - 12.0) < 0.01) {
                merged[@"ocrForegroundSeconds"] = @15.0;
            }
            NSNumber *idle = merged[@"ocrIdleIntervalMs"];
            if (![idle isKindOfClass:[NSNumber class]] || fabs([idle doubleValue]) < 0.01) {
                merged[@"ocrIdleIntervalMs"] = @3000;
            }
            merged[@"configVersion"] = @5;
            needsSave = YES;
        }
        if (fileValues && [fileValues[@"configVersion"] integerValue] < 6) {
            // Migration to configVersion 6 (v0.5.5): OCR runs for 20s after returning to foreground
            // and then stops (no idle OCR loop).
            NSNumber *fg = merged[@"ocrForegroundSeconds"];
            if ([fg isKindOfClass:[NSNumber class]] && ([fg doubleValue] <= 15.01 || [fg doubleValue] > 20.0)) {
                merged[@"ocrForegroundSeconds"] = @20.0;
            }
            merged[@"ocrIdleIntervalMs"] = @0;
            merged[@"configVersion"] = @6;
            needsSave = YES;
        }
        self.values = merged;
        if (needsSave) {
            [self saveConfig];
        }
        [self reloadRules];
    });
}

- (void)saveConfig {
    @synchronized (self) {
        if (!self.values) {
            return;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:self.values
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:nil];
        if (data) {
            [data writeToFile:self.configPath atomically:YES];
        }
    }
}

- (void)saveRules {
    @synchronized (self) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:self.ruleList ?: @[]
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:nil];
        if (data) {
            [data writeToFile:self.rulesPath atomically:YES];
        }
    }
}

- (BOOL)isValidRule:(NSDictionary *)rule {
    if (![rule isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSString *controlClass = rule[@"controlClass"];
    if (![controlClass isKindOfClass:[NSString class]] || controlClass.length == 0) {
        return NO;
    }
    // A whole UIWindow / UIWindow subclass can never be a click target: older teach capture could
    // save one when hit-testing landed on a system window (e.g. UITextEffectsWindow) or empty area.
    Class cls = NSClassFromString(controlClass);
    if (cls && [cls isSubclassOfClass:[UIWindow class]]) {
        return NO;
    }
    // Full-screen containers (e.g. a UILayoutContainerView captured when teaching a React Native
    // text button) can never be a tap target: reject anything covering half the window or more.
    NSArray *frame = rule[@"relFrame"];
    if ([frame isKindOfClass:[NSArray class]] && frame.count == 4) {
        double w = [frame[2] doubleValue];
        double h = [frame[3] doubleValue];
        if (w * h >= 0.5) {
            return NO;
        }
    }
    return YES;
}

- (void)reloadRules {
    NSInteger dropped = 0;
    @synchronized (self) {
        [self.ruleList removeAllObjects];
        NSData *data = [NSData dataWithContentsOfFile:self.rulesPath];
        if (data.length > 0) {
            id object = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil];
            if ([object isKindOfClass:[NSArray class]]) {
                for (id item in (NSArray *)object) {
                    if (![item isKindOfClass:[NSDictionary class]]) {
                        continue;
                    }
                    NSMutableDictionary *rule = [(NSDictionary *)item mutableCopy];
                    if ([self isValidRule:rule]) {
                        [self.ruleList addObject:rule];
                    } else {
                        dropped++;
                    }
                }
            }
        }
    }
    if (dropped > 0) {
        AACLogE(@"dropped %ld invalid rule(s) (whole-window / full-screen container target)",
                (long)dropped);
        [self saveRules];
    }
}

- (id)objectForKey:(NSString *)key {
    if (key.length == 0) {
        return nil;
    }
    return self.values[key];
}

- (BOOL)boolForKey:(NSString *)key {
    id value = [self objectForKey:key];
    if ([value respondsToSelector:@selector(boolValue)]) {
        return [value boolValue];
    }
    return NO;
}

- (NSInteger)integerForKey:(NSString *)key {
    id value = [self objectForKey:key];
    if ([value respondsToSelector:@selector(integerValue)]) {
        return [value integerValue];
    }
    return 0;
}

- (double)doubleForKey:(NSString *)key {
    id value = [self objectForKey:key];
    if ([value respondsToSelector:@selector(doubleValue)]) {
        return [value doubleValue];
    }
    return 0.0;
}

- (NSArray *)arrayForKey:(NSString *)key {
    id value = [self objectForKey:key];
    if ([value isKindOfClass:[NSArray class]]) {
        return (NSArray *)value;
    }
    return @[];
}

- (NSString *)stringForKey:(NSString *)key {
    id value = [self objectForKey:key];
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    return @"";
}

- (void)setObject:(id)value forKey:(NSString *)key {
    if (key.length == 0) {
        return;
    }
    @synchronized (self) {
        if (value) {
            self.values[key] = value;
        } else {
            [self.values removeObjectForKey:key];
        }
    }
    [self saveConfig];
}

- (NSArray<NSMutableDictionary *> *)rules {
    @synchronized (self) {
        return [self.ruleList copy];
    }
}

- (void)addRule:(NSMutableDictionary *)rule {
    if (!rule) {
        return;
    }
    if (![self isValidRule:rule]) {
        AACLogE(@"refusing to save invalid rule: %@", rule[@"controlClass"] ?: @"(nil)");
        return;
    }
    @synchronized (self) {
        if (self.ruleList.count >= 100) {
            [self.ruleList removeLastObject];
        }
        [self.ruleList insertObject:rule atIndex:0];
    }
    [self saveRules];
}

- (void)removeAllRules {
    @synchronized (self) {
        [self.ruleList removeAllObjects];
    }
    [self saveRules];
}

@end
