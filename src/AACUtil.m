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
