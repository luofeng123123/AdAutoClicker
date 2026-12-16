#import "AACScanner.h"
#import "AACMatcher.h"
#import "AACAdContext.h"
#import "AACUtil.h"

@interface AACScanner ()
@property (nonatomic, weak) AACConfig *config;
@property (nonatomic, weak) UIWindow *currentWindow;
@property (nonatomic, strong) AACAdContext *currentAdContext;
@property (nonatomic, strong) NSMutableArray<AACMatch *> *matches;
@property (nonatomic, assign) NSInteger budget;
@property (nonatomic, assign) NSInteger maxDepth;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *lastAdContexts;
@end

/// YES when a (usually non-interactive) label carries skip/close target text. Inside an ad layer
/// such a label is a valid tap target for TouchSynth because the parent control handles the touch.
static BOOL AACViewTextLooksLikeSkipTarget(UIView *view, AACConfig *config) {
    NSString *text = nil;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        text = label.text.length > 0 ? label.text : label.attributedText.string;
        if (text.length == 0) {
            text = view.accessibilityLabel;
        }
    } else {
        text = view.accessibilityLabel;
    }
    if (text.length == 0 || text.length > 24) {
        return NO;
    }
    NSString *norm = AACNormalizeText(text);
    if (norm.length == 0) {
        return NO;
    }
    for (NSString *target in [config arrayForKey:@"targetTexts"]) {
        if (![target isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *normalizedTarget = AACNormalizeText(target);
        if (normalizedTarget.length > 0 && [norm containsString:normalizedTarget]) {
            return YES;
        }
    }
    return NO;
}

@implementation AACScanner

- (NSArray<AACMatch *> *)scanWithConfig:(AACConfig *)config {
    self.config = config;
    self.matches = [NSMutableArray array];
    self.budget = MAX((NSInteger)200, [config integerForKey:@"maxNodes"]);
    self.maxDepth = MAX((NSInteger)3, [config integerForKey:@"maxDepth"]);
    NSMutableArray<NSString *> *contextSummaries = [NSMutableArray array];

    NSArray<UIWindow *> *windows = [UIApplication sharedApplication].windows;
    UIWindow *keyWindow = [UIApplication sharedApplication].keyWindow;
    windows = [windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        if (a == keyWindow && b != keyWindow) {
            return NSOrderedAscending;
        }
        if (b == keyWindow && a != keyWindow) {
            return NSOrderedDescending;
        }
        if (a.windowLevel > b.windowLevel) {
            return NSOrderedAscending;
        }
        if (a.windowLevel < b.windowLevel) {
            return NSOrderedDescending;
        }
        return NSOrderedSame;
    }];

    for (UIWindow *window in windows) {
        if (self.budget <= 0) {
            break;
        }
        if (!window || window.hidden || window.alpha < 0.05) {
            continue;
        }
        if (window.bounds.size.width <= 0.0 || window.bounds.size.height <= 0.0) {
            continue;
        }
        if (window.tag == 0x41414301 || window.tag == 0x41414302) {
            continue;
        }
        if ([NSStringFromClass([window class]) hasPrefix:@"AAC"]) {
            continue;
        }
        if (AACIsSystemChromeWindow(window)) {
            continue;
        }
        self.currentWindow = window;
        self.currentAdContext = [AACAdLayerDetector analyzeWindow:window config:config];
        if (self.currentAdContext.summary.length > 0) {
            [contextSummaries addObject:[NSString stringWithFormat:@"%@{%@}",
                                         NSStringFromClass([window class]), self.currentAdContext.summary]];
        }
        [self scanView:window depth:0];
    }
    self.lastAdContexts = [contextSummaries copy];

    [self.matches sortUsingComparator:^NSComparisonResult(AACMatch *a, AACMatch *b) {
        if (a.score > b.score) {
            return NSOrderedAscending;
        }
        if (a.score < b.score) {
            return NSOrderedDescending;
        }
        return [a.key compare:b.key];
    }];

    return [self.matches copy];
}

- (void)scanView:(UIView *)view depth:(NSInteger)depth {
    if (self.budget <= 0 || !view) {
        return;
    }
    if (view.hidden || view.alpha < 0.02) {
        return;
    }
    self.budget--;

    BOOL candidate = NO;
    if ([view isKindOfClass:[UIControl class]]) {
        UIControl *control = (UIControl *)view;
        if (control.enabled && control.userInteractionEnabled) {
            candidate = YES;
        }
    } else if (view.gestureRecognizers.count > 0 && view.userInteractionEnabled) {
        candidate = YES;
    }

    // Inside a recognised ad layer also score plain views: several ad SDKs (e.g. GDT splash)
    // implement the skip button as a custom UIView without UIControl/gesture recognizer, and the
    // "跳过" text may live on a child UILabel. TouchSynth can tap any view's centre; full-screen
    // containers are filtered out by AACMatcher's big-container penalty.
    if (!candidate && self.currentAdContext.isAdLayer && view != self.currentWindow) {
        if (view.userInteractionEnabled) {
            candidate = YES;
        } else if (AACViewTextLooksLikeSkipTarget(view, self.config)) {
            candidate = YES;
        }
    }

    if (candidate && self.currentWindow) {
        AACMatch *match = [AACMatcher evaluateView:view
                                            window:self.currentWindow
                                            config:self.config
                                         adContext:self.currentAdContext];
        if (match) {
            [self.matches addObject:match];
        }
    }

    if (depth >= self.maxDepth) {
        return;
    }
    for (UIView *subview in view.subviews) {
        if (self.budget <= 0) {
            break;
        }
        [self scanView:subview depth:depth + 1];
    }
}

@end
