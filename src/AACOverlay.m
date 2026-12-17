#import "AACOverlay.h"
#import "AACUtil.h"
#import "AACLogger.h"
#import <dispatch/dispatch.h>

static const NSInteger kAACBallWindowTag = 0x41414301;
static const NSInteger kAACTeachWindowTag = 0x41414302;
static const NSInteger kAACCoordGrabWindowTag = 0x41414303;
// Start well above UIWindowLevelAlert: many splash-ad SDKs put their ad in a
// separate UIWindow at UIWindowLevelAlert + 1 ... + N, which used to cover the ball.
// UIWindowLevelAlert is an extern const (not usable in a static initializer), so use literals:
// UIWindowLevelNormal = 0, StatusBar = 1000, Alert = 2000.
static const CGFloat kAACBaseBallLevel = 3000.0;
static const CGFloat kAACBaseTeachLevel = 3100.0;
// Ignore UIKit-internal windows with absurd levels (e.g. keyboard/text-effects) when measuring.
static const CGFloat kAACTrackedMaxAppLevel = 1000000.0;

BOOL AACIsOwnOverlayWindow(UIWindow *window) {
    if (!window) {
        return NO;
    }
    NSInteger tag = window.tag;
    if (tag == kAACBallWindowTag || tag == kAACTeachWindowTag || tag == kAACCoordGrabWindowTag) {
        return YES;
    }
    return [NSStringFromClass([window class]) hasPrefix:@"AAC"];
}

#pragma mark - Overlay window (pass-through except the floating button)

@interface AACOverlayWindow : UIWindow
@property (nonatomic, weak) UIView *interactiveView;
@end

@implementation AACOverlayWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (self.rootViewController.presentedViewController != nil) {
        return hit;
    }
    if (hit && self.interactiveView && [hit isDescendantOfView:self.interactiveView]) {
        return hit;
    }
    // Everything else falls through to the host app.
    return nil;
}

@end

#pragma mark - Log viewer

@interface AACLogViewController : UIViewController
@end

@implementation AACLogViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    CGFloat width = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(16, 58, width - 110, 32)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    title.text = @"AdAutoClicker 日志（最近 300 行）";
    title.font = [UIFont boldSystemFontOfSize:16.0];
    [self.view addSubview:title];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(width - 80, 56, 64, 36);
    close.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightMedium];
    [close addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:close];

    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectMake(12, 98, width - 24, height - 112)];
    textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    textView.editable = NO;
    textView.selectable = YES;
    textView.font = [UIFont monospacedSystemFontOfSize:10.5 weight:UIFontWeightRegular];
    textView.backgroundColor = [UIColor secondarySystemBackgroundColor];
    textView.layer.cornerRadius = 8.0;
    textView.text = AACLogRecentLines(300);
    [self.view addSubview:textView];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

#pragma mark - Overlay

@interface AACOverlay () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) AACConfig *config;
@property (nonatomic, weak) id<AACOverlayDelegate> delegate;

@property (nonatomic, strong) AACOverlayWindow *ballWindow;
@property (nonatomic, strong) UIButton *ballButton;
@property (nonatomic, assign) BOOL ballVisible;
@property (nonatomic, assign) NSInteger ballHideGeneration;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, assign) NSInteger toastGeneration;
@property (nonatomic, assign) CGPoint panStartCenter;
@property (nonatomic, assign) NSInteger sceneRetryCount;

@property (nonatomic, assign) BOOL capturing;
@property (nonatomic, strong) UIWindow *teachWindow;
@property (nonatomic, strong) UIViewController *teachRootController;
@property (nonatomic, strong) UIView *teachBanner;
@property (nonatomic, strong) UILabel *teachLabel;
@property (nonatomic, strong) UIButton *teachCancelButton;
@property (nonatomic, assign) CGPoint teachBannerPanStart;
@property (nonatomic, weak) UIWindow *previousKeyWindow;

// Coordinate grabber (manual timed coordinate taps).
@property (nonatomic, assign) BOOL grabbing;
@property (nonatomic, strong) UIWindow *grabWindow;
@property (nonatomic, strong) UIViewController *grabRootController;
@property (nonatomic, strong) UIView *grabBanner;
@property (nonatomic, strong) UILabel *grabHintLabel;
@property (nonatomic, strong) UIButton *grabCancelButton;
@property (nonatomic, strong) UIView *grabCrosshairView;
@property (nonatomic, strong) UIView *grabHLine;
@property (nonatomic, strong) UIView *grabVLine;
@property (nonatomic, strong) UIView *grabRing;
@property (nonatomic, strong) UIView *grabPanel;
@property (nonatomic, strong) UILabel *grabCoordLabel;
@property (nonatomic, strong) UIButton *grabConfirmButton;
@property (nonatomic, strong) NSArray<UIButton *> *grabNudgeButtons;
@property (nonatomic, assign) CGPoint grabBannerPanStart;
@property (nonatomic, assign) CGPoint grabPoint;
@property (nonatomic, assign) CGPoint grabNormalizedPoint;
@property (nonatomic, assign) CGPoint grabScreenPoint;
@property (nonatomic, assign) NSInteger grabEditingIndex;
@property (nonatomic, assign) double lastCoordDelay;
@end

@implementation AACOverlay

- (instancetype)initWithConfig:(AACConfig *)config delegate:(id<AACOverlayDelegate>)delegate {
    self = [super init];
    if (self) {
        _config = config;
        _delegate = delegate;
        _lastCoordDelay = 2.5;
    }
    return self;
}

#pragma mark Install

- (void)install {
    if (self.ballWindow) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self install];
        });
        return;
    }

    UIWindowScene *scene = [self currentWindowScene];
    if (!scene && self.sceneRetryCount < 30) {
        // The host app may still be connecting its scene during early launch; retry briefly.
        self.sceneRetryCount++;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf install];
        });
        return;
    }

    AACOverlayWindow *window = nil;
    if (scene) {
        window = [[AACOverlayWindow alloc] initWithWindowScene:scene];
    } else {
        window = [[AACOverlayWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    window.tag = kAACBallWindowTag;
    window.windowLevel = kAACBaseBallLevel;
    window.backgroundColor = [UIColor clearColor];

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor clearColor];
    window.rootViewController = root;
    window.hidden = NO;

    CGRect bounds = window.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }
    root.view.frame = bounds;
    self.ballWindow = window;

    // Floating ball.
    UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
    ball.frame = CGRectMake(0, 0, 48, 48);
    ball.layer.cornerRadius = 24.0;
    ball.layer.masksToBounds = YES;
    ball.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.62];
    ball.layer.borderWidth = 1.0;
    ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    [ball setTitle:@"AD" forState:UIControlStateNormal];
    ball.titleLabel.font = [UIFont boldSystemFontOfSize:13.0];
    [ball setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [ball addTarget:self action:@selector(ballTapped) forControlEvents:UIControlEventTouchUpInside];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    CGFloat savedX = [defaults objectForKey:@"AAC.ball.x"] ? [defaults doubleForKey:@"AAC.ball.x"] : bounds.size.width - 58.0;
    CGFloat savedY = [defaults objectForKey:@"AAC.ball.y"] ? [defaults doubleForKey:@"AAC.ball.y"] : 150.0;
    ball.center = [self clampedCenter:CGPointMake(savedX, savedY) inBounds:bounds];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(ballPanned:)];
    [ball addGestureRecognizer:pan];

    [root.view addSubview:ball];
    self.ballButton = ball;
    window.interactiveView = ball;

    // Toast label.
    UILabel *toast = [[UILabel alloc] initWithFrame:CGRectZero];
    toast.userInteractionEnabled = NO;
    toast.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.82];
    toast.layer.cornerRadius = 10.0;
    toast.layer.masksToBounds = YES;
    toast.textColor = [UIColor whiteColor];
    toast.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.adjustsFontSizeToFitWidth = YES;
    toast.minimumScaleFactor = 0.75;
    toast.numberOfLines = 1;
    toast.alpha = 0.0;
    toast.hidden = YES;
    [root.view addSubview:toast];
    self.toastLabel = toast;
    [self ensureOnTop];
    [self revealBallForSeconds:0.0];
}

#pragma mark - Floating ball visibility (auto-hide + three-finger reveal)

- (void)scheduleBallHideAfter:(NSTimeInterval)delay generation:(NSInteger)generation {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.1, delay) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        AACOverlay *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.ballHideGeneration != generation || !strongSelf.ballVisible) {
            return;
        }
        if (strongSelf.capturing || strongSelf.isBusy) {
            // Do not hide the ball while the user has a menu / the teaching panel open.
            [strongSelf scheduleBallHideAfter:2.0 generation:generation];
            return;
        }
        [strongSelf hideBall];
    });
}

- (void)revealBallForSeconds:(NSTimeInterval)seconds {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self revealBallForSeconds:seconds];
        });
        return;
    }
    if (!self.ballWindow || !self.ballButton) {
        return;
    }
    if (![self.config boolForKey:@"showFloatingBall"]) {
        return;
    }
    BOOL wasHidden = !self.ballVisible;
    self.ballButton.hidden = NO;
    self.ballWindow.interactiveView = self.ballButton;
    self.ballVisible = YES;
    self.ballHideGeneration++;
    NSInteger generation = self.ballHideGeneration;
    if (wasHidden) {
        AACLogI(@"floating ball shown");
    }
    NSTimeInterval hideAfter = seconds > 0.0 ? seconds : MAX(0.0, [self.config doubleForKey:@"ballAutoHideSeconds"]);
    if (hideAfter > 0.0) {
        [self scheduleBallHideAfter:hideAfter generation:generation];
    }
}

- (void)revealBall {
    [self revealBallForSeconds:0.0];
}

- (void)hideBall {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideBall];
        });
        return;
    }
    if (!self.ballWindow || !self.ballButton) {
        return;
    }
    if (self.capturing || self.isBusy) {
        return;
    }
    self.ballHideGeneration++;
    self.ballVisible = NO;
    self.ballButton.hidden = YES;
    self.ballWindow.interactiveView = nil;
    AACLogI(@"floating ball auto-hidden (three-finger press reveals it for %.0fs)",
            MAX(1.0, [self.config doubleForKey:@"ballRevealSeconds"]));
}

- (void)ensureOnTop {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self ensureOnTop];
        });
        return;
    }
    if (!self.ballWindow) {
        return;
    }

    CGFloat maxAppLevel = UIWindowLevelAlert;
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window == self.ballWindow || window == self.teachWindow || window == self.grabWindow) {
            continue;
        }
        if (AACIsOwnOverlayWindow(window) || AACIsSystemChromeWindow(window)) {
            continue;
        }
        if (window.windowLevel > kAACTrackedMaxAppLevel) {
            continue;
        }
        if (window.windowLevel > maxAppLevel) {
            maxAppLevel = window.windowLevel;
        }
    }

    CGFloat ballLevel = MAX(kAACBaseBallLevel, maxAppLevel + 100.0);
    if (fabs(self.ballWindow.windowLevel - ballLevel) > 0.5) {
        self.ballWindow.windowLevel = ballLevel;
        AACLogI(@"overlay level raised to %.0f (top app window %.0f)", ballLevel, maxAppLevel);
    }
    if (self.teachWindow) {
        CGFloat teachLevel = ballLevel + 100.0;
        if (fabs(self.teachWindow.windowLevel - teachLevel) > 0.5) {
            self.teachWindow.windowLevel = teachLevel;
        }
    }
    if (self.grabWindow) {
        CGFloat grabLevel = ballLevel + 100.0;
        if (fabs(self.grabWindow.windowLevel - grabLevel) > 0.5) {
            self.grabWindow.windowLevel = grabLevel;
        }
    }
}

- (UIWindowScene *)currentWindowScene {
    UIWindowScene *fallback = nil;
    for (UIScene *candidate in [UIApplication sharedApplication].connectedScenes) {
        if (![candidate isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        if (candidate.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)candidate;
        }
        if (!fallback) {
            fallback = (UIWindowScene *)candidate;
        }
    }
    return fallback;
}

- (CGPoint)clampedCenter:(CGPoint)center inBounds:(CGRect)bounds {
    CGFloat half = 24.0;
    CGFloat minX = half + 4.0;
    CGFloat maxX = bounds.size.width - half - 4.0;
    CGFloat minY = half + 24.0;
    CGFloat maxY = bounds.size.height - half - 24.0;
    if (maxX < minX) {
        maxX = minX;
    }
    if (maxY < minY) {
        maxY = minY;
    }
    return CGPointMake(MAX(minX, MIN(maxX, center.x)), MAX(minY, MIN(maxY, center.y)));
}

- (void)ballPanned:(UIPanGestureRecognizer *)recognizer {
    UIView *rootView = self.ballWindow.rootViewController.view;
    CGPoint translation = [recognizer translationInView:rootView];
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        self.panStartCenter = self.ballButton.center;
    }
    CGPoint center = CGPointMake(self.panStartCenter.x + translation.x, self.panStartCenter.y + translation.y);
    self.ballButton.center = [self clampedCenter:center inBounds:rootView.bounds];
    if (recognizer.state == UIGestureRecognizerStateEnded || recognizer.state == UIGestureRecognizerStateCancelled) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setDouble:self.ballButton.center.x forKey:@"AAC.ball.x"];
        [defaults setDouble:self.ballButton.center.y forKey:@"AAC.ball.y"];
        [defaults synchronize];
    }
}

- (BOOL)isBusy {
    if (self.capturing || self.grabbing) {
        return YES;
    }
    return self.ballWindow.rootViewController.presentedViewController != nil;
}

#pragma mark Toast

- (void)showToast:(NSString *)text {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showToast:text];
        });
        return;
    }
    if (![self.config boolForKey:@"showToast"] || !self.toastLabel || text.length == 0) {
        return;
    }
    UIView *rootView = self.ballWindow.rootViewController.view;
    CGRect bounds = rootView.bounds;
    CGFloat width = MIN(340.0, bounds.size.width - 32.0);
    self.toastLabel.frame = CGRectMake((bounds.size.width - width) * 0.5, 92.0, width, 34.0);
    self.toastLabel.text = text;
    self.toastGeneration++;
    NSInteger generation = self.toastGeneration;
    [rootView bringSubviewToFront:self.toastLabel];
    self.toastLabel.hidden = NO;
    self.toastLabel.alpha = 0.0;
    [UIView animateWithDuration:0.18 animations:^{
        self.toastLabel.alpha = 1.0;
    }];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        AACOverlay *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.toastGeneration != generation) {
            return;
        }
        [UIView animateWithDuration:0.3 animations:^{
            strongSelf.toastLabel.alpha = 0.0;
        } completion:^(BOOL finished) {
            if (strongSelf.toastGeneration == generation) {
                strongSelf.toastLabel.hidden = YES;
            }
        }];
    });
}

#pragma mark Menu

- (void)ballTapped {
    if (self.isBusy) {
        return;
    }
    [self revealBall]; // interacting with the ball restarts the 30s auto-hide window
    UIViewController *root = self.ballWindow.rootViewController;
    if (!root) {
        return;
    }
    BOOL autoClick = [self.config boolForKey:@"autoClickEnabled"];
    NSString *message = autoClick ? @"当前：自动点击已开启" : @"当前：观察模式（只记录，不点击）";
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"AdAutoClicker"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;

    [sheet addAction:[UIAlertAction actionWithTitle:@"采集目标按钮（教学）" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf beginTeach];
        });
    }]];

    NSInteger coordCount = (NSInteger)[self coordTapItems].count;
    NSString *coordTitle = coordCount > 0
        ? [NSString stringWithFormat:@"定时坐标点击（%ld 项）", (long)coordCount]
        : @"定时坐标点击（抓取坐标）";
    [sheet addAction:[UIAlertAction actionWithTitle:coordTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf showCoordTapMenu];
        });
    }]];

    NSString *toggleTitle = autoClick ? @"切换为观察模式（暂停自动点击）" : @"开启自动点击";
    [sheet addAction:[UIAlertAction actionWithTitle:toggleTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        AACOverlay *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        BOOL newValue = ![strongSelf.config boolForKey:@"autoClickEnabled"];
        [strongSelf.config setObject:@(newValue) forKey:@"autoClickEnabled"];
        AACLogI(@"autoClickEnabled -> %@", newValue ? @"ON" : @"OFF");
        [strongSelf showToast:newValue ? @"自动点击已开启" : @"已切换为观察模式"];
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"查看日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf showLogs];
        });
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"清除本 App 日志" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf confirmClearLogs];
        });
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"分享配置、规则与日志" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf shareFiles];
        });
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"清空本 App 规则" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf confirmClearRules];
        });
    }]];

    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];

    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.ballButton;
        sheet.popoverPresentationController.sourceRect = self.ballButton.bounds;
    }
    [root presentViewController:sheet animated:YES completion:nil];
}

- (void)presentController:(UIViewController *)controller attempt:(NSInteger)attempt {
    UIViewController *root = self.ballWindow.rootViewController;
    if (!root || !controller) {
        return;
    }
    if (root.presentedViewController != nil) {
        if (attempt >= 20) {
            return;
        }
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf presentController:controller attempt:attempt + 1];
        });
        return;
    }
    [root presentViewController:controller animated:YES completion:nil];
}

- (void)presentController:(UIViewController *)controller {
    [self presentController:controller attempt:0];
}

- (void)showLogs {
    AACLogViewController *controller = [[AACLogViewController alloc] init];
    controller.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentController:controller];
}

- (void)shareFiles {
    NSMutableArray<NSURL *> *items = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *paths = @[self.config.configPath ?: @"", self.config.rulesPath ?: @"", AACLogTodayPath() ?: @""];
    for (NSString *path in paths) {
        if (path.length > 0 && [fm fileExistsAtPath:path]) {
            [items addObject:[NSURL fileURLWithPath:path]];
        }
    }
    if (items.count == 0) {
        [self showToast:@"没有可分享的文件"];
        return;
    }
    UIActivityViewController *controller = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    if (controller.popoverPresentationController) {
        controller.popoverPresentationController.sourceView = self.ballButton;
        controller.popoverPresentationController.sourceRect = self.ballButton.bounds;
    }
    [self presentController:controller];
}

- (void)confirmClearLogs {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"清除本 App 日志"
                                                                   message:@"会删除插件在当前 App 沙盒里生成的全部日志（含轮转的 .old 和历史日期），配置与规则不受影响。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"清除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSUInteger removed = AACLogClearAll();
        AACLogI(@"logs cleared by user: removed %lu file(s)", (unsigned long)removed);
        [weakSelf showToast:[NSString stringWithFormat:@"已清除日志（%lu 个文件）", (unsigned long)removed]];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentController:alert];
}

- (void)confirmClearRules {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"清空本 App 规则"
                                                                   message:@"会删除 rules.json 中所有已采集的指纹规则，配置和日志不受影响。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        AACOverlay *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf.delegate overlayDidRequestClearRules:strongSelf];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentController:alert];
}

#pragma mark - Timed coordinate taps (manual, user-configured)

- (NSMutableArray<NSMutableDictionary *> *)coordTapItems {
    NSArray *raw = [self.config arrayForKey:@"coordTaps"];
    NSMutableArray<NSMutableDictionary *> *items = [NSMutableArray array];
    for (id object in raw) {
        if ([object isKindOfClass:[NSDictionary class]]) {
            [items addObject:[(NSDictionary *)object mutableCopy]];
        }
    }
    return items;
}

- (void)saveCoordTapItems:(NSArray *)items {
    [self.config setObject:[items copy] forKey:@"coordTaps"];
}

- (NSString *)coordTriggerTitle:(id)trigger {
    return [trigger isKindOfClass:[NSString class]] && [trigger isEqualToString:@"launch"] ? @"仅冷启动一次" : @"每次进入前台";
}

- (NSString *)coordItemSummary:(NSDictionary *)item index:(NSInteger)index {
    double delay = [item[@"delaySeconds"] doubleValue];
    double x = [item[@"x"] doubleValue];
    double y = [item[@"y"] doubleValue];
    BOOL enabled = item[@"enabled"] ? [item[@"enabled"] boolValue] : YES;
    return [NSString stringWithFormat:@"%ld) %.2fs · (%.3f, %.3f) · %@%@",
            (long)(index + 1), delay, x, y, [self coordTriggerTitle:item[@"trigger"]],
            enabled ? @"" : @" · 已停用"];
}

- (void)showCoordTapMenu {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"定时坐标点击"
                                                                   message:@"进入前台后按各自延迟到点点击；观察模式下不执行。点已有项可修改位置/延迟或删除。"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"新增：抓取坐标" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf beginCoordGrabEditingIndex:-1];
        });
    }]];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSString *title = [self coordItemSummary:items[i] index:(NSInteger)i];
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf showCoordItemMenuAtIndex:(NSInteger)i];
            });
        }]];
    }
    if (items.count > 0) {
        NSString *clearTitle = [NSString stringWithFormat:@"清空全部（%lu 项）", (unsigned long)items.count];
        [sheet addAction:[UIAlertAction actionWithTitle:clearTitle style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf confirmClearCoordTaps];
            });
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    if (sheet.popoverPresentationController) {
        sheet.popoverPresentationController.sourceView = self.ballButton;
        sheet.popoverPresentationController.sourceRect = self.ballButton.bounds;
    }
    [self presentController:sheet];
}

- (void)showCoordItemMenuAtIndex:(NSInteger)index {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    if (index < 0 || index >= (NSInteger)items.count) {
        return;
    }
    NSMutableDictionary *item = items[(NSUInteger)index];
    double delay = [item[@"delaySeconds"] doubleValue];
    double x = [item[@"x"] doubleValue];
    double y = [item[@"y"] doubleValue];
    BOOL enabled = item[@"enabled"] ? [item[@"enabled"] boolValue] : YES;
    NSString *trigger = [item[@"trigger"] isKindOfClass:[NSString class]] ? item[@"trigger"] : @"foreground";
    NSString *message = [NSString stringWithFormat:@"位置：(%.3f, %.3f)（屏幕 %.0f%%, %.0f%%）\n延迟：%.2f 秒\n触发：%@\n状态：%@",
                         x, y, x * 100.0, y * 100.0, delay, [self coordTriggerTitle:trigger],
                         enabled ? @"已启用" : @"已停用"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"第 %ld 项", (long)(index + 1)]
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    NSInteger idx = index;
    [alert addAction:[UIAlertAction actionWithTitle:@"重新抓取位置" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf beginCoordGrabEditingIndex:idx];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"修改延迟秒数…" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf promptCoordDelayForIndex:idx];
        });
    }]];
    BOOL isLaunch = [trigger isEqualToString:@"launch"];
    NSString *toggleTriggerTitle = [NSString stringWithFormat:@"触发时机改为：%@", isLaunch ? @"每次进入前台" : @"仅冷启动一次"];
    [alert addAction:[UIAlertAction actionWithTitle:toggleTriggerTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf mutateCoordTapAtIndex:idx block:^(NSMutableDictionary *mutableItem) {
                NSString *current = [mutableItem[@"trigger"] isEqualToString:@"launch"] ? @"launch" : @"foreground";
                mutableItem[@"trigger"] = [current isEqualToString:@"launch"] ? @"foreground" : @"launch";
            } toast:@"已切换触发时机"];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:(enabled ? @"停用此项" : @"启用此项") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf mutateCoordTapAtIndex:idx block:^(NSMutableDictionary *mutableItem) {
                BOOL current = mutableItem[@"enabled"] ? [mutableItem[@"enabled"] boolValue] : YES;
                mutableItem[@"enabled"] = @(!current);
            } toast:(enabled ? @"已停用该项" : @"已启用该项")];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"删除此项" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf deleteCoordTapAtIndex:idx];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentController:alert];
}

- (void)mutateCoordTapAtIndex:(NSInteger)index
                        block:(void (^)(NSMutableDictionary *item))block
                        toast:(NSString *)toast {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    if (index < 0 || index >= (NSInteger)items.count || !block) {
        return;
    }
    block(items[(NSUInteger)index]);
    [self saveCoordTapItems:items];
    AACLogI(@"coord tap #%ld changed: delay=%.2fs trigger=%@ point=(%.3f, %.3f) enabled=%d",
            (long)(index + 1), [items[(NSUInteger)index][@"delaySeconds"] doubleValue],
            [self coordTriggerTitle:items[(NSUInteger)index][@"trigger"]],
            [items[(NSUInteger)index][@"x"] doubleValue], [items[(NSUInteger)index][@"y"] doubleValue],
            items[(NSUInteger)index][@"enabled"] ? [items[(NSUInteger)index][@"enabled"] boolValue] : YES);
    if (toast.length > 0) {
        [self showToast:toast];
    }
}

- (void)deleteCoordTapAtIndex:(NSInteger)index {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    if (index < 0 || index >= (NSInteger)items.count) {
        return;
    }
    [items removeObjectAtIndex:(NSUInteger)index];
    [self saveCoordTapItems:items];
    AACLogI(@"coord tap #%ld deleted; %lu remaining", (long)(index + 1), (unsigned long)items.count);
    [self showToast:@"已删除该坐标项"];
}

- (void)promptCoordDelayForIndex:(NSInteger)index {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    if (index < 0 || index >= (NSInteger)items.count) {
        return;
    }
    double current = MAX(0.0, [items[(NSUInteger)index][@"delaySeconds"] doubleValue]);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"修改延迟秒数"
                                                                   message:@"进入前台后等待多少秒执行（0–600，可填小数）"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.keyboardType = UIKeyboardTypeDecimalPad;
        textField.text = [NSString stringWithFormat:@"%.2f", current];
    }];
    UIWindow *restoreKeyWindow = [self makeBallWindowKeyForTextAlert];
    __weak typeof(self) weakSelf = self;
    UITextField *delayField = alert.textFields.firstObject;
    NSInteger idx = index;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = delayField.text ?: @"";
        text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        double value = [text doubleValue];
        if (text.length == 0 || !(value >= 0.0 && value <= 600.0)) {
            [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
            [weakSelf showToast:@"延迟需在 0–600 秒之间"];
            return;
        }
        [weakSelf mutateCoordTapAtIndex:idx block:^(NSMutableDictionary *item) {
            item[@"delaySeconds"] = @(value);
        } toast:@"已修改延迟"];
        [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
    }]];
    [self presentController:alert];
}

- (void)confirmClearCoordTaps {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    if (items.count == 0) {
        [self showToast:@"没有坐标点击项"];
        return;
    }
    NSString *message = [NSString stringWithFormat:@"会删除全部 %lu 个定时坐标点击项，教学规则和配置不受影响。",
                         (unsigned long)items.count];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"清空坐标点击？"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        AACOverlay *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf saveCoordTapItems:@[]];
        AACLogI(@"all coord taps cleared");
        [strongSelf showToast:@"坐标点击已清空"];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentController:alert];
}

#pragma mark Coordinate grabber

- (void)beginCoordGrabEditingIndex:(NSInteger)index {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self beginCoordGrabEditingIndex:index];
        });
        return;
    }
    if (self.grabbing || self.capturing || !self.ballWindow) {
        return;
    }
    if (!self.grabWindow) {
        [self buildGrabWindow];
    }
    self.grabbing = YES;
    self.grabEditingIndex = index;
    self.previousKeyWindow = [UIApplication sharedApplication].keyWindow;
    [self ensureOnTop];
    CGRect bounds = self.grabRootController.view.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = self.grabWindow.bounds;
    }
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }
    CGPoint start = CGPointMake(bounds.size.width * 0.5, bounds.size.height * 0.5);
    if (index >= 0) {
        NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
        if (index < (NSInteger)items.count) {
            NSDictionary *item = items[(NSUInteger)index];
            start = CGPointMake([item[@"x"] doubleValue] * bounds.size.width,
                                [item[@"y"] doubleValue] * bounds.size.height);
        }
    }
    self.grabPoint = start;
    [self layoutGrabWindow];
    [self.grabWindow makeKeyAndVisible];
    [self layoutGrabWindow];
    [self updateGrabCrosshair];
    AACLogI(@"coord grab started (editing=%ld)", (long)index);
}

- (void)buildGrabWindow {
    UIWindow *window = nil;
    if (self.ballWindow.windowScene) {
        window = [[UIWindow alloc] initWithWindowScene:self.ballWindow.windowScene];
    } else {
        window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    window.tag = kAACCoordGrabWindowTag;
    window.windowLevel = kAACBaseTeachLevel;
    window.backgroundColor = [UIColor clearColor];

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor clearColor];
    window.rootViewController = root;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(grabTapped:)];
    tap.delegate = self;
    [root.view addGestureRecognizer:tap];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(grabPanned:)];
    pan.delegate = self;
    pan.minimumNumberOfTouches = 1;
    pan.maximumNumberOfTouches = 1;
    [root.view addGestureRecognizer:pan];

    // Full-screen crosshair lines + ring at the selected point, so the target stays visible even
    // while a finger is still on the screen.
    UIView *crosshair = [[UIView alloc] initWithFrame:CGRectZero];
    crosshair.userInteractionEnabled = NO;
    crosshair.backgroundColor = [UIColor clearColor];
    [root.view addSubview:crosshair];

    UIView *hLine = [[UIView alloc] initWithFrame:CGRectZero];
    hLine.userInteractionEnabled = NO;
    hLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.95];
    hLine.layer.shadowColor = [UIColor blackColor].CGColor;
    hLine.layer.shadowOpacity = 0.9;
    hLine.layer.shadowRadius = 1.0;
    hLine.layer.shadowOffset = CGSizeZero;
    [crosshair addSubview:hLine];

    UIView *vLine = [[UIView alloc] initWithFrame:CGRectZero];
    vLine.userInteractionEnabled = NO;
    vLine.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.95];
    vLine.layer.shadowColor = [UIColor blackColor].CGColor;
    vLine.layer.shadowOpacity = 0.9;
    vLine.layer.shadowRadius = 1.0;
    vLine.layer.shadowOffset = CGSizeZero;
    [crosshair addSubview:vLine];

    UIView *ring = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 30.0, 30.0)];
    ring.userInteractionEnabled = NO;
    ring.backgroundColor = [UIColor clearColor];
    ring.layer.borderWidth = 2.0;
    ring.layer.borderColor = [UIColor colorWithRed:1.0 green:0.86 blue:0.2 alpha:1.0].CGColor;
    ring.layer.cornerRadius = 15.0;
    ring.layer.shadowColor = [UIColor blackColor].CGColor;
    ring.layer.shadowOpacity = 0.9;
    ring.layer.shadowRadius = 2.0;
    ring.layer.shadowOffset = CGSizeZero;
    [crosshair addSubview:ring];

    UIView *banner = [[UIView alloc] initWithFrame:CGRectZero];
    banner.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.84];
    banner.layer.cornerRadius = 12.0;
    banner.userInteractionEnabled = YES;

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectZero];
    hint.text = @"≡ 十字对准跳过按钮";
    hint.textColor = [UIColor whiteColor];
    hint.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    hint.adjustsFontSizeToFitWidth = YES;
    hint.minimumScaleFactor = 0.75;

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"取消" forState:UIControlStateNormal];
    [cancel setTitleColor:[UIColor colorWithRed:1.0 green:0.56 blue:0.5 alpha:1.0] forState:UIControlStateNormal];
    cancel.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    [cancel addTarget:self action:@selector(cancelCoordGrab) forControlEvents:UIControlEventTouchUpInside];

    [banner addSubview:hint];
    [banner addSubview:cancel];
    [root.view addSubview:banner];

    // The hint bar is compact, off to the left and draggable, so it never hides corner skip buttons.
    UIPanGestureRecognizer *bannerPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(grabBannerPanned:)];
    [banner addGestureRecognizer:bannerPan];

    UIView *panel = [[UIView alloc] initWithFrame:CGRectZero];
    panel.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.86];
    panel.layer.cornerRadius = 12.0;
    panel.userInteractionEnabled = YES;

    UILabel *coordLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    coordLabel.textColor = [UIColor whiteColor];
    coordLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightSemibold];
    coordLabel.textAlignment = NSTextAlignmentCenter;
    coordLabel.adjustsFontSizeToFitWidth = YES;
    coordLabel.minimumScaleFactor = 0.7;
    coordLabel.text = @"x=0.0  y=0.0  (0.000, 0.000)";

    NSArray<NSString *> *titles = @[@"◀", @"▶", @"▲", @"▼"];
    NSMutableArray<UIButton *> *nudges = [NSMutableArray array];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:titles[i] forState:UIControlStateNormal];
        [button setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        button.layer.cornerRadius = 8.0;
        button.tag = (NSInteger)(i + 1);
        [button addTarget:self action:@selector(grabNudgeTapped:) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:button];
        [nudges addObject:button];
    }

    UIButton *confirm = [UIButton buttonWithType:UIButtonTypeSystem];
    [confirm setTitle:@"确定" forState:UIControlStateNormal];
    [confirm setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    confirm.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightBold];
    confirm.backgroundColor = [UIColor colorWithRed:0.16 green:0.62 blue:0.42 alpha:1.0];
    confirm.layer.cornerRadius = 9.0;
    [confirm addTarget:self action:@selector(grabConfirmTapped) forControlEvents:UIControlEventTouchUpInside];

    [panel addSubview:coordLabel];
    [panel addSubview:confirm];
    [root.view addSubview:panel];

    self.grabWindow = window;
    self.grabRootController = root;
    self.grabBanner = banner;
    self.grabHintLabel = hint;
    self.grabCancelButton = cancel;
    self.grabCrosshairView = crosshair;
    self.grabHLine = hLine;
    self.grabVLine = vLine;
    self.grabRing = ring;
    self.grabPanel = panel;
    self.grabCoordLabel = coordLabel;
    self.grabConfirmButton = confirm;
    self.grabNudgeButtons = [nudges copy];
}

- (void)layoutGrabWindow {
    if (!self.grabWindow || !self.grabRootController) {
        return;
    }
    CGRect bounds = self.grabWindow.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }
    self.grabRootController.view.frame = bounds;
    self.grabCrosshairView.frame = bounds;

    CGFloat bannerWidth = MIN(216.0, bounds.size.width - 120.0);
    CGFloat bannerHeight = 44.0;
    CGFloat bannerY = bounds.size.height * 0.32 - bannerHeight * 0.5;
    bannerY = MAX(8.0, MIN(bounds.size.height - bannerHeight - 8.0, bannerY));
    self.grabBanner.frame = CGRectMake(10.0, bannerY, bannerWidth, bannerHeight);
    self.grabHintLabel.frame = CGRectMake(10.0, 0.0, bannerWidth - 10.0 - 52.0, bannerHeight);
    self.grabCancelButton.frame = CGRectMake(bannerWidth - 56.0, 5.0, 50.0, 34.0);

    CGFloat panelWidth = bounds.size.width - 24.0;
    CGFloat panelHeight = 108.0;
    self.grabPanel.frame = CGRectMake(12.0, bounds.size.height - panelHeight - 24.0, panelWidth, panelHeight);
    self.grabCoordLabel.frame = CGRectMake(10.0, 8.0, panelWidth - 20.0, 28.0);

    CGFloat buttonW = 40.0;
    CGFloat buttonH = 40.0;
    CGFloat gap = 6.0;
    CGFloat x = 10.0;
    for (UIButton *button in self.grabNudgeButtons) {
        button.frame = CGRectMake(x, 54.0, buttonW, buttonH);
        x += buttonW + gap;
    }
    CGFloat confirmWidth = 84.0;
    self.grabConfirmButton.frame = CGRectMake(panelWidth - 10.0 - confirmWidth, 54.0, confirmWidth, buttonH);
}

- (void)updateGrabCrosshair {
    if (!self.grabWindow || !self.grabRootController) {
        return;
    }
    CGRect bounds = self.grabRootController.view.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = self.grabWindow.bounds;
    }
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }
    CGPoint point = self.grabPoint;
    point.x = MAX(0.0, MIN(bounds.size.width, point.x));
    point.y = MAX(0.0, MIN(bounds.size.height, point.y));
    self.grabPoint = point;

    self.grabHLine.frame = CGRectMake(0.0, point.y - 0.5, bounds.size.width, 1.0);
    self.grabVLine.frame = CGRectMake(point.x - 0.5, 0.0, 1.0, bounds.size.height);
    self.grabRing.center = point;

    CGSize screenSize = [UIScreen mainScreen].bounds.size;
    if (screenSize.width < 1.0 || screenSize.height < 1.0) {
        screenSize = bounds.size;
    }
    CGPoint screenPoint = point;
    @try {
        screenPoint = [self.grabWindow convertPoint:point toWindow:nil];
    } @catch (NSException *exception) {
        screenPoint = point;
    }
    double nx = MAX(0.0, MIN(1.0, screenPoint.x / screenSize.width));
    double ny = MAX(0.0, MIN(1.0, screenPoint.y / screenSize.height));
    self.grabScreenPoint = screenPoint;
    self.grabNormalizedPoint = CGPointMake(nx, ny);
    self.grabCoordLabel.text = [NSString stringWithFormat:@"x=%.1f  y=%.1f   (%.3f, %.3f)",
                                screenPoint.x, screenPoint.y, nx, ny];
}

- (void)grabTapped:(UITapGestureRecognizer *)recognizer {
    if (!self.grabbing || !self.grabWindow || !self.grabRootController) {
        return;
    }
    if (recognizer.state != UIGestureRecognizerStateEnded) {
        return;
    }
    self.grabPoint = [recognizer locationInView:self.grabRootController.view];
    [self updateGrabCrosshair];
}

- (void)grabPanned:(UIPanGestureRecognizer *)recognizer {
    if (!self.grabbing || !self.grabWindow || !self.grabRootController) {
        return;
    }
    self.grabPoint = [recognizer locationInView:self.grabRootController.view];
    [self updateGrabCrosshair];
}

- (void)grabNudgeTapped:(UIButton *)sender {
    if (!self.grabbing) {
        return;
    }
    CGFloat step = 2.0;
    CGPoint point = self.grabPoint;
    switch (sender.tag) {
        case 1: point.x -= step; break;
        case 2: point.x += step; break;
        case 3: point.y -= step; break;
        case 4: point.y += step; break;
        default: break;
    }
    self.grabPoint = point;
    [self updateGrabCrosshair];
}

- (void)grabBannerPanned:(UIPanGestureRecognizer *)recognizer {
    UIView *rootView = self.grabRootController.view;
    if (!self.grabbing || !self.grabBanner || !rootView) {
        return;
    }
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        self.grabBannerPanStart = self.grabBanner.center;
    }
    CGPoint translation = [recognizer translationInView:rootView];
    CGPoint center = CGPointMake(self.grabBannerPanStart.x + translation.x,
                                 self.grabBannerPanStart.y + translation.y);
    CGRect bounds = rootView.bounds;
    CGFloat halfW = self.grabBanner.bounds.size.width * 0.5;
    CGFloat halfH = self.grabBanner.bounds.size.height * 0.5;
    center.x = MAX(halfW + 4.0, MIN(bounds.size.width - halfW - 4.0, center.x));
    center.y = MAX(halfH + 4.0, MIN(bounds.size.height - halfH - 4.0, center.y));
    self.grabBanner.center = center;
}

- (void)grabConfirmTapped {
    if (!self.grabbing || !self.grabWindow) {
        return;
    }
    [self updateGrabCrosshair];
    CGPoint normalized = self.grabNormalizedPoint;
    CGPoint screenPoint = self.grabScreenPoint;
    NSInteger editing = self.grabEditingIndex;
    [self closeCoordGrabWindow];
    [self promptCoordSaveWithNormalized:normalized screenPoint:screenPoint editingIndex:editing];
}

- (void)cancelCoordGrab {
    if (!self.grabbing) {
        return;
    }
    [self closeCoordGrabWindow];
    AACLogI(@"coord grab cancelled");
    [self showToast:@"已取消抓取"];
}

- (void)closeCoordGrabWindow {
    self.grabbing = NO;
    self.grabWindow.hidden = YES;
    UIWindow *restore = self.previousKeyWindow ?: AACFrontmostAppWindow();
    if (restore) {
        [restore makeKeyAndVisible];
    }
    [self ensureOnTop];
    [self revealBall];
}

/// Text-input alerts are presented on the floating-ball window; that window must be key for the
/// keyboard to appear. Returns the window that was key before, so it can be restored afterwards.
- (UIWindow *)makeBallWindowKeyForTextAlert {
    UIWindow *currentKey = [UIApplication sharedApplication].keyWindow;
    UIWindow *restore = (currentKey && currentKey != self.ballWindow) ? currentKey : nil;
    if (self.ballWindow) {
        [self.ballWindow makeKeyAndVisible];
    }
    return restore;
}

- (void)restoreKeyWindowAfterAlert:(UIWindow *)window {
    if (window && window != self.ballWindow) {
        [window makeKeyAndVisible];
    }
    [self ensureOnTop];
}

- (void)promptCoordSaveWithNormalized:(CGPoint)normalized
                          screenPoint:(CGPoint)screenPoint
                         editingIndex:(NSInteger)index {
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    double defaultDelay = self.lastCoordDelay > 0.0 ? self.lastCoordDelay : 2.5;
    if (index >= 0 && index < (NSInteger)items.count) {
        double saved = [items[(NSUInteger)index][@"delaySeconds"] doubleValue];
        if (saved >= 0.0) {
            defaultDelay = saved;
        }
    }
    NSString *message = [NSString stringWithFormat:@"位置：屏幕 (%.1f, %.1f)　相对 (%.3f, %.3f)\n输入延迟秒数（进入前台后计时，0–600）：",
                         screenPoint.x, screenPoint.y, normalized.x, normalized.y];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:(index >= 0 ? @"修改坐标点击" : @"保存坐标点击")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.keyboardType = UIKeyboardTypeDecimalPad;
        textField.placeholder = @"延迟秒数，例如 2.5";
        textField.text = [NSString stringWithFormat:@"%.2f", defaultDelay];
    }];
    UIWindow *restoreKeyWindow = [self makeBallWindowKeyForTextAlert];
    __weak typeof(self) weakSelf = self;
    UITextField *delayField = alert.textFields.firstObject;
    NSInteger editingIndex = index;
    CGPoint norm = normalized;
    CGPoint screenPt = screenPoint;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存：每次进入前台" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = delayField.text ?: @"";
        [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf saveCoordTapFromField:text
                                   trigger:@"foreground"
                                normalized:norm
                               screenPoint:screenPt
                              editingIndex:editingIndex];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"保存：仅冷启动一次" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *text = delayField.text ?: @"";
        [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf saveCoordTapFromField:text
                                   trigger:@"launch"
                                normalized:norm
                               screenPoint:screenPt
                              editingIndex:editingIndex];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"重新抓取" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf beginCoordGrabEditingIndex:editingIndex];
        });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        [weakSelf restoreKeyWindowAfterAlert:restoreKeyWindow];
    }]];
    [self presentController:alert];
}

- (void)saveCoordTapFromField:(NSString *)text
                      trigger:(NSString *)trigger
                   normalized:(CGPoint)normalized
                  screenPoint:(CGPoint)screenPoint
                 editingIndex:(NSInteger)index {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    double delay = trimmed.length > 0 ? [trimmed doubleValue] : -1.0;
    if (!(delay >= 0.0 && delay <= 600.0)) {
        [self showToast:@"延迟需在 0–600 秒之间，请重新输入"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self promptCoordSaveWithNormalized:normalized screenPoint:screenPoint editingIndex:index];
        });
        return;
    }
    NSMutableArray<NSMutableDictionary *> *items = [self coordTapItems];
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    item[@"x"] = @(normalized.x);
    item[@"y"] = @(normalized.y);
    item[@"xPt"] = @(screenPoint.x);
    item[@"yPt"] = @(screenPoint.y);
    item[@"delaySeconds"] = @(delay);
    item[@"trigger"] = trigger;
    item[@"enabled"] = @YES;
    item[@"createdAt"] = @([[NSDate date] timeIntervalSince1970]);
    item[@"label"] = [NSString stringWithFormat:@"%.2fs @ (%.3f, %.3f)", delay, normalized.x, normalized.y];
    NSInteger savedIndex = index;
    if (index >= 0 && index < (NSInteger)items.count) {
        id oldCreatedAt = items[(NSUInteger)index][@"createdAt"];
        if (oldCreatedAt) {
            item[@"createdAt"] = oldCreatedAt;
        }
        items[(NSUInteger)index] = item;
    } else {
        [items addObject:item];
        savedIndex = (NSInteger)items.count - 1;
    }
    self.lastCoordDelay = delay;
    [self saveCoordTapItems:items];
    BOOL wasAutoEnabled = [self.config boolForKey:@"autoClickEnabled"];
    if (!wasAutoEnabled) {
        [self.config setObject:@YES forKey:@"autoClickEnabled"];
    }
    AACLogI(@"coord tap %@ #%ld: delay=%.2fs trigger=%@ point=(%.3f, %.3f) screen=(%.1f, %.1f) total=%lu",
            index >= 0 ? @"updated" : @"saved", (long)(savedIndex + 1), delay, trigger,
            normalized.x, normalized.y, screenPoint.x, screenPoint.y, (unsigned long)items.count);
    NSString *toast = wasAutoEnabled
        ? [NSString stringWithFormat:@"已保存：下次进入前台 %.2f 秒后点击", delay]
        : [NSString stringWithFormat:@"已保存并开启自动点击：下次进入前台 %.2f 秒后点击", delay];
    [self showToast:toast];
}

#pragma mark Teach mode

- (void)beginTeach {
    if (self.capturing || !self.ballWindow) {
        return;
    }
    if (!self.teachWindow) {
        [self buildTeachWindow];
    }
    self.capturing = YES;
    self.previousKeyWindow = [UIApplication sharedApplication].keyWindow;
    [self ensureOnTop];
    [self layoutTeachWindow];
    [self.teachWindow makeKeyAndVisible];
    [self layoutTeachWindow];
    AACLogI(@"teach mode started");
}

- (void)buildTeachWindow {
    UIWindow *window = nil;
    if (self.ballWindow.windowScene) {
        window = [[UIWindow alloc] initWithWindowScene:self.ballWindow.windowScene];
    } else {
        window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }
    window.tag = kAACTeachWindowTag;
    window.windowLevel = kAACBaseTeachLevel;
    window.backgroundColor = [UIColor clearColor];

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = [UIColor clearColor];
    window.rootViewController = root;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(teachTapped:)];
    tap.delegate = self;
    [root.view addGestureRecognizer:tap];

    UIView *banner = [[UIView alloc] initWithFrame:CGRectZero];
    banner.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.84];
    banner.layer.cornerRadius = 12.0;
    banner.userInteractionEnabled = YES;

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
    label.text = @"教学：点广告的跳过/关闭按钮";
    label.textColor = [UIColor whiteColor];
    label.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.8;

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"取消" forState:UIControlStateNormal];
    [cancel setTitleColor:[UIColor colorWithRed:1.0 green:0.56 blue:0.5 alpha:1.0] forState:UIControlStateNormal];
    cancel.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    [cancel addTarget:self action:@selector(cancelTeach) forControlEvents:UIControlEventTouchUpInside];

    [banner addSubview:label];
    [banner addSubview:cancel];
    [root.view addSubview:banner];

    // Small and draggable: the old full-width bar at the top covered corner skip buttons.
    UIPanGestureRecognizer *bannerPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(teachBannerPanned:)];
    [banner addGestureRecognizer:bannerPan];

    self.teachWindow = window;
    self.teachRootController = root;
    self.teachBanner = banner;
    self.teachLabel = label;
    self.teachCancelButton = cancel;
}

- (void)layoutTeachWindow {
    if (!self.teachWindow || !self.teachRootController) {
        return;
    }
    CGRect bounds = self.teachWindow.bounds;
    if (bounds.size.width < 1.0 || bounds.size.height < 1.0) {
        bounds = [UIScreen mainScreen].bounds;
    }
    self.teachRootController.view.frame = bounds;
    // Compact bar near the lower-middle of the screen, centred horizontally: corner skip/close
    // buttons (top-right, bottom corners) stay visible and tappable. It can also be dragged.
    CGFloat bannerWidth = MIN(292.0, bounds.size.width - 40.0);
    CGFloat bannerHeight = 44.0;
    CGFloat bannerX = (bounds.size.width - bannerWidth) * 0.5;
    CGFloat bannerY = bounds.size.height * 0.56 - bannerHeight * 0.5;
    bannerY = MAX(8.0, MIN(bounds.size.height - bannerHeight - 8.0, bannerY));
    self.teachBanner.frame = CGRectMake(bannerX, bannerY, bannerWidth, bannerHeight);
    self.teachLabel.frame = CGRectMake(12.0, 0.0, bannerWidth - 12.0 - 60.0, bannerHeight);
    self.teachCancelButton.frame = CGRectMake(bannerWidth - 60.0, 5.0, 52.0, 34.0);
}

- (void)teachBannerPanned:(UIPanGestureRecognizer *)recognizer {
    UIView *rootView = self.teachRootController.view;
    if (!self.capturing || !self.teachBanner || !rootView) {
        return;
    }
    if (recognizer.state == UIGestureRecognizerStateBegan) {
        self.teachBannerPanStart = self.teachBanner.center;
    }
    CGPoint translation = [recognizer translationInView:rootView];
    CGPoint center = CGPointMake(self.teachBannerPanStart.x + translation.x,
                                 self.teachBannerPanStart.y + translation.y);
    CGRect bounds = rootView.bounds;
    CGFloat halfW = self.teachBanner.bounds.size.width * 0.5;
    CGFloat halfH = self.teachBanner.bounds.size.height * 0.5;
    center.x = MAX(halfW + 4.0, MIN(bounds.size.width - halfW - 4.0, center.x));
    center.y = MAX(halfH + 4.0, MIN(bounds.size.height - halfH - 4.0, center.y));
    self.teachBanner.center = center;
}

- (void)cancelTeach {
    if (!self.capturing) {
        return;
    }
    self.capturing = NO;
    self.teachWindow.hidden = YES;
    UIWindow *restore = self.previousKeyWindow ?: AACFrontmostAppWindow();
    if (restore) {
        [restore makeKeyAndVisible];
    }
    [self ensureOnTop];
    [self revealBall];
    AACLogI(@"teach mode cancelled");
    [self showToast:@"已取消采集"];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if ([touch.view isKindOfClass:[UIControl class]]) {
        return NO;
    }
    if (self.teachBanner && [touch.view isDescendantOfView:self.teachBanner]) {
        return NO;
    }
    if (self.grabBanner && [touch.view isDescendantOfView:self.grabBanner]) {
        return NO;
    }
    if (self.grabPanel && [touch.view isDescendantOfView:self.grabPanel]) {
        return NO;
    }
    return YES;
}

- (NSArray<UIWindow *> *)teachCandidateWindows {
    NSMutableArray<UIWindow *> *result = [NSMutableArray array];
    UIWindow *keyWindow = [UIApplication sharedApplication].keyWindow;
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window.bounds.size.width < 1.0 || window.bounds.size.height < 1.0) {
            continue;
        }
        if (AACIsOwnOverlayWindow(window)) {
            continue;
        }
        if (AACIsSystemChromeWindow(window)) {
            continue;
        }
        [result addObject:window];
    }
    NSArray<UIWindow *> *snapshot = [result copy];
    [result sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        if (a.windowLevel != b.windowLevel) {
            return a.windowLevel > b.windowLevel ? NSOrderedAscending : NSOrderedDescending;
        }
        if ((a == keyWindow) != (b == keyWindow)) {
            return a == keyWindow ? NSOrderedAscending : NSOrderedDescending;
        }
        NSUInteger ia = [snapshot indexOfObject:a];
        NSUInteger ib = [snapshot indexOfObject:b];
        if (ia != ib) {
            return ia > ib ? NSOrderedAscending : NSOrderedDescending;
        }
        return NSOrderedSame;
    }];
    return result;
}

/// Deepest visible view under `pointInWindow` (in `window` coordinates) that carries short text.
/// Used when a tap hits a big gesture-bearing container (e.g. React Native's UILayoutContainerView)
/// instead of the actual "关闭广告" text node inside it.
static UIView *AACTextLeafAtPoint(UIView *root,
                                  UIWindow *window,
                                  CGPoint pointInWindow,
                                  NSInteger depth,
                                  NSInteger *budget) {
    if (!root || root.hidden || root.alpha < 0.02 || *budget <= 0 || depth > 32) {
        return nil;
    }
    (*budget)--;
    NSArray<UIView *> *subviews = root.subviews;
    for (NSInteger i = (NSInteger)subviews.count - 1; i >= 0; i--) {
        UIView *sub = subviews[(NSUInteger)i];
        if (!sub || sub.hidden || sub.alpha < 0.02 || *budget <= 0) {
            continue;
        }
        CGPoint p = CGPointZero;
        @try {
            p = [sub convertPoint:pointInWindow fromView:window];
        } @catch (NSException *exception) {
            continue;
        }
        if (sub.bounds.size.width <= 0.0 || sub.bounds.size.height <= 0.0) {
            continue;
        }
        if (!CGRectContainsPoint(sub.bounds, p)) {
            continue;
        }
        UIView *found = AACTextLeafAtPoint(sub, window, pointInWindow, depth + 1, budget);
        if (found) {
            return found;
        }
    }
    NSString *text = AACExtractText(root);
    if (text.length > 0 && text.length <= 24) {
        return root;
    }
    return nil;
}

/// Finds the best teaching target at a screen point across all visible app windows, topmost first.
/// Prefers a hit that resolves to a real clickable control; falls back to the first real subview.
/// Windows whose hitTest returns only the window itself (empty area / system overlay) are skipped.
- (UIView *)hitTestTeachPoint:(CGPoint)pointInTeachWindow
                   fromWindow:(UIWindow *)teachWindow
                   outWindow:(UIWindow **)outWindow {
    UIView *fallbackHit = nil;
    UIWindow *fallbackWindow = nil;
    for (UIWindow *window in [self teachCandidateWindows]) {
        CGPoint pointInWindow = CGPointZero;
        @try {
            pointInWindow = [window convertPoint:pointInTeachWindow fromWindow:teachWindow];
        } @catch (NSException *exception) {
            continue;
        }
        if (!CGRectContainsPoint(window.bounds, pointInWindow)) {
            continue;
        }
        UIView *hit = [window hitTest:pointInWindow withEvent:nil];
        if (!hit || hit == window) {
            continue;
        }
        UIView *clickable = AACFindClickableAncestor(hit);
        if (clickable) {
            if (outWindow) {
                *outWindow = window;
            }
            return clickable;
        }
        if (!fallbackHit) {
            fallbackHit = hit;
            fallbackWindow = window;
        }
    }
    if (fallbackHit) {
        if (outWindow) {
            *outWindow = fallbackWindow;
        }
        return fallbackHit;
    }
    return nil;
}

- (void)restoreAfterFailedCapture {
    UIWindow *restore = self.previousKeyWindow ?: AACFrontmostAppWindow();
    if (restore) {
        [restore makeKeyAndVisible];
    }
    [self ensureOnTop];
}

- (void)teachTapped:(UITapGestureRecognizer *)recognizer {
    if (!self.capturing || !self.teachWindow) {
        return;
    }
    CGPoint pointInTeachWindow = [recognizer locationInView:self.teachWindow];
    UIWindow *teachWindow = self.teachWindow;
    self.capturing = NO;
    teachWindow.hidden = YES;

    UIWindow *targetWindow = nil;
    UIView *control = [self hitTestTeachPoint:pointInTeachWindow
                                   fromWindow:teachWindow
                                    outWindow:&targetWindow];
    if (!targetWindow || !control) {
        AACLogE(@"teach failed: no real subview under tap");
        [self restoreAfterFailedCapture];
        [self showToast:@"未命中可点击按钮，请点在跳过/关闭按钮上重试"];
        return;
    }
    if (self.previousKeyWindow && self.previousKeyWindow != targetWindow) {
        [self.previousKeyWindow makeKeyAndVisible];
    }
    [self ensureOnTop];

    // A tap on a React Native text button hit-tests to a big gesture-bearing container
    // (UILayoutContainerView / RCTRootContentView ...). Prefer the small text node under the point
    // so the saved rule records the actual "关闭广告" label instead of a full-screen container.
    if (targetWindow) {
        CGPoint pointInTarget = pointInTeachWindow;
        @try {
            pointInTarget = [targetWindow convertPoint:pointInTeachWindow fromWindow:teachWindow];
        } @catch (NSException *exception) {
            pointInTarget = pointInTeachWindow;
        }
        CGRect controlFrame = [control convertRect:control.bounds toView:targetWindow];
        CGFloat windowArea = targetWindow.bounds.size.width * targetWindow.bounds.size.height;
        CGFloat controlArea = controlFrame.size.width * controlFrame.size.height;
        BOOL bigContainer = windowArea > 0.0 && (controlArea / windowArea) > 0.20;
        if (bigContainer && ![control isKindOfClass:[UIControl class]]) {
            NSInteger leafBudget = 1500;
            UIView *leaf = AACTextLeafAtPoint(targetWindow, targetWindow, pointInTarget, 0, &leafBudget);
            if (leaf && leaf != control) {
                CGRect leafFrame = [leaf convertRect:leaf.bounds toView:targetWindow];
                CGFloat leafArea = leafFrame.size.width * leafFrame.size.height;
                if (leafArea > 4.0 && windowArea > 0.0 && (leafArea / windowArea) <= 0.15) {
                    AACLogI(@"teach: hit=%@ covers %.0f%% of window, refined to text leaf=%@ text=%@",
                            NSStringFromClass([control class]), (controlArea / windowArea) * 100.0,
                            NSStringFromClass([leaf class]), AACExtractText(leaf));
                    control = leaf;
                }
            }
        }
    }

    // hitTestTeachPoint already resolved the nearest UIControl / gesture view when there was one.
    // A plain view with no gesture recognizers is accepted only if it looks like a real button:
    // text-bearing or button-sized (some ads use image-only views with raw touchesBegan:).
    if (![control isKindOfClass:[UIControl class]] && control.gestureRecognizers.count == 0) {
        UIView *rootView = targetWindow.rootViewController.view;
        CGRect hitFrame = [control convertRect:control.bounds toView:targetWindow];
        CGFloat windowArea = targetWindow.bounds.size.width * targetWindow.bounds.size.height;
        CGFloat hitArea = hitFrame.size.width * hitFrame.size.height;
        BOOL isRoot = (control == targetWindow || control == rootView);
        BOOL hasText = AACExtractText(control).length > 0;
        BOOL smallEnough = (windowArea > 0.0 && hitArea > 0.0 && (hitArea / windowArea) <= 0.12);
        if (isRoot || !(hasText || smallEnough)) {
            AACLogE(@"teach rejected: hit=%@ text=%@ frame=%@ (not a clickable target)",
                    NSStringFromClass([control class]), AACExtractText(control), NSStringFromCGRect(hitFrame));
            [self restoreAfterFailedCapture];
            [self showToast:@"这里不是按钮，请点在跳过/关闭按钮上重试"];
            return;
        }
    }
    if ([control isKindOfClass:[UIWindow class]]) {
        [self restoreAfterFailedCapture];
        [self showToast:@"未命中可点击按钮，请重试"];
        return;
    }

    NSMutableDictionary *rule = [self buildRuleForView:control window:targetWindow];
    if (!rule) {
        [self restoreAfterFailedCapture];
        [self showToast:@"这个控件不能作为点击目标，请重试"];
        return;
    }
    AACLogI(@"teach captured: class=%@ text=%@ ancestors=%@ frame=%@ window=%@",
            rule[@"controlClass"], rule[@"rawText"], rule[@"ancestors"], rule[@"relFrame"],
            NSStringFromClass([targetWindow class]));
    [self confirmRule:rule];
}

- (NSMutableDictionary *)buildRuleForView:(UIView *)view window:(UIWindow *)window {
    if (!view || !window || [view isKindOfClass:[UIWindow class]]) {
        return nil;
    }
    NSString *controlClass = NSStringFromClass([view class]) ?: @"";
    Class controlCls = NSClassFromString(controlClass);
    if (controlClass.length == 0 || (controlCls && [controlCls isSubclassOfClass:[UIWindow class]])) {
        return nil;
    }
    NSString *rawText = AACExtractText(view);
    NSString *normText = AACNormalizeText(rawText);
    NSString *name = rawText.length > 0 ? rawText : NSStringFromClass([view class]);
    if (name.length > 24) {
        name = [name substringToIndex:24];
    }
    CGRect relativeFrame = AACRelativeFrame(view, window);
    CGFloat relArea = relativeFrame.size.width * relativeFrame.size.height;
    // Full-screen containers / big empty layouts are never a skip button (v0.4.4).
    if (relArea >= 0.5) {
        return nil;
    }
    if (rawText.length == 0 && relArea > 0.2) {
        return nil;
    }
    NSArray<NSString *> *ancestors = AACAncestorClasses(view);
    if (ancestors.count > 8) {
        ancestors = [ancestors subarrayWithRange:NSMakeRange(0, 8)];
    }

    NSMutableDictionary *rule = [NSMutableDictionary dictionary];
    rule[@"name"] = name ?: @"规则";
    rule[@"controlClass"] = NSStringFromClass([view class]) ?: @"";
    rule[@"rawText"] = rawText ?: @"";
    rule[@"textNorm"] = normText ?: @"";
    rule[@"a11yId"] = view.accessibilityIdentifier ?: @"";
    rule[@"ancestors"] = ancestors ?: @[];
    rule[@"vcClass"] = AACViewControllerClassForView(view) ?: @"";
    rule[@"relFrame"] = @[@(relativeFrame.origin.x), @(relativeFrame.origin.y),
                          @(relativeFrame.size.width), @(relativeFrame.size.height)];
    rule[@"enabled"] = @YES;
    rule[@"hits"] = @0;
    rule[@"fails"] = @0;
    rule[@"createdAt"] = @([[NSDate date] timeIntervalSince1970]);
    return rule;
}

- (void)confirmRule:(NSMutableDictionary *)rule {
    NSArray *ancestors = rule[@"ancestors"];
    NSString *ancestorText = @"";
    if ([ancestors isKindOfClass:[NSArray class]] && ancestors.count > 0) {
        NSArray *prefix = ancestors.count > 3 ? [ancestors subarrayWithRange:NSMakeRange(0, 3)] : ancestors;
        ancestorText = [prefix componentsJoinedByString:@" → "];
    }
    NSString *text = rule[@"rawText"];
    NSString *message = [NSString stringWithFormat:@"控件：%@\n文本：%@\n父级：%@",
                         rule[@"controlClass"] ?: @"",
                         [text isKindOfClass:[NSString class]] && text.length > 0 ? text : @"（无文本，仅按类名/位置匹配）",
                         ancestorText.length > 0 ? ancestorText : @"（无）"];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"保存自动点击规则？"
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存并启用自动点击" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        AACOverlay *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf.delegate overlay:strongSelf didCaptureRule:rule];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentController:alert];
}

@end
