#import "AACOverlay.h"
#import "AACUtil.h"
#import "AACLogger.h"
#import <dispatch/dispatch.h>

static const NSInteger kAACBallWindowTag = 0x41414301;
static const NSInteger kAACTeachWindowTag = 0x41414302;
// Start well above UIWindowLevelAlert: many splash-ad SDKs put their ad in a
// separate UIWindow at UIWindowLevelAlert + 1 ... + N, which used to cover the ball.
// UIWindowLevelAlert is an extern const (not usable in a static initializer), so use literals:
// UIWindowLevelNormal = 0, StatusBar = 1000, Alert = 2000.
static const CGFloat kAACBaseBallLevel = 3000.0;
static const CGFloat kAACBaseTeachLevel = 3100.0;
// Ignore UIKit-internal windows with absurd levels (e.g. keyboard/text-effects) when measuring.
static const CGFloat kAACTrackedMaxAppLevel = 1000000.0;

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
@property (nonatomic, weak) UIWindow *previousKeyWindow;
@end

@implementation AACOverlay

- (instancetype)initWithConfig:(AACConfig *)config delegate:(id<AACOverlayDelegate>)delegate {
    self = [super init];
    if (self) {
        _config = config;
        _delegate = delegate;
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
        if (window == self.ballWindow || window == self.teachWindow) {
            continue;
        }
        if (window.tag == kAACBallWindowTag || window.tag == kAACTeachWindowTag) {
            continue;
        }
        if ([NSStringFromClass([window class]) hasPrefix:@"AAC"]) {
            continue;
        }
        if (AACIsSystemChromeWindow(window)) {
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
    if (self.capturing) {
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
    label.text = @"教学：点击广告上的关闭 / 跳过按钮";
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
    self.teachBanner.frame = CGRectMake(12.0, 58.0, bounds.size.width - 24.0, 46.0);
    CGFloat bannerWidth = self.teachBanner.bounds.size.width;
    self.teachLabel.frame = CGRectMake(12.0, 0.0, bannerWidth - 12.0 - 64.0, 46.0);
    self.teachCancelButton.frame = CGRectMake(bannerWidth - 64.0, 6.0, 56.0, 34.0);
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
        if (window.tag == kAACBallWindowTag || window.tag == kAACTeachWindowTag) {
            continue;
        }
        if ([NSStringFromClass([window class]) hasPrefix:@"AAC"]) {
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
