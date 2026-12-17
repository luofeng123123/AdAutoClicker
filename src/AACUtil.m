#import "AACUtil.h"
#import <dispatch/dispatch.h>

NSString *AACDataDirectory(void) {
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask];
    NSString *base = urls.firstObject.path;
    if (base.length == 0) {
        base = NSTemporaryDirectory();
    }
    return [base stringByAppendingPathComponent:@"AdAutoClicker"];
}

NSString *AACNormalizeText(NSString *text) {
    if (text.length == 0) {
        return @"";
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    BOOL lastWasDigit = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([ws characterIsMember:c]) {
            continue;
        }
        BOOL isAsciiDigit = (c >= '0' && c <= '9');
        BOOL isFullWidthDigit = (c >= 0xFF10 && c <= 0xFF19);
        if (isAsciiDigit || isFullWidthDigit) {
            if (!lastWasDigit) {
                [out appendString:@"#"];
            }
            lastWasDigit = YES;
            continue;
        }
        lastWasDigit = NO;
        NSString *piece = [NSString stringWithCharacters:&c length:1];
        [out appendString:piece.lowercaseString];
    }
    return [out copy];
}

BOOL AACTextMatchesPatterns(NSString *text, NSArray *patterns) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0 || text.length > 64) {
        return NO;
    }
    if (![patterns isKindOfClass:[NSArray class]] || patterns.count == 0) {
        return NO;
    }
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSMutableDictionary dictionary];
    });
    NSRange full = NSMakeRange(0, text.length);
    NSUInteger checked = 0;
    BOOL matched = NO;
    for (id item in patterns) {
        if (++checked > 32) {
            break;
        }
        if (![item isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *source = (NSString *)item;
        if (source.length == 0 || source.length > 200) {
            continue;
        }
        NSRegularExpression *regex = nil;
        @synchronized (cache) {
            regex = cache[source];
        }
        if (!regex) {
            regex = [NSRegularExpression regularExpressionWithPattern:source
                                                              options:NSRegularExpressionCaseInsensitive
                                                                error:nil];
            if (!regex) {
                continue;
            }
            @synchronized (cache) {
                if (cache.count > 64) {
                    [cache removeAllObjects];
                }
                cache[source] = regex;
            }
        }
        if ([regex firstMatchInString:text options:0 range:full]) {
            matched = YES;
            break;
        }
    }
    return matched;
}

static void AACCollectLabels(UIView *root, NSMutableArray<NSString *> *parts, NSInteger depth, NSInteger *visited) {
    if (parts.count >= 3 || *visited > 12 || depth > 2) {
        return;
    }
    for (UIView *sub in root.subviews) {
        (*visited)++;
        if ([sub isKindOfClass:[UILabel class]]) {
            NSString *t = ((UILabel *)sub).text;
            if (t.length > 0) {
                NSString *trim = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (trim.length > 0 && trim.length <= 24 && ![parts containsObject:trim]) {
                    [parts addObject:trim];
                }
            }
        }
        if (parts.count >= 3) {
            return;
        }
        AACCollectLabels(sub, parts, depth + 1, visited);
        if (parts.count >= 3) {
            return;
        }
    }
}

NSString *AACExtractText(UIView *view) {
    if (!view) {
        return @"";
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];

    void (^add)(NSString *) = ^(NSString *raw) {
        if (![raw isKindOfClass:[NSString class]] || raw.length == 0) {
            return;
        }
        NSString *trim = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trim.length == 0 || trim.length > 24) {
            return;
        }
        if (![parts containsObject:trim]) {
            [parts addObject:trim];
        }
    };

    if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        add(button.currentTitle);
        add(button.titleLabel.text);
        add([button attributedTitleForState:UIControlStateNormal].string);
        if (@available(iOS 15.0, *)) {
            // Configuration-based buttons (iOS 15+) keep their title in `configuration`, not in currentTitle.
            add(button.configuration.title);
        }
    }
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        add(label.text);
        if (label.text.length == 0) {
            add(label.attributedText.string);
        }
    }
    // React Native's RCTTextView (and similar custom text views) store their string in `text` /
    // `attributedText` without being a UILabel, so AACExtractText used to miss them.
    if (![view isKindOfClass:[UILabel class]] && ![view isKindOfClass:[UIButton class]]) {
        @try {
            if ([view respondsToSelector:@selector(attributedText)]) {
                id attributed = [view valueForKey:@"attributedText"];
                if ([attributed isKindOfClass:[NSAttributedString class]]) {
                    add([(NSAttributedString *)attributed string]);
                }
            }
            if ([view respondsToSelector:@selector(text)]) {
                id text = [view valueForKey:@"text"];
                if ([text isKindOfClass:[NSString class]]) {
                    add((NSString *)text);
                }
            }
        } @catch (NSException *exception) {
            // Third-party custom views may reject KVC; ignore and keep other signals.
        }
    }
    if (view.accessibilityLabel.length > 0) {
        add(view.accessibilityLabel);
    }

    if (parts.count == 0) {
        NSInteger visited = 0;
        AACCollectLabels(view, parts, 0, &visited);
    }

    return [parts componentsJoinedByString:@" "];
}

NSString *AACViewControllerClassForView(UIView *view) {
    UIResponder *responder = view.nextResponder;
    NSInteger steps = 0;
    while (responder && steps < 24) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            return NSStringFromClass([responder class]);
        }
        responder = responder.nextResponder;
        steps++;
    }
    return @"";
}

NSArray<NSString *> *AACAncestorClasses(UIView *view) {
    NSMutableArray<NSString *> *classes = [NSMutableArray array];
    UIView *parent = view.superview;
    NSInteger steps = 0;
    while (parent && steps < 10) {
        NSString *name = [parent isKindOfClass:[UIWindow class]] ? @"UIWindow" : NSStringFromClass([parent class]);
        if (name.length > 0) {
            [classes addObject:name];
        }
        parent = parent.superview;
        steps++;
    }
    return classes;
}

CGRect AACRelativeFrame(UIView *view, UIWindow *window) {
    if (!view || !window) {
        return CGRectZero;
    }
    CGRect frame = [view convertRect:view.bounds toView:window];
    CGSize size = window.bounds.size;
    if (size.width <= 0.0 || size.height <= 0.0) {
        return CGRectZero;
    }
    return CGRectMake(frame.origin.x / size.width,
                      frame.origin.y / size.height,
                      frame.size.width / size.width,
                      frame.size.height / size.height);
}

BOOL AACViewIsVisible(UIView *view) {
    if (!view || view.hidden || view.alpha < 0.02 || view.window == nil) {
        return NO;
    }
    UIView *parent = view.superview;
    while (parent) {
        if (parent.hidden || parent.alpha < 0.02) {
            return NO;
        }
        parent = parent.superview;
    }
    return YES;
}

static BOOL AACIsOwnWindow(UIWindow *window) {
    if (!window) {
        return NO;
    }
    if (window.tag == 0x41414301 || window.tag == 0x41414302) {
        return YES;
    }
    return [NSStringFromClass([window class]) hasPrefix:@"AAC"];
}

BOOL AACIsSystemChromeWindow(UIWindow *window) {
    if (!window) {
        return NO;
    }
    NSString *name = NSStringFromClass([window class]) ?: @"";
    static NSArray<NSString *> *prefixes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        prefixes = @[ @"UITextEffects", @"UIRemoteKeyboard", @"UIEditingOverlay",
                      @"UIInputWindowController", @"UISystemGestureGate", @"UIAutoFill",
                      @"UIStatusBar", @"UISceneUIWindow", @"UISystemInput" ];
    });
    for (NSString *prefix in prefixes) {
        if ([name hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

UIWindow *AACFrontmostAppWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *keyWindow = app.keyWindow;
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIWindow *w in app.windows) {
        if (!w || w.hidden || w.alpha < 0.05 || w.bounds.size.width <= 0.0 || w.bounds.size.height <= 0.0) {
            continue;
        }
        if (AACIsOwnWindow(w)) {
            continue;
        }
        if (AACIsSystemChromeWindow(w)) {
            continue;
        }
        [windows addObject:w];
    }
    if (keyWindow && [windows containsObject:keyWindow]) {
        return keyWindow;
    }
    [windows sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        if (a.windowLevel > b.windowLevel) {
            return NSOrderedAscending;
        }
        if (a.windowLevel < b.windowLevel) {
            return NSOrderedDescending;
        }
        return NSOrderedSame;
    }];
    return windows.firstObject;
}

BOOL AACViewTextMatchesTargets(UIView *view, NSArray *targetTexts) {
    if (!view || targetTexts.count == 0) {
        return NO;
    }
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
    for (NSString *target in targetTexts) {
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

static void AACFindTapLeaf(UIView *root, NSArray *targetTexts, NSInteger depth, NSInteger *budget, UIView **best) {
    if (!root || *budget <= 0 || depth > 5) {
        return;
    }
    for (UIView *sub in root.subviews) {
        if (*budget <= 0) {
            return;
        }
        (*budget)--;
        if (sub.hidden || sub.alpha < 0.02) {
            continue;
        }
        if ([sub isKindOfClass:[UILabel class]] && AACViewTextMatchesTargets(sub, targetTexts)) {
            CGRect frame = sub.frame;
            if (frame.size.width > 2.0 && frame.size.height > 2.0) {
                CGFloat area = frame.size.width * frame.size.height;
                CGFloat bestArea = *best ? ((*best).frame.size.width * (*best).frame.size.height) : CGFLOAT_MAX;
                if (!*best || area < bestArea) {
                    *best = sub;
                }
            }
        }
        AACFindTapLeaf(sub, targetTexts, depth + 1, budget, best);
    }
}

UIView *AACTapTargetInView(UIView *view, NSArray *targetTexts) {
    if (!view || targetTexts.count == 0) {
        return view;
    }
    // Controls already have correct hit-testing across their whole bounds; only plain containers
    // need their text leaf resolved (the label can be offset far from the container centre).
    if ([view isKindOfClass:[UIControl class]]) {
        return view;
    }
    NSInteger budget = 200;
    UIView *best = nil;
    AACFindTapLeaf(view, targetTexts, 0, &budget, &best);
    if (best && best.window && !best.hidden && best.alpha > 0.02) {
        CGRect bestFrame = [best convertRect:best.bounds toView:view.window];
        CGRect rootFrame = [view convertRect:view.bounds toView:view.window];
        BOOL insideRoot = CGRectContainsRect(CGRectInset(rootFrame, -1.0, -1.0), bestFrame);
        if (insideRoot && bestFrame.size.width > 4.0 && bestFrame.size.height > 4.0) {
            return best;
        }
    }
    return view;
}

NSInteger AACCountdownValue(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        return -1;
    }
    static NSArray<NSRegularExpression *> *patterns = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSString *> *sources = @[
            @"(?:跳过|关闭|skip|close)\\s*[:：]?\\s*(\\d{1,2})",
            @"(\\d{1,2})\\s*(?:s|秒)?\\s*(?:后)?\\s*(?:跳过|关闭|skip|close)",
            @"(?:广告|广告中|ad)\\s*(\\d{1,2})\\s*(?:s|秒)",
            @"(\\d{1,2})\\s*(?:s|秒)"
        ];
        NSMutableArray *list = [NSMutableArray array];
        for (NSString *source in sources) {
            NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:source
                                                                                   options:NSRegularExpressionCaseInsensitive
                                                                                     error:nil];
            if (regex) {
                [list addObject:regex];
            }
        }
        patterns = [list copy];
    });
    NSString *lower = text.lowercaseString;
    NSRange full = NSMakeRange(0, lower.length);
    for (NSRegularExpression *regex in patterns) {
        NSTextCheckingResult *result = [regex firstMatchInString:lower options:0 range:full];
        if (result && result.numberOfRanges >= 2) {
            NSRange range = [result rangeAtIndex:1];
            if (range.location != NSNotFound && range.length > 0) {
                NSString *digits = [lower substringWithRange:range];
                NSInteger value = [digits integerValue];
                if (value >= 0 && value <= 99) {
                    return value;
                }
            }
        }
    }
    return -1;
}

UIView *AACFindClickableAncestor(UIView *view) {
    UIView *current = view;
    NSInteger steps = 0;
    while (current && steps < 12) {
        if ([current isKindOfClass:[UIControl class]]) {
            UIControl *control = (UIControl *)current;
            if (control.enabled && control.userInteractionEnabled && !control.hidden && control.alpha > 0.02) {
                return current;
            }
        } else if (current.gestureRecognizers.count > 0 && current.userInteractionEnabled && !current.hidden && current.alpha > 0.02) {
            return current;
        }
        current = current.superview;
        steps++;
    }
    return nil;
}
