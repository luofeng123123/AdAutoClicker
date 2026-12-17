#import "AACAdContext.h"
#import "AACUtil.h"
#import <dispatch/dispatch.h>

static NSArray<NSString *> *AACStrongCTAPhrases(void) {
    static NSArray<NSString *> *phrases;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        phrases = @[ @"立即下载", @"立即安装", @"立即体验", @"立即打开", @"立即查看", @"立即播放",
                     @"立即领取", @"免费下载", @"下载安装", @"马上下载", @"马上安装", @"点击下载",
                     @"点击查看", @"查看详情", @"了解更多", @"打开看看", @"去看看", @"去逛逛",
                     @"install now", @"download now", @"learn more", @"get it now", @"play now",
                     @"shop now", @"open now", @"view more", @"try now" ];
    });
    return phrases;
}

static NSArray<NSString *> *AACSkipPhrases(void) {
    static NSArray<NSString *> *phrases;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        phrases = @[ @"跳过", @"关闭", @"skip", @"close", @"我知道了", @"以后再说" ];
    });
    return phrases;
}

static BOOL AACTextLooksLikeCountdown(NSString *lower) {
    if (lower.length == 0) {
        return NO;
    }
    static NSRegularExpression *patternAfter, *patternBefore, *patternBare;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        patternAfter = [NSRegularExpression regularExpressionWithPattern:@"(跳过|关闭|skip|close)[^a-z]{0,4}\\d" options:0 error:nil];
        patternBefore = [NSRegularExpression regularExpressionWithPattern:@"\\d+[^a-z]{0,2}(秒|s)?[^a-z]{0,2}(跳过|关闭|skip|close)" options:0 error:nil];
        patternBare = [NSRegularExpression regularExpressionWithPattern:@"^\\d+\\s*(s|秒)$" options:0 error:nil];
    });
    NSRange full = NSMakeRange(0, lower.length);
    if ([patternAfter firstMatchInString:lower options:0 range:full]) {
        return YES;
    }
    if ([patternBefore firstMatchInString:lower options:0 range:full]) {
        return YES;
    }
    return [patternBare firstMatchInString:lower options:0 range:full] != nil;
}

static NSString *AACCheapTextForView(UIView *view) {
    if ([view isKindOfClass:[UILabel class]]) {
        return ((UILabel *)view).text;
    }
    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        if (button.currentTitle.length > 0) {
            return button.currentTitle;
        }
        if (button.titleLabel.text.length > 0) {
            return button.titleLabel.text;
        }
        if (@available(iOS 15.0, *)) {
            if (button.configuration.title.length > 0) {
                return button.configuration.title;
            }
        }
        return button.accessibilityLabel;
    }
    // RCTTextView-style custom text views: read `attributedText` / `text` like AACExtractText does.
    @try {
        if ([view respondsToSelector:@selector(attributedText)]) {
            id attributed = [view valueForKey:@"attributedText"];
            if ([attributed isKindOfClass:[NSAttributedString class]] && [(NSAttributedString *)attributed string].length > 0) {
                return [(NSAttributedString *)attributed string];
            }
        }
        if ([view respondsToSelector:@selector(text)]) {
            id text = [view valueForKey:@"text"];
            if ([text isKindOfClass:[NSString class]] && [(NSString *)text length] > 0) {
                return (NSString *)text;
            }
        }
    } @catch (NSException *exception) {
    }
    return view.accessibilityLabel;
}

@implementation AACAdContext
@end

@implementation AACAdLayerDetector

+ (AACAdContext *)analyzeWindow:(UIWindow *)window config:(AACConfig *)config {
    AACAdContext *ctx = [[AACAdContext alloc] init];
    if (!window || !config) {
        return ctx;
    }

    NSArray<NSString *> *classKeywords = [config arrayForKey:@"classKeywords"];
    NSArray<NSString *> *ctaPhrases = AACStrongCTAPhrases();
    NSArray<NSString *> *skipPhrases = AACSkipPhrases();
    NSArray *countdownPatterns = [config arrayForKey:@"countdownPatterns"];
    BOOL detectCountdownLabels = [config boolForKey:@"detectCountdownLabels"];

    NSMutableString *classBlob = [NSMutableString string];
    NSString *windowClass = NSStringFromClass([window class]);
    if (windowClass.length > 0) {
        [classBlob appendFormat:@"%@|", windowClass];
    }
    NSString *rootVCClass = window.rootViewController ? NSStringFromClass([window.rootViewController class]) : @"";
    if (rootVCClass.length > 0) {
        [classBlob appendFormat:@"%@|", rootVCClass];
    }

    // Breadth-first walk with the configured node budget (v0.4.4): React Native modals / small
    // floating popups hang off the top-level window (UITransitionView -> RNSModalScreen), while a
    // deep main-screen feed can contain thousands of nodes. BFS reaches the popup early instead of
    // exhausting a small DFS budget inside the main content (the old 800-node cap missed them).
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
    NSUInteger head = 0;
    NSInteger visited = 0;
    NSInteger maxNodes = [config integerForKey:@"maxNodes"];
    if (maxNodes < 800) {
        maxNodes = 800;
    }
    if (maxNodes > 8000) {
        maxNodes = 8000;
    }
    while (head < queue.count && visited < maxNodes) {
        UIView *view = queue[head];
        head++;
        visited++;
        if (view.hidden || view.alpha < 0.02) {
            continue;
        }
        if (classBlob.length < 6000) {
            NSString *cls = NSStringFromClass([view class]);
            if (cls.length > 0) {
                [classBlob appendFormat:@"%@|", cls];
            }
        }

        NSString *text = AACCheapTextForView(view);
        if (text.length > 0 && text.length <= 40) {
            NSString *lower = text.lowercaseString;
            if (!ctx.hasCTA) {
                for (NSString *phrase in ctaPhrases) {
                    if ([lower containsString:phrase]) {
                        ctx.hasCTA = YES;
                        ctx.ctaCount++;
                        break;
                    }
                }
            } else {
                for (NSString *phrase in ctaPhrases) {
                    if ([lower containsString:phrase]) {
                        ctx.ctaCount++;
                        break;
                    }
                }
            }
            if (!ctx.hasAdMark) {
                if ([text containsString:@"广告"] || [lower containsString:@"sponsored"]
                    || [lower containsString:@"advertisement"] || [lower isEqualToString:@"ad"]) {
                    ctx.hasAdMark = YES;
                }
            }
            if (!ctx.hasSkipText) {
                for (NSString *word in skipPhrases) {
                    if ([lower containsString:word]) {
                        ctx.hasSkipText = YES;
                        break;
                    }
                }
            }
            if (!ctx.hasCountdown && (AACTextLooksLikeCountdown(lower)
                                      || (detectCountdownLabels && AACTextMatchesPatterns(text, countdownPatterns)))) {
                ctx.hasCountdown = YES;
            }
        }

        NSArray<UIView *> *subviews = view.subviews;
        if (subviews.count > 0 && queue.count < (NSUInteger)maxNodes) {
            for (UIView *sub in subviews) {
                if (sub && !sub.hidden && sub.alpha >= 0.02) {
                    [queue addObject:sub];
                }
            }
        }
    }

    NSString *lowerBlob = classBlob.lowercaseString;
    for (NSString *keyword in classKeywords) {
        if (![keyword isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *lowerKeyword = keyword.lowercaseString;
        if (lowerKeyword.length > 0 && [lowerBlob containsString:lowerKeyword]) {
            ctx.hasAdClass = YES;
            break;
        }
    }

    BOOL highLevelWindow = window.windowLevel > 0.5;
    // Signals that are meaningful on their own: SDK-ish class names or an explicit "广告" mark.
    // CTA text alone is only trusted together with a countdown / skip text / high-level window.
    BOOL strongAd = ctx.hasAdClass || ctx.hasAdMark
        || (ctx.hasCTA && (highLevelWindow || ctx.hasSkipText || ctx.hasCountdown))
        || (highLevelWindow && ctx.hasSkipText && (ctx.hasCountdown || ctx.hasCTA));
    ctx.isAdLayer = strongAd;

    // Focus view: for a main-window interstitial presented modally, only the presented view is the
    // ad layer; the app's own navigation buttons behind it must not receive structural bonuses.
    UIView *focus = window;
    if (!highLevelWindow && window.rootViewController) {
        UIViewController *presented = window.rootViewController.presentedViewController;
        UIView *presentedView = presented.view;
        if (presentedView && presentedView.window == window) {
            CGRect frameInWindow = [presentedView convertRect:presentedView.bounds toView:window];
            CGFloat windowArea = window.bounds.size.width * window.bounds.size.height;
            CGFloat presentedArea = frameInWindow.size.width * frameInWindow.size.height;
            if (windowArea > 0.0 && presentedArea / windowArea >= 0.6) {
                focus = presentedView;
            }
        }
    }
    ctx.focusView = focus;
    ctx.summary = [NSString stringWithFormat:@"adLayer=%@ class=%@ cta=%ld mark=%@ skip=%@ countdown=%@ level=%.0f nodes=%ld",
                   ctx.isAdLayer ? @"1" : @"0",
                   ctx.hasAdClass ? @"1" : @"0",
                   (long)ctx.ctaCount,
                   ctx.hasAdMark ? @"1" : @"0",
                   ctx.hasSkipText ? @"1" : @"0",
                   ctx.hasCountdown ? @"1" : @"0",
                   window.windowLevel,
                   (long)visited];
    return ctx;
}

@end
