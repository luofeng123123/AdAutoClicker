#import "AACManager.h"
#import "AACConfig.h"
#import "AACLogger.h"
#import "AACScanner.h"
#import "AACMatch.h"
#import "AACClicker.h"
#import "AACRealTouch.h"
#import "AACOverlay.h"
#import "AACUtil.h"
#import "AACOCR.h"
#import "AACLearning.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>
#import <math.h>

@interface UIApplication (AACTouchHook)
- (void)aac_sendEvent:(UIEvent *)event;
@end

@implementation UIApplication (AACTouchHook)
- (void)aac_sendEvent:(UIEvent *)event {
    [self aac_sendEvent:event];
    if (event.type != UIEventTypeTouches) {
        return;
    }
    NSSet<UITouch *> *touches = [event allTouches];
    if (touches.count == 0) {
        return;
    }
    [[AACManager shared] recordUserTouch];
    NSUInteger activeFingers = 0;
    for (UITouch *touch in touches) {
        UITouchPhase phase = touch.phase;
        if (phase == UITouchPhaseBegan || phase == UITouchPhaseMoved || phase == UITouchPhaseStationary) {
            activeFingers++;
        }
    }
    if (activeFingers >= 3) {
        [[AACManager shared] handleThreeFingerPress];
    }
}
@end

#pragma mark - Layer identity helpers (verify: same ad vs. next ad layer)

static UIViewController *AACNearestViewController(UIView *view) {
    UIResponder *responder = view.nextResponder;
    NSUInteger guard = 0;
    while (responder && guard < 64) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
        guard++;
    }
    return nil;
}

/// Top-level container that represents the current ad layer for this control: the direct child of
/// the owning view controller's root view (or of the window). Two matches with the same fingerprint
/// but different containers/VCs/windows belong to different ad layers.
static UIView *AACTopLevelContainer(UIView *view) {
    UIViewController *vc = AACNearestViewController(view);
    UIView *root = vc.view;
    if (!root || ![view isDescendantOfView:root]) {
        root = view.window;
    }
    if (!root || view == root) {
        return root ?: view;
    }
    if (view.superview == root) {
        // Direct child of the layer root: use the root itself so a re-created button inside the
        // same ad/VC is still recognized as the same layer.
        return root;
    }
    UIView *node = view;
    NSUInteger guard = 0;
    while (node.superview && node.superview != root && guard < 64) {
        node = node.superview;
        guard++;
    }
    return (node.superview == root) ? node : root;
}

/// Clamps a config coordinate (normalized 0..1) to a valid unit value.
static double AACUnitCoordValue(id value) {
    double number = [value respondsToSelector:@selector(doubleValue)] ? [value doubleValue] : 0.0;
    if (!isfinite(number)) {
        number = 0.0;
    }
    return MAX(0.0, MIN(1.0, number));
}

@interface AACManager () <AACOverlayDelegate>
@property (nonatomic, assign) BOOL started;
@property (nonatomic, copy) NSString *bundleId;
@property (nonatomic, strong) AACConfig *config;
@property (nonatomic, strong) AACScanner *scanner;
@property (nonatomic, strong) AACOverlay *overlay;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) NSTimeInterval currentScanInterval;
@property (nonatomic, assign) BOOL tickScheduled;
@property (nonatomic, assign) NSTimeInterval lastAdSignalTime;
@property (nonatomic, copy) NSString *overlayCandidateKey;
@property (nonatomic, assign) NSTimeInterval lastThreeFingerRevealTime;
// Manual timed coordinate taps (config "coordTaps"): each app activation re-schedules every
// enabled item; the generation counter cancels pending taps when the app leaves the foreground.
@property (nonatomic, assign) NSInteger activationCount;
@property (nonatomic, assign) NSInteger coordTapGeneration;

@property (nonatomic, assign) NSTimeInterval lastUserTouch;
@property (nonatomic, assign) NSTimeInterval lastClickTime;
@property (nonatomic, assign) NSTimeInterval nextClickAllowedTime;
@property (nonatomic, assign) NSTimeInterval clickChainStart;
@property (nonatomic, assign) NSInteger clickChainCount;
@property (nonatomic, assign) NSTimeInterval chainPauseUntil;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *clickTimes;
@property (nonatomic, assign) NSTimeInterval lastNoCandidateLogTime;
@property (nonatomic, assign) NSTimeInterval lastTopCandidatesLogTime;

@property (nonatomic, copy) NSString *pendingKey;
@property (nonatomic, weak) UIView *pendingView;
@property (nonatomic, assign) NSTimeInterval pendingSince;
@property (nonatomic, assign) NSTimeInterval pendingJitter;

@property (nonatomic, copy) NSString *lastCandidateKey;
@property (nonatomic, assign) NSTimeInterval lastCandidateLogTime;

// Click strategy escalation for the current ad layer (see AACClickStrategyStep).
@property (nonatomic, copy) NSString *strategyKey;
@property (nonatomic, assign) NSInteger strategyStep;
@property (nonatomic, assign) NSTimeInterval lastCandidateSeenTime;
@property (nonatomic, assign) NSTimeInterval lastCountdownWaitLogTime;
// After a failed attempt the next strategy is tried almost immediately (a splash ad only lives
// for a few seconds, so waiting the full cooldown would mean steps 1-3 never run before it closes).
@property (nonatomic, assign) BOOL fastEscalation;
@property (nonatomic, copy) NSString *fastEscalationKey;
@property (nonatomic, assign) NSTimeInterval fastEscalationAt;

// Vision OCR fallback (v0.5.0): finds skip/close text that is drawn without readable UIKit text.
@property (nonatomic, assign) NSTimeInterval lastActivationTime;
@property (nonatomic, assign) BOOL ocrBusy;
@property (nonatomic, assign) NSTimeInterval lastOCRTime;
@property (nonatomic, assign) NSTimeInterval ocrVerifyUntil;
@property (nonatomic, copy) NSString *ocrPendingNorm;
@property (nonatomic, copy) NSString *ocrPendingText;
@property (nonatomic, assign) CGPoint ocrPendingPoint;
@property (nonatomic, assign) NSTimeInterval ocrPendingSince;
@property (nonatomic, assign) CGFloat ocrPendingScore;
@property (nonatomic, assign) float ocrPendingConfidence;
@property (nonatomic, copy) NSString *ocrPendingReason;
@property (nonatomic, copy) NSString *ocrSuppressNorm;
@property (nonatomic, assign) NSTimeInterval ocrSuppressUntil;
@property (nonatomic, assign) NSTimeInterval ocrLastNoMatchLogTime;
@property (nonatomic, assign) NSTimeInterval ocrLastTextDumpTime;
@property (nonatomic, copy) NSString *ocrTapAttemptNorm;
@property (nonatomic, assign) NSInteger ocrTapAttempt;
@property (nonatomic, weak) UIView *ocrTapHitView;
@property (nonatomic, copy) NSString *ocrLastMethod;
@end

@implementation AACManager

+ (instancetype)shared {
    static AACManager *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[AACManager alloc] init];
        instance.clickTimes = [NSMutableArray array];
        instance.lastUserTouch = CACurrentMediaTime();
    });
    return instance;
}

#pragma mark - Start

- (void)start {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self start];
        });
        return;
    }
    if (self.started) {
        return;
    }
    NSString *bundleId = [NSBundle mainBundle].bundleIdentifier;
    if (bundleId.length == 0) {
        return;
    }
    if ([[[NSBundle mainBundle].bundlePath pathExtension] isEqualToString:@"appex"]) {
        return;
    }
    if (NSClassFromString(@"UIApplication") == nil) {
        return;
    }

    self.started = YES;
    self.bundleId = bundleId;
    self.config = [AACConfig shared];
    [self.config loadIfNeeded];

    if ([bundleId hasPrefix:@"com.apple."] && ![self.config boolForKey:@"allowSystemApps"]) {
        AACLogI(@"skip system app %@ (allowSystemApps=false)", bundleId);
        return;
    }
    if (![self.config boolForKey:@"enabled"]) {
        AACLogI(@"disabled by config: %@", bundleId);
        return;
    }

    [self installSendEventHook];

    self.scanner = [[AACScanner alloc] init];
    [self resetTouchQuietForLaunch];
    self.lastActivationTime = CACurrentMediaTime();
    self.overlay = [[AACOverlay alloc] initWithConfig:self.config delegate:self];
    if ([self.config boolForKey:@"showFloatingBall"]) {
        [self.overlay install];
    }

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(appDidBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(appWillResignActive:) name:UIApplicationWillResignActiveNotification object:nil];
    [center addObserver:self selector:@selector(appDidEnterBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [center addObserver:self selector:@selector(windowDidBecomeVisible:) name:UIWindowDidBecomeVisibleNotification object:nil];

    // v0.3.1 adaptive scanning: start fast (a splash ad may already be showing); tick() drops to
    // idleScanIntervalMs when no ad signal has been seen for 2s, and the timer is stopped while
    // the app is in the background.
    [self startTimerWithInterval:[self fastScanInterval]];

    NSString *version = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    BOOL realTouchReady = [AACClicker isTouchSynthAvailable];
    NSString *clickMode = [self.config stringForKey:@"clickMode"];
    if (clickMode.length == 0) {
        clickMode = @"auto";
    }
    AACLogI(@"AdAutoClicker started: bundle=%@ v%@ auto=%@ scoreThreshold=%.0f clickMode=%@ realtouch=%@ gestureFallback=%@ imageOnlyDetection=%@ waitCountdown=%@ semanticFallback=%@",
            bundleId, version,
            [self.config boolForKey:@"autoClickEnabled"] ? @"ON" : @"OBSERVE",
            [self.config doubleForKey:@"scoreThreshold"],
            clickMode,
            realTouchReady ? @"builtin" : @"NO",
            [self.config boolForKey:@"enableGestureFallback"] ? @"YES" : @"NO",
            [self.config boolForKey:@"detectImageOnlyButtons"] ? @"YES" : @"NO",
            [self.config boolForKey:@"waitCountdownBeforeClick"] ? @"YES" : @"NO",
            [self.config boolForKey:@"enableSemanticFallback"] ? @"YES" : @"NO");
    if (!realTouchReady) {
        AACLogE(@"hint: built-in real touch is unavailable on this iOS build (private UITouch/"
                @"UITouchesEvent layout changed); clicks fall back to UIControl events");
    }
    [AACClicker logTouchSynthDiagnostics];
    [AACClicker enableTouchSynthVerboseLogging];

    if ([self.config boolForKey:@"showLaunchToast"]) {
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            AACManager *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            BOOL autoClick = [strongSelf.config boolForKey:@"autoClickEnabled"];
            [strongSelf.overlay showToast:autoClick ? @"AdAutoClicker：自动点击已开启" : @"AdAutoClicker：观察模式，点悬浮球设置"];
        });
    }
}

/// A cold launch is followed almost immediately by the app's splash ad, so the full user-touch
/// quiet period would eat the first second of a ~5s splash. Launches only wait launchTouchQuiet
/// (default 0.5s); real finger touches still wait the full userTouchQuiet.
- (void)resetTouchQuietForLaunch {
    NSTimeInterval quiet = MAX(0.0, [self.config doubleForKey:@"userTouchQuiet"]);
    NSTimeInterval launchQuiet = MIN(quiet, MAX(0.0, [self.config doubleForKey:@"launchTouchQuiet"]));
    self.lastUserTouch = CACurrentMediaTime() - (quiet - launchQuiet);
}

#pragma mark - Scan timer / three-finger reveal

- (NSTimeInterval)fastScanInterval {
    return MAX(0.1, [self.config doubleForKey:@"scanIntervalMs"] / 1000.0);
}

- (NSTimeInterval)idleScanInterval {
    NSTimeInterval idle = MAX(0.2, [self.config doubleForKey:@"idleScanIntervalMs"] / 1000.0);
    return MAX([self fastScanInterval], idle);
}

- (void)startTimerWithInterval:(NSTimeInterval)interval {
    if (self.timer && fabs(self.currentScanInterval - interval) < 0.01) {
        return;
    }
    [self.timer invalidate];
    self.currentScanInterval = interval;
    self.timer = [NSTimer timerWithTimeInterval:interval target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)stopTimer {
    [self.timer invalidate];
    self.timer = nil;
    self.currentScanInterval = 0.0;
}

/// Coalesces event-driven wake-ups (app became active / a window became visible) into one extra
/// scan on the next main-queue turn instead of waiting for the idle timer.
- (void)scheduleImmediateTick {
    if (self.tickScheduled || ![NSThread isMainThread]) {
        return;
    }
    self.tickScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        AACManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf.tickScheduled = NO;
        [strongSelf tick];
    });
}

- (void)handleThreeFingerPress {
    if (!self.started || !self.overlay) {
        return;
    }
    NSTimeInterval now = CACurrentMediaTime();
    if ((now - self.lastThreeFingerRevealTime) < 1.0) {
        return;
    }
    self.lastThreeFingerRevealTime = now;
    NSTimeInterval seconds = MAX(1.0, [self.config doubleForKey:@"ballRevealSeconds"]);
    AACLogI(@"three-finger press: revealing floating ball for %.0fs", seconds);
    [self.overlay revealBallForSeconds:seconds];
}

#pragma mark - Manual timed coordinate taps (config "coordTaps")

- (NSArray<NSDictionary *> *)coordTapItems {
    NSArray *raw = [self.config arrayForKey:@"coordTaps"];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    for (id object in raw) {
        if ([object isKindOfClass:[NSDictionary class]]) {
            [items addObject:(NSDictionary *)object];
        }
    }
    return items;
}

- (void)cancelPendingCoordTaps {
    self.coordTapGeneration += 1;
}

/// Re-schedules every enabled coordinate tap for this activation. Items run strictly as configured
/// (their own delay from the moment the app becomes active, no jitter and no detection checks);
/// "launch" items only run on the first activation of the process, "foreground" items every time.
- (void)scheduleCoordTapsForActivation:(NSInteger)activation {
    self.coordTapGeneration += 1;
    NSInteger generation = self.coordTapGeneration;
    if (!self.started) {
        return;
    }
    NSArray<NSDictionary *> *items = [self coordTapItems];
    if (items.count == 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    for (NSDictionary *item in items) {
        id enabledValue = item[@"enabled"];
        BOOL enabled = enabledValue ? [enabledValue boolValue] : YES;
        if (!enabled) {
            continue;
        }
        NSString *trigger = [item[@"trigger"] isKindOfClass:[NSString class]] ? item[@"trigger"] : @"foreground";
        if ([trigger isEqualToString:@"launch"] && activation > 1) {
            continue;
        }
        if (![item[@"x"] respondsToSelector:@selector(doubleValue)] || ![item[@"y"] respondsToSelector:@selector(doubleValue)]) {
            AACLogE(@"coord tap skipped: item has no numeric x/y: %@", item);
            continue;
        }
        double delay = 0.0;
        id delayValue = item[@"delaySeconds"];
        if ([delayValue respondsToSelector:@selector(doubleValue)]) {
            delay = [delayValue doubleValue];
        }
        if (!isfinite(delay) || delay < 0.0) {
            delay = 0.0;
        }
        if (delay > 3600.0) {
            delay = 3600.0;
        }
        double nx = AACUnitCoordValue(item[@"x"]);
        double ny = AACUnitCoordValue(item[@"y"]);
        AACLogI(@"coord tap scheduled (activation #%ld): delay=%.2fs trigger=%@ point=(%.3f, %.3f)",
                (long)activation, delay, trigger, nx, ny);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            AACManager *strongSelf = weakSelf;
            if (!strongSelf || strongSelf.coordTapGeneration != generation) {
                return; // cancelled (app left the foreground) or superseded by a newer activation
            }
            [strongSelf fireCoordTap:item activation:activation];
        });
    }
}

- (NSArray<UIWindow *> *)coordTapWindowsTopFirst {
    NSArray<UIWindow *> *windows = [UIApplication sharedApplication].windows;
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:windows.count];
    for (NSUInteger i = 0; i < windows.count; i++) {
        [order addObject:@(i)];
    }
    [order sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        UIWindow *wa = windows[a.unsignedIntegerValue];
        UIWindow *wb = windows[b.unsignedIntegerValue];
        if (wa.windowLevel != wb.windowLevel) {
            return wa.windowLevel > wb.windowLevel ? NSOrderedAscending : NSOrderedDescending;
        }
        // -windows is back-to-front; a higher index is closer to the front.
        if (a.unsignedIntegerValue != b.unsignedIntegerValue) {
            return a.unsignedIntegerValue > b.unsignedIntegerValue ? NSOrderedAscending : NSOrderedDescending;
        }
        return NSOrderedSame;
    }];
    NSMutableArray<UIWindow *> *result = [NSMutableArray arrayWithCapacity:windows.count];
    for (NSNumber *index in order) {
        UIWindow *window = windows[index.unsignedIntegerValue];
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window.bounds.size.width < 1.0 || window.bounds.size.height < 1.0) {
            continue;
        }
        [result addObject:window];
    }
    return result;
}

- (void)fireCoordTap:(NSDictionary *)item activation:(NSInteger)activation {
    if (!self.started) {
        return;
    }
    double nx = AACUnitCoordValue(item[@"x"]);
    double ny = AACUnitCoordValue(item[@"y"]);
    double delay = [item[@"delaySeconds"] respondsToSelector:@selector(doubleValue)] ? [item[@"delaySeconds"] doubleValue] : 0.0;
    NSString *trigger = [item[@"trigger"] isKindOfClass:[NSString class]] ? item[@"trigger"] : @"foreground";
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) {
        AACLogI(@"coord tap cancelled: app is not active");
        return;
    }
    if ([self.overlay isBusy]) {
        AACLogI(@"coord tap skipped: floating-ball menu / panel is open");
        return;
    }
    if (![self.config boolForKey:@"autoClickEnabled"]) {
        AACLogI(@"coord tap skipped: observation mode (autoClickEnabled=NO)");
        return;
    }
    if (![AACRealTouch isAvailable]) {
        AACLogE(@"coord tap: built-in real touch unavailable on this iOS build");
        return;
    }
    CGSize screenSize = [UIScreen mainScreen].bounds.size;
    if (screenSize.width < 1.0 || screenSize.height < 1.0) {
        AACLogE(@"coord tap skipped: invalid screen bounds");
        return;
    }
    CGPoint screenPoint = CGPointMake(nx * screenSize.width, ny * screenSize.height);

    UIWindow *targetWindow = nil;
    UIView *hitView = nil;
    CGPoint pointInWindow = CGPointZero;
    for (UIWindow *window in [self coordTapWindowsTopFirst]) {
        if (AACIsOwnOverlayWindow(window) || AACIsSystemChromeWindow(window)) {
            continue;
        }
        CGPoint point = CGPointZero;
        @try {
            point = [window convertPoint:screenPoint fromWindow:nil];
        } @catch (NSException *exception) {
            continue;
        }
        if (!CGRectContainsPoint(window.bounds, point)) {
            continue;
        }
        UIView *hit = [window hitTest:point withEvent:nil];
        if (!hit || hit == window) {
            continue;
        }
        targetWindow = window;
        hitView = hit;
        pointInWindow = point;
        break;
    }
    if (!targetWindow || !hitView) {
        AACLogE(@"coord tap: no tappable window at (%.3f, %.3f) -> screen (%.1f, %.1f); skipped",
                nx, ny, screenPoint.x, screenPoint.y);
        return;
    }
    AACLogI(@"coord tap fire: activation #%ld delay=%.2fs trigger=%@ point=(%.3f, %.3f) screen=(%.1f, %.1f) window=%@ hit=%@",
            (long)activation, delay, trigger, nx, ny, screenPoint.x, screenPoint.y,
            NSStringFromClass([targetWindow class]), NSStringFromClass([hitView class]));
    // React Native (RCTTouchHandler / RCTSurfaceTouchHandler) and some ad-SDK custom recognizers
    // ignore touches injected via [window sendEvent:] and only listen to their own gesture
    // recognizer callbacks. When the hit chain carries one of those, feed the synthetic tap
    // straight into the recognizer(s) first; fall back to the real-touch path when nothing took it.
    BOOL preferGestureFeed = [AACClicker preferGestureFeedAtWindowPoint:pointInWindow inWindow:targetWindow];
    if (preferGestureFeed) {
        BOOL fed = [AACClicker feedSyntheticTapToGesturesAtWindowPoint:pointInWindow inWindow:targetWindow];
        AACLogI(@"coord tap gesture path: preferGestureFeed=1 fed=%d point=(%.3f, %.3f) window=%@ hit=%@",
                fed, nx, ny, NSStringFromClass([targetWindow class]), NSStringFromClass([hitView class]));
        if (fed) {
            return;
        }
        AACLogI(@"coord tap gesture path: no recognizer accepted the synthetic tap, falling back to real touch");
    }
    [AACRealTouch tapInWindow:targetWindow atPoint:pointInWindow duration:0.08 completion:^(BOOL finished) {
        AACLogI(@"coord tap finished: finished=%d point=(%.3f, %.3f) window=%@ hit=%@",
                finished, nx, ny, NSStringFromClass([targetWindow class]), NSStringFromClass([hitView class]));
    }];
}

- (void)installSendEventHook {
    static BOOL installed = NO;
    if (installed) {
        return;
    }
    installed = YES;
    Method original = class_getInstanceMethod([UIApplication class], @selector(sendEvent:));
    Method swizzled = class_getInstanceMethod([UIApplication class], @selector(aac_sendEvent:));
    if (original && swizzled) {
        method_exchangeImplementations(original, swizzled);
    }
}

- (void)recordUserTouch {
    self.lastUserTouch = CACurrentMediaTime();
}

- (void)clearOCRPending {
    self.ocrPendingNorm = nil;
    self.ocrPendingText = nil;
    self.ocrPendingPoint = CGPointZero;
    self.ocrPendingSince = 0.0;
    self.ocrPendingScore = 0.0;
    self.ocrPendingConfidence = 0.0f;
    self.ocrPendingReason = nil;
}

#pragma mark - OCR text detection (Vision fallback, v0.5.0)

/// Composites the visible app windows (excluding the tweak's own overlay and system chrome) into
/// one screenshot at up to 2x scale. Main thread only.
- (UIImage *)ocrScreenshot {
    CGSize size = [UIScreen mainScreen].bounds.size;
    if (size.width < 1.0 || size.height < 1.0) {
        return nil;
    }
    CGFloat scale = [UIScreen mainScreen].scale;
    if (scale < 1.0) {
        scale = 1.0;
    }
    if (scale > 3.0) {
        scale = 3.0;
    }
    NSMutableArray<UIWindow *> *appWindows = [NSMutableArray array];
    for (UIWindow *window in [self coordTapWindowsTopFirst]) {
        if (AACIsOwnOverlayWindow(window) || AACIsSystemChromeWindow(window)) {
            continue;
        }
        [appWindows addObject:window];
    }
    if (appWindows.count == 0) {
        return nil;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef cg = context.CGContext;
        [[UIColor blackColor] setFill];
        CGContextFillRect(cg, CGRectMake(0.0, 0.0, size.width, size.height));
        // coordTapWindowsTopFirst is front-to-back; draw back-to-front so the topmost ad is visible.
        for (UIWindow *window in [appWindows reverseObjectEnumerator]) {
            if (!window || window.hidden || window.alpha < 0.02) {
                continue;
            }
            CGRect screenRect = window.frame;
            @try {
                screenRect = [window convertRect:window.bounds toWindow:nil];
            } @catch (NSException *exception) {
            }
            CGContextSaveGState(cg);
            CGContextTranslateCTM(cg, screenRect.origin.x, screenRect.origin.y);
            BOOL drawn = NO;
            @try {
                drawn = [window drawViewHierarchyInRect:CGRectMake(0.0, 0.0, window.bounds.size.width, window.bounds.size.height)
                                     afterScreenUpdates:NO];
            } @catch (NSException *exception) {
                drawn = NO;
            }
            if (!drawn) {
                @try {
                    [window.layer renderInContext:cg];
                } @catch (NSException *exception) {
                }
            }
            CGContextRestoreGState(cg);
        }
    }];
}

/// Captures a screenshot on the main thread and runs Vision OCR on a background queue.
- (void)runOCRSilentlyWithCompletion:(void (^)(NSArray<NSDictionary *> *observations, NSString *error))completion {
    if (![NSThread isMainThread] || self.ocrBusy) {
        return;
    }
    UIImage *image = [self ocrScreenshot];
    if (!image) {
        if (completion) {
            completion(nil, @"no screenshot");
        }
        return;
    }
    self.ocrBusy = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = nil;
        NSArray<NSDictionary *> *results = AACRecognizeTextInImage(image, &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            AACManager *strongSelf = weakSelf;
            if (strongSelf) {
                strongSelf.ocrBusy = NO;
            }
            if (completion) {
                completion(results, error);
            }
        });
    });
}

/// Scores one OCR observation against skip words / countdown patterns.
/// Returns nil when it is not a usable skip/close label.
- (NSDictionary *)ocrMatchForObservation:(NSDictionary *)obs {
    NSString *raw = obs[@"text"];
    if (![raw isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trim = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trim.length == 0 || trim.length > 12) {
        return nil;
    }
    float confidence = [obs[@"confidence"] floatValue];
    if (confidence < 0.10f) {
        return nil;
    }
    NSString *norm = AACNormalizeText(trim);
    if (norm.length == 0) {
        return nil;
    }
    for (NSString *word in [self.config arrayForKey:@"riskyWords"]) {
        if (![word isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *normalizedWord = AACNormalizeText(word);
        if (normalizedWord.length > 0 && [norm containsString:normalizedWord]) {
            return nil;
        }
    }
    BOOL textHit = NO;
    BOOL exactHit = NO;
    BOOL matchedSpecific = NO;
    BOOL matchedSymbolOnly = NO;
    for (NSString *target in [self.config arrayForKey:@"targetTexts"]) {
        if (![target isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *normalizedTarget = AACNormalizeText(target);
        if (normalizedTarget.length == 0) {
            continue;
        }
        if ([norm containsString:normalizedTarget]) {
            textHit = YES;
            if ([norm isEqualToString:normalizedTarget]) {
                exactHit = YES;
            }
            BOOL generic = [normalizedTarget isEqualToString:@"关闭"] || [normalizedTarget isEqualToString:@"close"];
            BOOL symbol = normalizedTarget.length == 1 && ![normalizedTarget canBeConvertedToEncoding:NSASCIIStringEncoding];
            if (symbol) {
                matchedSymbolOnly = YES;
            } else if (!generic) {
                matchedSpecific = YES;
            }
        }
    }
    if (matchedSpecific) {
        matchedSymbolOnly = NO;
    }
    BOOL countdown = AACTextMatchesPatterns(trim, [self.config arrayForKey:@"countdownPatterns"]);
    if (!textHit && !countdown) {
        return nil;
    }
    CGFloat x = [obs[@"x"] doubleValue];
    CGFloat y = [obs[@"y"] doubleValue];
    CGFloat w = [obs[@"w"] doubleValue];
    CGFloat h = [obs[@"h"] doubleValue];
    if (w <= 0.0 || h <= 0.0) {
        return nil;
    }
    CGFloat cx = x + w * 0.5;
    CGFloat cy = y + h * 0.5;
    CGFloat area = w * h;
    if (area > 0.20) {
        return nil; // a big OCR block is content text, never a skip button label
    }
    BOOL corner = (cx >= 0.60 && cy <= 0.35) || (cx >= 0.60 && cy >= 0.65) || (cx <= 0.40 && cy >= 0.65);
    // A bare "关闭/close" is too common in normal app UI: accept it only in a skip corner on a
    // small box, unless the text itself is ad-specific ("关闭广告" etc.) or has a countdown.
    if (!matchedSpecific && !countdown && !corner) {
        return nil;
    }
    if (!corner && area > 0.08) {
        return nil;
    }
    // Symbol-only matches (× / ✕ ...) are the least reliable OCR results: require a confident,
    // small, corner-positioned read and give them no exact/corner bonus so real words win.
    if (matchedSymbolOnly && (confidence < 0.45f || !corner || area > 0.02)) {
        return nil;
    }
    CGFloat score = 5.0;
    NSMutableArray<NSString *> *reasons = [NSMutableArray arrayWithObject:@"OCR文本"];
    if (exactHit && !matchedSymbolOnly) {
        score += 1.0;
        [reasons addObject:@"精确目标"];
    }
    if (countdown) {
        score += 2.0;
        [reasons addObject:@"倒计时"];
    }
    if (corner && !matchedSymbolOnly) {
        score += 1.0;
        [reasons addObject:@"角落"];
    }
    if (area <= 0.06) {
        score += 1.0;
        [reasons addObject:@"小按钮"];
    }
    return @{
        @"text": trim,
        @"norm": norm,
        @"score": @(score),
        @"reason": [reasons componentsJoinedByString:@"+"],
        @"cx": @(cx),
        @"cy": @(cy),
        @"confidence": @(confidence),
        @"box": [NSString stringWithFormat:@"(%.3f, %.3f, %.3f, %.3f)", x, y, w, h]
    };
}

/// Called from the scan tick when the view-tree scan found no candidate.
- (void)maybeRunOCRInTick {
    if (!self.started || !self.config) {
        return;
    }
    if (![self.config boolForKey:@"enableOCR"]) {
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) {
        return;
    }
    if ([self.overlay isBusy] || self.ocrBusy) {
        return;
    }
    NSTimeInterval now = CACurrentMediaTime();
    if (now < self.ocrVerifyUntil) {
        return;
    }
    NSTimeInterval foregroundWindow = [self.config doubleForKey:@"ocrForegroundSeconds"];
    BOOL hotWindow = (foregroundWindow <= 0.0 || self.lastActivationTime <= 0.0
                      || (now - self.lastActivationTime) <= foregroundWindow);
    NSTimeInterval intervalMs = hotWindow ? [self.config doubleForKey:@"ocrIntervalMs"]
                                          : [self.config doubleForKey:@"ocrIdleIntervalMs"];
    if (intervalMs <= 0.0) {
        return; // idle OCR disabled
    }
    NSTimeInterval interval = MAX(0.3, intervalMs / 1000.0);
    if ((now - self.lastOCRTime) < interval) {
        return;
    }
    self.lastOCRTime = now;
    __weak typeof(self) weakSelf = self;
    [self runOCRSilentlyWithCompletion:^(NSArray<NSDictionary *> *observations, NSString *error) {
        AACManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSTimeInterval doneAt = CACurrentMediaTime();
        if (!observations) {
            if (error.length > 0 && (doneAt - strongSelf.ocrLastNoMatchLogTime) > 5.0) {
                strongSelf.ocrLastNoMatchLogTime = doneAt;
                AACLogE(@"ocr unavailable: %@", error);
            }
            return;
        }
        [strongSelf handleOCRObservations:observations now:doneAt];
    }];
}

- (void)handleOCRObservations:(NSArray<NSDictionary *> *)observations now:(NSTimeInterval)now {
    if (!self.started || [self.overlay isBusy]) {
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) {
        return;
    }
    NSDictionary *best = nil;
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    NSMutableArray<NSString *> *dumpParts = [NSMutableArray array];
    for (NSDictionary *obs in observations) {
        NSString *text = obs[@"text"];
        if (![text isKindOfClass:[NSString class]]) {
            continue;
        }
        if (texts.count < 6 && text.length <= 16) {
            [texts addObject:text];
        }
        if (dumpParts.count < 10 && text.length <= 16) {
            [dumpParts addObject:[NSString stringWithFormat:@"%@@(%.2f,%.2f,%.2f,%.2f,c%.2f)",
                                  text,
                                  [obs[@"x"] doubleValue], [obs[@"y"] doubleValue],
                                  [obs[@"w"] doubleValue], [obs[@"h"] doubleValue],
                                  [obs[@"confidence"] floatValue]]];
        }
        NSDictionary *match = [self ocrMatchForObservation:obs];
        if (match && (!best || [match[@"score"] doubleValue] > [best[@"score"] doubleValue])) {
            best = match;
        }
    }
    if (dumpParts.count > 0 && (now - self.ocrLastTextDumpTime) > 2.0) {
        self.ocrLastTextDumpTime = now;
        AACLogD(@"ocr texts: %@", [dumpParts componentsJoinedByString:@" | "]);
    }
    if (!best) {
        if (self.ocrPendingNorm.length > 0) {
            AACLogD(@"ocr pending cleared: text gone (%@)", self.ocrPendingText ?: @"");
        }
        [self clearOCRPending];
        NSString *joined = [texts componentsJoinedByString:@" | "];
        NSString *lower = joined.lowercaseString;
        BOOL interesting = [lower containsString:@"广告"] || [lower containsString:@"跳过"]
            || [lower containsString:@"关闭"] || [lower containsString:@"skip"]
            || [lower containsString:@"close"] || [lower containsString:@"×"];
        if (interesting && (now - self.ocrLastNoMatchLogTime) > 3.0) {
            self.ocrLastNoMatchLogTime = now;
            AACLogD(@"ocr no-match texts: %@", joined);
        }
        return;
    }
    NSString *norm = best[@"norm"];
    if (self.ocrSuppressNorm.length > 0 && [self.ocrSuppressNorm isEqualToString:norm] && now < self.ocrSuppressUntil) {
        return;
    }
    CGPoint point = CGPointMake([best[@"cx"] doubleValue], [best[@"cy"] doubleValue]);
    BOOL samePending = self.ocrPendingNorm.length > 0
        && [self.ocrPendingNorm isEqualToString:norm]
        && fabs(self.ocrPendingPoint.x - point.x) <= 0.10
        && fabs(self.ocrPendingPoint.y - point.y) <= 0.10;
    if (!samePending) {
        [self clearOCRPending];
        self.ocrPendingNorm = norm;
        self.ocrPendingText = best[@"text"];
        self.ocrPendingPoint = point;
        self.ocrPendingSince = now;
        self.ocrPendingScore = [best[@"score"] doubleValue];
        self.ocrPendingConfidence = [best[@"confidence"] floatValue];
        self.ocrPendingReason = best[@"reason"];
        BOOL autoClick = [self.config boolForKey:@"autoClickEnabled"];
        AACLogI(@"%@ text=%@ score=%.1f conf=%.2f box=%@ reason=%@",
                autoClick ? @"ocr candidate" : @"ocr would-click",
                self.ocrPendingText, self.ocrPendingScore, self.ocrPendingConfidence,
                best[@"box"] ?: @"-", self.ocrPendingReason ?: @"OCR");
        // OCR cadence can be slower than the scan timer: kick one confirmation pass after
        // ocrStableSeconds so a real popup is tapped quickly, then act on the second sighting.
        NSTimeInterval stable = MAX(0.2, [self.config doubleForKey:@"ocrStableSeconds"]);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(stable * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            AACManager *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (strongSelf.ocrPendingNorm.length == 0 || strongSelf.ocrBusy) {
                return;
            }
            if (CACurrentMediaTime() < strongSelf.ocrVerifyUntil) {
                return;
            }
            [strongSelf runOCRSilentlyWithCompletion:^(NSArray<NSDictionary *> *observations, NSString *error) {
                AACManager *strongSelf2 = weakSelf;
                if (!strongSelf2 || !observations) {
                    return;
                }
                [strongSelf2 handleOCRObservations:observations now:CACurrentMediaTime()];
            }];
        });
        return;
    }
    NSTimeInterval stable = MAX(0.2, [self.config doubleForKey:@"ocrStableSeconds"]);
    if ((now - self.ocrPendingSince) < stable) {
        return;
    }
    if (![self.config boolForKey:@"autoClickEnabled"]) {
        return;
    }
    [self tapOCRCandidateWithText:self.ocrPendingText
                             norm:norm
                            point:point
                            score:self.ocrPendingScore
                           reason:self.ocrPendingReason
                       confidence:self.ocrPendingConfidence];
}

- (void)tapOCRCandidateWithText:(NSString *)text
                           norm:(NSString *)norm
                          point:(CGPoint)unitPoint
                          score:(CGFloat)score
                         reason:(NSString *)reason
                     confidence:(float)confidence {
    if (!self.started) {
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) {
        return;
    }
    if ([self.overlay isBusy]) {
        return;
    }
    if (![self.config boolForKey:@"autoClickEnabled"]) {
        return;
    }
    NSTimeInterval now = CACurrentMediaTime();
    if (now < self.chainPauseUntil) {
        AACLogD(@"ocr tap deferred: chain pause active");
        return;
    }
    if ((now - self.lastUserTouch) < [self.config doubleForKey:@"userTouchQuiet"]) {
        AACLogD(@"ocr tap deferred: user touch quiet");
        return;
    }
    if (now < self.nextClickAllowedTime) {
        return;
    }
    [self pruneClickTimes:now];
    if ((NSInteger)self.clickTimes.count >= [self.config integerForKey:@"maxPerMinute"]) {
        AACLogD(@"ocr tap deferred: maxPerMinute reached");
        return;
    }
    CGSize screenSize = [UIScreen mainScreen].bounds.size;
    if (screenSize.width < 1.0 || screenSize.height < 1.0) {
        return;
    }
    CGPoint screenPoint = CGPointMake(unitPoint.x * screenSize.width, unitPoint.y * screenSize.height);
    UIWindow *targetWindow = nil;
    UIView *hitView = nil;
    CGPoint pointInWindow = CGPointZero;
    for (UIWindow *window in [self coordTapWindowsTopFirst]) {
        if (AACIsOwnOverlayWindow(window) || AACIsSystemChromeWindow(window)) {
            continue;
        }
        CGPoint point = CGPointZero;
        @try {
            point = [window convertPoint:screenPoint fromWindow:nil];
        } @catch (NSException *exception) {
            continue;
        }
        if (!CGRectContainsPoint(window.bounds, point)) {
            continue;
        }
        UIView *hit = [window hitTest:point withEvent:nil];
        if (!hit || hit == window) {
            continue;
        }
        targetWindow = window;
        hitView = hit;
        pointInWindow = point;
        break;
    }
    if (!targetWindow || !hitView) {
        AACLogE(@"ocr tap skipped: no tappable window at (%.3f, %.3f) for %@",
                unitPoint.x, unitPoint.y, text);
        return;
    }
    BOOL preferGesture = [AACClicker preferGestureFeedAtWindowPoint:pointInWindow inWindow:targetWindow];
    NSInteger attempt = 0;
    BOOL attemptKnown = (self.ocrTapAttemptNorm.length > 0 && [self.ocrTapAttemptNorm isEqualToString:norm]);
    if (attemptKnown) {
        attempt = self.ocrTapAttempt;
    } else if (preferGesture) {
        // Learned delivery channel (v0.5.6): start the retry cycle at the channel that dismissed
        // this OCR target last time (0 = gesture feed, 1 = real touch, 2 = both).
        NSString *learned = [[AACLearning shared] preferredChannelForSignature:norm];
        if ([learned isEqualToString:@"realtouch"]) {
            attempt = 1;
        } else if ([learned isEqualToString:@"gesture-feed+realtouch"]) {
            attempt = 2;
        } else if ([learned isEqualToString:@"gesture-feed"]) {
            attempt = 0;
        }
        if (learned.length > 0) {
            AACLogI(@"ocr learned channel: %@ -> %@ (start attempt=%ld)", text, learned, (long)attempt);
        }
    }
    // Retry cycles between delivery channels when OCR verify says the text is still visible:
    // 0 = gesture feed (RN/WebView-style recognizers), 1 = real touch ([window sendEvent:]),
    // 2 = both (gesture feed then real touch). Apps whose recognizer needs a real event get their chance.
    NSInteger mode = preferGesture ? (attempt % 3) : 0;
    NSString *method = @"";
    if (preferGesture && (mode == 0 || mode == 2)) {
        BOOL fed = [AACClicker feedSyntheticTapToGesturesAtWindowPoint:pointInWindow inWindow:targetWindow];
        AACLogI(@"ocr gesture path: preferGestureFeed=1 fed=%d text=%@ hit=%@ mode=%ld",
                fed, text, NSStringFromClass([hitView class]), (long)mode);
        if (fed) {
            method = @"gesture-feed";
        }
    }
    if (![method isEqualToString:@"gesture-feed"] || mode == 2) {
        [AACRealTouch tapInWindow:targetWindow atPoint:pointInWindow duration:0.08 completion:^(BOOL finished) {
            AACLogD(@"ocr real touch finished: finished=%d text=%@ hit=%@",
                    finished, text, NSStringFromClass([hitView class]));
        }];
        if (method.length == 0) {
            method = @"realtouch";
        } else {
            method = @"gesture-feed+realtouch";
        }
    }
    if (attempt > 0) {
        self.ocrTapAttemptNorm = norm;
        self.ocrTapAttempt = attempt;
    }
    self.ocrLastMethod = method;
    self.lastClickTime = now;
    [self.clickTimes addObject:@(now)];
    [self pruneClickTimes:now];
    NSTimeInterval cooldownBase = MAX(0.3, [self.config doubleForKey:@"clickCooldown"]);
    self.nextClickAllowedTime = now + cooldownBase;
    if (self.clickChainStart <= 0.0 || (now - self.clickChainStart) > 15.0) {
        self.clickChainStart = now;
        self.clickChainCount = 0;
    }
    self.clickChainCount++;
    NSInteger maxChain = MAX(1, [self.config integerForKey:@"maxChainClicks"]);
    if (self.clickChainCount >= maxChain) {
        NSTimeInterval pause = MAX(1.0, [self.config doubleForKey:@"chainPauseSeconds"]);
        self.chainPauseUntil = now + pause;
        AACLogI(@"chain guard: %ld clicks in a row, pausing %.0fs", (long)self.clickChainCount, pause);
        self.clickChainCount = 0;
        self.clickChainStart = 0.0;
    }
    AACLogI(@"ocr CLICK method=%@ attempt=%ld text=%@ score=%.1f conf=%.2f point=(%.3f, %.3f) screen=(%.1f, %.1f) window=%@ hit=%@ reason=%@",
            method, (long)attempt, text, score, confidence, unitPoint.x, unitPoint.y, screenPoint.x, screenPoint.y,
            NSStringFromClass([targetWindow class]), NSStringFromClass([hitView class]), reason ?: @"OCR");
    self.ocrTapHitView = hitView;
    [self clearOCRPending];
    self.ocrVerifyUntil = now + 1.2;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.55 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AACManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf verifyOCRTapForText:text norm:norm attempt:0];
    });
}

- (void)verifyOCRTapForText:(NSString *)text norm:(NSString *)norm attempt:(NSInteger)attempt {
    if (!self.started) {
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) {
        self.ocrVerifyUntil = 0.0;
        return;
    }
    UIView *tapView = self.ocrTapHitView;
    if (!tapView || !tapView.window || tapView.hidden || tapView.alpha < 0.05) {
        // The popup we tapped is gone. Even if the same OCR text is visible again right away, that
        // is a NEW popup at the same spot (chained "关闭广告" windows): count this tap as success
        // and let the next OCR pass target the new layer instead of suppressing it as a failure.
        self.ocrSuppressNorm = nil;
        self.ocrSuppressUntil = 0.0;
        self.ocrTapAttemptNorm = nil;
        self.ocrTapAttempt = 0;
        self.ocrVerifyUntil = 0.0;
        if (self.ocrLastMethod.length > 0) {
            [[AACLearning shared] recordSuccessForSignature:norm channel:self.ocrLastMethod];
        }
        AACLogI(@"ocr verify OK: target view gone after click (%@)%@", text,
                attempt == 0 ? @"" : @" [retry]");
        [self.overlay showToast:@"已自动点击"];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self runOCRSilentlyWithCompletion:^(NSArray<NSDictionary *> *observations, NSString *error) {
        AACManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!observations) {
            strongSelf.ocrVerifyUntil = 0.0;
            return;
        }
        BOOL still = NO;
        for (NSDictionary *obs in observations) {
            NSDictionary *match = [strongSelf ocrMatchForObservation:obs];
            if (match && [match[@"norm"] isEqualToString:norm]) {
                still = YES;
                break;
            }
        }
        if (still && attempt == 0) {
            // Give a closing animation one more look before treating the tap as failed.
            __weak typeof(strongSelf) weakSelf2 = strongSelf;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                AACManager *strongSelf2 = weakSelf2;
                if (!strongSelf2) {
                    return;
                }
                [strongSelf2 verifyOCRTapForText:text norm:norm attempt:1];
            });
            return;
        }
        if (still) {
            NSInteger nextAttempt = (strongSelf.ocrTapAttemptNorm.length > 0 && [strongSelf.ocrTapAttemptNorm isEqualToString:norm])
                ? strongSelf.ocrTapAttempt
                : 0;
            strongSelf.ocrTapAttemptNorm = norm;
            strongSelf.ocrTapAttempt = nextAttempt + 1;
            NSTimeInterval suppress = MAX(1.0, [strongSelf.config doubleForKey:@"ocrFailureSuppressSeconds"]);
            strongSelf.ocrSuppressNorm = norm;
            strongSelf.ocrSuppressUntil = CACurrentMediaTime() + suppress;
            if (strongSelf.ocrLastMethod.length > 0) {
                [[AACLearning shared] recordFailureForSignature:norm channel:strongSelf.ocrLastMethod];
            }
            AACLogI(@"ocr verify failed: text still visible after click (%@); suppressing %.0fs, next delivery attempt=%ld",
                    text, suppress, (long)strongSelf.ocrTapAttempt);
        } else {
            strongSelf.ocrSuppressNorm = nil;
            strongSelf.ocrSuppressUntil = 0.0;
            strongSelf.ocrTapAttemptNorm = nil;
            strongSelf.ocrTapAttempt = 0;
            strongSelf.ocrTapHitView = nil;
            if (strongSelf.ocrLastMethod.length > 0) {
                [[AACLearning shared] recordSuccessForSignature:norm channel:strongSelf.ocrLastMethod];
            }
            AACLogI(@"ocr verify OK: text gone after click (%@)", text);
            [strongSelf.overlay showToast:@"已自动点击"];
        }
        strongSelf.ocrVerifyUntil = 0.0;
    }];
}

#pragma mark - Notifications

- (void)appDidBecomeActive:(NSNotification *)notification {
    [self resetTouchQuietForLaunch];
    [self resetPending];
    [self.overlay ensureOnTop];
    NSTimeInterval now = CACurrentMediaTime();
    self.lastAdSignalTime = now;
    self.lastActivationTime = now;
    self.lastOCRTime = 0.0;
    self.ocrVerifyUntil = 0.0;
    self.ocrSuppressNorm = nil;
    self.ocrSuppressUntil = 0.0;
    self.ocrTapAttemptNorm = nil;
    self.ocrTapAttempt = 0;
    [self clearOCRPending];
    [self startTimerWithInterval:[self fastScanInterval]];
    [self scheduleImmediateTick];
    self.activationCount += 1;
    [self scheduleCoordTapsForActivation:self.activationCount];
}

- (void)appWillResignActive:(NSNotification *)notification {
    [self resetPending];
    [self cancelPendingCoordTaps];
    [self clearOCRPending];
    self.ocrVerifyUntil = 0.0;
    [self stopTimer]; // no scanning while the app is not active
}

- (void)appDidEnterBackground:(NSNotification *)notification {
    [self resetPending];
    [self cancelPendingCoordTaps];
    [self clearOCRPending];
    self.ocrVerifyUntil = 0.0;
    [self stopTimer];
}

- (void)windowDidBecomeVisible:(NSNotification *)notification {
    // A splash-ad SDK may create its own high-level window at any time; re-raise immediately and
    // scan right away instead of waiting for the (possibly idle) timer.
    if ([NSThread isMainThread]) {
        [self.overlay ensureOnTop];
        [self scheduleImmediateTick];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.overlay ensureOnTop];
            [self scheduleImmediateTick];
        });
    }
}

/// Switches between fast (candidate / ad layer present) and idle scanning. Runs only while the
/// timer is alive, so a backgrounded app never restarts scanning from here.
- (void)updateScanIntervalWithSignal:(BOOL)adSignal now:(NSTimeInterval)now {
    if (!self.timer) {
        return;
    }
    if (adSignal) {
        self.lastAdSignalTime = now;
    }
    BOOL active = adSignal || (now - self.lastAdSignalTime) < 2.0;
    NSTimeInterval desired = active ? [self fastScanInterval] : [self idleScanInterval];
    if (fabs(self.currentScanInterval - desired) > 0.01) {
        AACLogD(@"scan interval -> %.0fms (%@)", desired * 1000.0, active ? @"ad signal" : @"idle");
        [self startTimerWithInterval:desired];
    }
}

#pragma mark - Scanning / clicking

- (void)resetPending {
    self.pendingKey = nil;
    self.pendingView = nil;
    self.pendingSince = 0.0;
    self.pendingJitter = 0.0;
}

- (void)pruneClickTimes:(NSTimeInterval)now {
    NSIndexSet *expired = [self.clickTimes indexesOfObjectsPassingTest:^BOOL(NSNumber *obj, NSUInteger idx, BOOL *stop) {
        return (now - obj.doubleValue) >= 60.0;
    }];
    if (expired.count > 0) {
        [self.clickTimes removeObjectsAtIndexes:expired];
    }
}

- (void)logCandidate:(AACMatch *)match {
    if (!match) {
        self.lastCandidateKey = nil;
        return;
    }
    NSTimeInterval now = CACurrentMediaTime();
    NSTimeInterval logInterval = MAX(0.5, [self.config doubleForKey:@"observeLogInterval"]);
    if ([match.key isEqualToString:self.lastCandidateKey ?: @""] && (now - self.lastCandidateLogTime) < logInterval) {
        return;
    }
    self.lastCandidateKey = match.key;
    self.lastCandidateLogTime = now;

    BOOL autoClick = [self.config boolForKey:@"autoClickEnabled"];
    id ruleName = match.rule[@"name"];
    AACLogI(@"%@ score=%.1f cls=%@ text=%@ frame=%@ reason=%@ rule=%@",
            autoClick ? @"candidate" : @"would-click",
            match.score,
            NSStringFromClass([match.view class]),
            AACExtractText(match.view),
            NSStringFromCGRect(AACRelativeFrame(match.view, match.view.window)),
            match.reason,
            [ruleName isKindOfClass:[NSString class]] && [ruleName length] > 0 ? ruleName : @"-");
}

- (void)logTopCandidates:(NSArray<AACMatch *> *)matches {
    if (matches.count == 0) {
        return;
    }
    NSTimeInterval now = CACurrentMediaTime();
    NSTimeInterval logInterval = MAX(0.5, [self.config doubleForKey:@"observeLogInterval"]);
    if ((now - self.lastTopCandidatesLogTime) < logInterval) {
        return;
    }
    self.lastTopCandidatesLogTime = now;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSInteger limit = MIN((NSInteger)3, (NSInteger)matches.count);
    for (NSInteger i = 0; i < limit; i++) {
        AACMatch *match = matches[(NSUInteger)i];
        [parts addObject:[NSString stringWithFormat:@"%.1f %@ text=%@ frame=%@ reason=%@",
                          match.score,
                          NSStringFromClass([match.view class]),
                          AACExtractText(match.view),
                          NSStringFromCGRect(AACRelativeFrame(match.view, match.view.window)),
                          match.reason]];
    }
    AACLogD(@"top candidates: %@", [parts componentsJoinedByString:@" | "]);
}

- (void)tick {
    if (![self.config boolForKey:@"enabled"]) {
        return;
    }
    UIApplication *app = [UIApplication sharedApplication];
    if (app.applicationState != UIApplicationStateActive) {
        return;
    }
    if ([self.overlay isBusy]) {
        [self resetPending];
        return;
    }

    NSTimeInterval now = CACurrentMediaTime();
    NSArray<AACMatch *> *matches = [self.scanner scanWithConfig:self.config];
    CGFloat threshold = MAX(1.0, [self.config doubleForKey:@"scoreThreshold"]);
    AACMatch *best = nil;
    for (AACMatch *match in matches) {
        if (match.score >= threshold) {
            best = match;
            break;
        }
    }
    [self logCandidate:best];
    [self logTopCandidates:matches];
    BOOL adSignal = (best != nil);
    if (!adSignal) {
        for (NSString *context in self.scanner.lastAdContexts) {
            if ([context containsString:@"adLayer=1"]) {
                adSignal = YES;
                break;
            }
        }
    }
    [self updateScanIntervalWithSignal:adSignal now:now];
    if (!best) {
        self.overlayCandidateKey = nil;
        [self resetPending];
        // The ad layer is gone: forget the escalation state for the previous candidate.
        if (self.strategyKey && (now - self.lastCandidateSeenTime) > 2.0) {
            self.strategyKey = nil;
            self.strategyStep = 0;
            self.fastEscalation = NO;
            self.fastEscalationKey = nil;
        }
        NSTimeInterval contextInterval = MAX(1.0, [self.config doubleForKey:@"observeLogInterval"]);
        if ((now - self.lastNoCandidateLogTime) >= contextInterval && self.scanner.lastAdContexts.count > 0) {
            self.lastNoCandidateLogTime = now;
            AACLogD(@"no candidate; windows: %@", [self.scanner.lastAdContexts componentsJoinedByString:@" ; "]);
        }
        // UIKit view-tree scan found nothing: fall back to Vision OCR for text that is drawn
        // without readable UIKit text (React Native Fabric / WebView / canvas).
        [self maybeRunOCRInTick];
        return;
    }
    self.lastCandidateSeenTime = now;
    if (![best.key isEqualToString:self.overlayCandidateKey ?: @""]) {
        // A new candidate appeared: make sure the floating ball is above its window (the ad SDK
        // may have created a higher-level window without a visible-window notification).
        self.overlayCandidateKey = best.key;
        [self.overlay ensureOnTop];
    }

    if (now < self.chainPauseUntil) {
        // Chained ad layers: several clicks happened in a row, back off briefly to avoid an endless loop.
        [self resetPending];
        return;
    }
    if ((now - self.lastUserTouch) < [self.config doubleForKey:@"userTouchQuiet"]) {
        [self resetPending];
        return;
    }
    if (now < self.nextClickAllowedTime) {
        return;
    }
    [self pruneClickTimes:now];
    if ((NSInteger)self.clickTimes.count >= [self.config integerForKey:@"maxPerMinute"]) {
        [self resetPending];
        return;
    }

    BOOL fastRetry = (self.fastEscalation && [self.fastEscalationKey isEqualToString:best.key ?: @""] &&
                      now >= self.fastEscalationAt);
    if (fastRetry) {
        // Previous strategy failed: try the next one right away, skipping stability/jitter waits.
        self.fastEscalation = NO;
        AACLogD(@"fast escalation retry for %@", best.key);
    } else {
        if (![best.key isEqualToString:self.pendingKey ?: @""]) {
            self.pendingKey = best.key;
            self.pendingView = best.view;
            self.pendingSince = now;
            // Random extra wait before tapping (0 .. clickDelayJitterMs): breaks the fixed
            // "ad appears -> click at exactly N ms" timing pattern that anti-bot SDKs look for.
            NSInteger jitterMs = MAX(0, [self.config integerForKey:@"clickDelayJitterMs"]);
            self.pendingJitter = jitterMs > 0 ? (NSTimeInterval)arc4random_uniform((uint32_t)jitterMs + 1) / 1000.0 : 0.0;
            AACLogD(@"pending score=%.1f %@ (%@) jitter=%.0fms", best.score, best.key, best.reason, self.pendingJitter * 1000.0);
            return;
        }
        if (self.pendingView != best.view) {
            // Roaming skip button: the view was re-created at another position (or another
            // same-signature control took over). Keep the stability timer and track the newest view.
            self.pendingView = best.view;
            AACLogD(@"pending view changed (moving/re-created): %@", best.key);
        }
        if ((now - self.pendingSince) < ([self.config doubleForKey:@"stableDuration"] + self.pendingJitter)) {
            return;
        }
    }
    if (![self.config boolForKey:@"autoClickEnabled"]) {
        // Observation mode: keep the pending candidate so switching auto on does not need re-stabilizing.
        return;
    }

    UIView *view = best.view;
    NSMutableDictionary *rule = best.rule;
    NSString *clickKey = best.key;
    NSString *clickClass = NSStringFromClass([view class]);
    NSString *clickText = AACExtractText(view);
    CGRect clickFrame = AACRelativeFrame(view, view.window);
    CGFloat clickScore = best.score;
    CGFloat clickThreshold = threshold;

    NSInteger clickCountdown = AACCountdownValue(clickText);
    if ([self.config boolForKey:@"waitCountdownBeforeClick"] && clickCountdown > 1) {
        // Diagnostic mode: only tap once the countdown is nearly over (some SDKs ignore earlier taps).
        if ((now - self.lastCountdownWaitLogTime) > 0.8) {
            self.lastCountdownWaitLogTime = now;
            AACLogD(@"waiting for countdown %ld before click (waitCountdownBeforeClick=true) key=%@",
                    (long)clickCountdown, clickKey);
        }
        return; // keep pending state so the click happens as soon as the countdown reaches <= 1
    }
    [self resetPending];

    if (![clickKey isEqualToString:self.strategyKey ?: @""]) {
        self.strategyKey = clickKey;
        self.strategyStep = AACClickStrategyTouchSynth;
        // Learned channel (v0.5.6): if a previous session found which delivery channel dismisses
        // this target, start with that step instead of walking every strategy again.
        NSString *learnedChannel = nil;
        NSInteger learnedStep = [self learnedStrategyStepForSignature:clickKey channel:&learnedChannel];
        if (learnedStep >= 0) {
            self.strategyStep = learnedStep;
            AACLogI(@"learned channel: %@ -> %@ (step %ld)", clickKey, learnedChannel, (long)learnedStep);
        }
    }
    NSInteger step = self.strategyStep;

    // Aim at the actual "跳过" text label instead of a plain container whose centre may be blank.
    UIView *tapView = AACTapTargetInView(view, [self.config arrayForKey:@"targetTexts"]) ?: view;
    if (tapView != view) {
        AACLogD(@"tap target resolved: container %@ -> %@ text=%@ frame=%@",
                clickClass, NSStringFromClass([tapView class]), AACExtractText(tapView),
                NSStringFromCGRect(AACRelativeFrame(tapView, tapView.window)));
    }

    BOOL allowGesture = [self.config boolForKey:@"enableGestureFallback"];
    NSString *clickMode = [self.config stringForKey:@"clickMode"];
    if (clickMode.length == 0) {
        clickMode = @"auto";
    }
    if (step >= AACClickStrategySemantic && ![self.config boolForKey:@"enableSemanticFallback"]) {
        step = AACClickStrategyTouchSynth; // semantic fallback disabled: restart the cycle
        self.strategyStep = step;
    }
    NSString *mechanism = @"";
    if (step == AACClickStrategyTouchSynth && ![clickMode isEqualToString:@"control"] &&
        [AACClicker preferGestureFeedAtView:tapView]) {
        // The target is handled by an ad-SDK gesture recognizer with no UIControl on its chain
        // (e.g. GDT splash: GDTSystemGestureRecognizer on GDTDLRootView). Real-touch taps at
        // step 0/1 are ignored there, so feed the recognizer directly instead of burning ~1.5s.
        mechanism = [AACClicker performClickOnView:tapView
                                      strategyStep:AACClickStrategyGestureFeed
                              allowGestureFallback:allowGesture
                                         clickMode:clickMode];
        if (mechanism.length > 0) {
            AACLogI(@"gesture-feed first: %@ chain has an ad-SDK gesture recognizer and no enabled "
                    @"UIControl (step 0 -> 3)", clickClass);
            step = AACClickStrategyGestureFeed;
            self.strategyStep = step;
        }
    }
    if (mechanism.length == 0) {
        mechanism = [AACClicker performClickOnView:tapView
                                      strategyStep:step
                               allowGestureFallback:allowGesture
                                          clickMode:clickMode];
    }
    if (mechanism.length == 0) {
        AACLogD(@"click not dispatched: %@ (step=%ld countdown=%ld clickMode=%@ realtouch=%@)",
                clickKey, (long)step, (long)clickCountdown, clickMode,
                [AACClicker isTouchSynthAvailable] ? @"builtin" : @"NO");
        if (rule) {
            [self markRuleFailure:rule];
        }
        [self advanceStrategyAfterFailureForKey:clickKey step:step];
        return;
    }

    self.lastClickTime = now;
    [self.clickTimes addObject:@(now)];
    [self pruneClickTimes:now];

    // Human-like spacing: the cooldown is randomized around clickCooldown instead of being constant.
    NSTimeInterval cooldownBase = MAX(0.3, [self.config doubleForKey:@"clickCooldown"]);
    NSTimeInterval cooldownJitter = MIN(0.6, MAX(0.0, [self.config doubleForKey:@"clickCooldownJitter"]));
    double cooldownRoll = (double)arc4random_uniform(2001) / 1000.0; // 0..2
    double cooldownFactor = (1.0 - cooldownJitter) + cooldownRoll * cooldownJitter;
    NSTimeInterval nextCooldown = cooldownBase * cooldownFactor;
    self.nextClickAllowedTime = now + MAX(0.3, nextCooldown);

    // Chained ad layers: every dispatched click counts towards the chain; after maxChainClicks
    // within a short window we pause for chainPauseSeconds before trying again.
    if (self.clickChainStart <= 0.0 || (now - self.clickChainStart) > 15.0) {
        self.clickChainStart = now;
        self.clickChainCount = 0;
    }
    self.clickChainCount++;
    NSInteger maxChain = MAX(1, [self.config integerForKey:@"maxChainClicks"]);
    if (self.clickChainCount >= maxChain) {
        NSTimeInterval pause = MAX(1.0, [self.config doubleForKey:@"chainPauseSeconds"]);
        self.chainPauseUntil = now + pause;
        AACLogI(@"chain guard: %ld clicks in a row, pausing %.0fs", (long)self.clickChainCount, pause);
        self.clickChainCount = 0;
        self.clickChainStart = 0.0;
    }

    AACLogI(@"CLICK method=%@ step=%ld countdown=%ld score=%.1f rule=%@ cls=%@ text=%@ frame=%@ nextIn=%.1fs chain=%ld",
            mechanism, (long)step, (long)clickCountdown, clickScore, rule[@"name"] ?: @"-",
            clickClass, clickText, NSStringFromCGRect(clickFrame),
            MAX(0.3, nextCooldown), (long)self.clickChainCount);

    __weak typeof(self) weakSelf = self;
    __weak UIView *weakView = view;
    // Snapshot the ad layer this control belongs to, so verify can tell "the same ad is still
    // open" apart from "the click dismissed this ad and a new ad layer appeared right after".
    UIWindow *clickedWindow = view.window;
    UIViewController *clickedVC = AACNearestViewController(view);
    UIView *clickedContainer = AACTopLevelContainer(view);
    // Step 0 gets a two-stage verify (0.4s, then verifyDelay); escalated steps use a single quick
    // check (0.5s) so all strategies fit inside a ~5s splash ad.
    NSTimeInterval firstVerifyDelay = (step == AACClickStrategyTouchSynth) ? 0.4 : 0.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(firstVerifyDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AACManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf evaluateClickForView:weakView
                                     key:clickKey
                           clickedWindow:clickedWindow
                             clickedVC:clickedVC
                       clickedContainer:clickedContainer
                              threshold:clickThreshold
                              mechanism:mechanism
                                   rule:rule
                                   step:step
                       countdownAtClick:clickCountdown
                            verifyRound:0
                           firstVerifyDelay:firstVerifyDelay];
    });
}

- (void)advanceStrategyAfterFailureForKey:(NSString *)clickKey step:(NSInteger)step {
    if (![self.strategyKey isEqualToString:clickKey ?: @""]) {
        self.strategyKey = clickKey;
        self.strategyStep = AACClickStrategyTouchSynth;
    }
    NSInteger nextStep = (step >= AACClickStrategySemantic) ? AACClickStrategyTouchSynth : step + 1;
    if (nextStep == AACClickStrategySemantic && ![self.config boolForKey:@"enableSemanticFallback"]) {
        nextStep = AACClickStrategyTouchSynth;
    }
    self.strategyStep = nextStep;
    // Splash ads close on their own within ~5s, so the next strategy must run right away instead
    // of waiting for the normal cooldown / stability / jitter delays. The scan timer only ticks
    // every scanIntervalMs (250ms), which would otherwise quantize the 0.05s delay up to ~0.3s,
    // so kick an extra tick ourselves.
    NSTimeInterval now = CACurrentMediaTime();
    self.fastEscalation = YES;
    self.fastEscalationKey = clickKey;
    self.fastEscalationAt = now + 0.05;
    self.nextClickAllowedTime = now + 0.05;
    [self resetPending];
    if (nextStep == AACClickStrategyTouchSynth) {
        AACLogE(@"all click strategies failed for %@; restarting from step 0", clickKey);
        [self.overlay showToast:@"点击后控件未消失，换方式重试"];
    } else {
        AACLogD(@"next strategy for %@: step %ld -> %ld (fast retry)", clickKey, (long)step, (long)nextStep);
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf tick];
    });
}

/// Verifies a click at 0.4s and (when still visible) again at verifyDelay, then either marks the
/// rule successful or escalates to the next click strategy for the same ad layer.
- (void)evaluateClickForView:(UIView *)clickedView
                         key:(NSString *)clickKey
               clickedWindow:(UIWindow *)clickedWindow
                   clickedVC:(UIViewController *)clickedVC
             clickedContainer:(UIView *)clickedContainer
                    threshold:(CGFloat)clickThreshold
                    mechanism:(NSString *)mechanism
                         rule:(NSMutableDictionary *)rule
                         step:(NSInteger)step
             countdownAtClick:(NSInteger)clickCountdown
                  verifyRound:(NSInteger)round
             firstVerifyDelay:(NSTimeInterval)firstVerifyDelay {
    BOOL gone = NO;
    if (!clickedView || !clickedView.window || clickedView.hidden || clickedView.alpha < 0.05) {
        gone = YES;
    } else {
        CGRect visibleRect = [clickedView convertRect:clickedView.bounds toView:clickedView.window];
        if (!CGRectIntersectsRect(visibleRect, clickedView.window.bounds)) {
            gone = YES;
        }
    }
    BOOL newLayerDetected = NO;
    if (gone) {
        // A roaming button may be re-created while the SAME ad stays up: if a fresh control
        // with the same identity is still in the same layer, the ad was NOT dismissed -> failure.
        // But chained ads (splash ad A closes -> ad B appears with the same skip button) put the
        // fresh control in a NEW window / VC / container. That means the previous click worked.
        NSArray<AACMatch *> *afterMatches = [self.scanner scanWithConfig:self.config];
        for (AACMatch *match in afterMatches) {
            if (match.score < clickThreshold || ![match.key isEqualToString:clickKey]) {
                continue;
            }
            UIView *freshView = match.view;
            UIWindow *freshWindow = freshView.window;
            UIViewController *freshVC = AACNearestViewController(freshView);
            UIView *freshContainer = AACTopLevelContainer(freshView);
            BOOL sameWindow = (freshWindow == clickedWindow);
            BOOL sameVC = (!clickedVC || !freshVC || freshVC == clickedVC);
            BOOL sameContainer = (freshContainer == clickedContainer) && (clickedContainer.window != nil);
            if (!sameWindow || !sameVC || !sameContainer) {
                gone = YES;
                newLayerDetected = YES;
                AACLogI(@"verify OK: old layer dismissed; same-key control now in a NEW layer "
                        @"(window=%@ vc=%@->%@ container=%@->%@) key=%@",
                        sameWindow ? @"same" : @"changed",
                        NSStringFromClass([clickedVC class]) ?: @"-",
                        NSStringFromClass([freshVC class]) ?: @"-",
                        NSStringFromClass([clickedContainer class]) ?: @"-",
                        NSStringFromClass([freshContainer class]) ?: @"-",
                        clickKey);
            } else {
                gone = NO;
                AACLogD(@"verify: same candidate still present after click: %@", clickKey);
            }
            break;
        }
    }
    if (gone) {
        AACLogI(@"verify OK: control gone after click (%@)%@",
                clickKey, newLayerDetected ? @" [next layer already showing]" : @"");
        if (mechanism.length > 0) {
            [[AACLearning shared] recordSuccessForSignature:clickKey channel:mechanism];
        }
        if (rule) {
            [self markRuleSuccess:rule];
        }
        self.strategyKey = nil;
        self.strategyStep = AACClickStrategyTouchSynth;
        self.fastEscalation = NO;
        self.fastEscalationKey = nil;
        [self.overlay showToast:@"已自动点击"];
        return;
    }

    // Still visible: a real touch on a chain that actually has a UIControl may simply dismiss with
    // an animation slower than 0.4s, so give it a second look at verifyDelay. Everything else
    // (SDK gesture recognizers, plain views, escalated steps) fails fast at 0.4-0.5s so the next
    // strategy runs while the splash ad is still up.
    NSTimeInterval verifyDelay = MAX(0.3, [self.config doubleForKey:@"verifyDelay"]);
    BOOL slowDismissPossible = (step == AACClickStrategyTouchSynth &&
                                [mechanism isEqualToString:@"realtouch"] &&
                                [AACClicker targetChainHasEnabledControl:clickedView]);
    if (round == 0 && slowDismissPossible && verifyDelay > firstVerifyDelay + 0.05) {
        AACLogD(@"verify: still visible %.1fs after click, re-checking at %.1fs",
                firstVerifyDelay, verifyDelay);
        __weak typeof(self) weakSelf = self;
        __weak UIView *weakView = clickedView;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((verifyDelay - firstVerifyDelay) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            AACManager *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf evaluateClickForView:weakView
                                         key:clickKey
                               clickedWindow:clickedWindow
                                   clickedVC:clickedVC
                             clickedContainer:clickedContainer
                                    threshold:clickThreshold
                                    mechanism:mechanism
                                         rule:rule
                                         step:step
                             countdownAtClick:clickCountdown
                                  verifyRound:1
                             firstVerifyDelay:firstVerifyDelay];
        });
        return;
    }

    AACLogD(@"verify failed: control still visible (%@) method=%@ step=%ld countdown=%ld",
            clickKey, mechanism, (long)step, (long)clickCountdown);
    if ([mechanism isEqualToString:@"control"] && ![AACClicker isTouchSynthAvailable]) {
        // Should only happen on an iOS build where the built-in synthetic touch cannot be built:
        // the click was a bare UIControl event, which ad SDKs can flag as non-human.
        AACLogE(@"hint: click was sent as a bare UIControl event because built-in real touch is "
                @"unavailable; real touches are needed for anti-automation detection");
    }
    if (rule) {
        [self markRuleFailure:rule];
    }
    if (mechanism.length > 0) {
        [[AACLearning shared] recordFailureForSignature:clickKey channel:mechanism];
    }
    // Not a dead end: the next attempt uses the next strategy (fresh point -> response chain ->
    // semantic skip/close) and a fresh random point/timing after the randomized cooldown.
    [self advanceStrategyAfterFailureForKey:clickKey step:step];
}

/// Maps a remembered channel name to the AACClicker strategy step that delivers it.
/// Returns -1 when there is no usable preference.
- (NSInteger)learnedStrategyStepForSignature:(NSString *)signature channel:(NSString **)outChannel {
    NSString *channel = [[AACLearning shared] preferredChannelForSignature:signature];
    if (channel.length == 0) {
        return -1;
    }
    NSInteger step = -1;
    if ([channel isEqualToString:@"gesture-feed"]) {
        step = AACClickStrategyGestureFeed;
    } else if ([channel isEqualToString:@"direct-touch"]) {
        step = AACClickStrategyDirectTouch;
    } else if ([channel isEqualToString:@"semantic"]) {
        step = AACClickStrategySemantic;
    } else if ([channel isEqualToString:@"gesture-chain"] || [channel isEqualToString:@"gesture"]) {
        step = AACClickStrategyResponseChain;
    } else if ([channel isEqualToString:@"realtouch"] || [channel isEqualToString:@"realtouch-retap"]
               || [channel isEqualToString:@"control"] || [channel isEqualToString:@"control-chain"]) {
        step = AACClickStrategyTouchSynth;
    }
    if (step >= 0 && outChannel) {
        *outChannel = channel;
    }
    return step;
}

- (void)markRuleSuccess:(NSMutableDictionary *)rule {
    if (![rule isKindOfClass:[NSMutableDictionary class]]) {
        return;
    }
    rule[@"hits"] = @([rule[@"hits"] integerValue] + 1);
    rule[@"fails"] = @0;
    [self.config saveRules];
}

- (void)markRuleFailure:(NSMutableDictionary *)rule {
    if (![rule isKindOfClass:[NSMutableDictionary class]]) {
        return;
    }
    NSInteger fails = [rule[@"fails"] integerValue] + 1;
    rule[@"fails"] = @(fails);
    NSInteger warnAfter = MAX(1, [self.config integerForKey:@"ruleFailureWarnThreshold"]);
    if (fails == warnAfter || (fails > warnAfter && fails % warnAfter == 0)) {
        AACLogE(@"rule %@ failed %ld times in a row; keeping it enabled "
                @"(retrying with fresh point/timing; automatic ad-layer detection works without rules)",
                rule[@"name"] ?: @"", (long)fails);
    }
    [self.config saveRules];
}

#pragma mark - AACOverlayDelegate

- (void)overlay:(AACOverlay *)overlay didCaptureRule:(NSMutableDictionary *)rule {
    [self.config addRule:rule];
    [self.config setObject:@YES forKey:@"autoClickEnabled"];
    [self resetPending];
    AACLogI(@"rule saved & auto enabled: cls=%@ text=%@ frame=%@",
            rule[@"controlClass"] ?: @"", rule[@"rawText"] ?: @"", rule[@"relFrame"] ?: @[]);
    [overlay showToast:@"规则已保存，自动点击已开启"];
}

- (void)overlayDidRequestClearRules:(AACOverlay *)overlay {
    [self.config removeAllRules];
    [self resetPending];
    AACLogI(@"all rules cleared for %@", self.bundleId);
    [overlay showToast:@"本 App 规则已清空"];
}

@end
