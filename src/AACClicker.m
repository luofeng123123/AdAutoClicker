#import "AACClicker.h"
#import "AACLogger.h"
#import "AACUtil.h"
#import <objc/message.h>
#import <objc/runtime.h>

@implementation AACClicker

+ (BOOL)isTouchSynthAvailable {
    Class synthClass = NSClassFromString(@"TSTouchSynthesizer");
    if (!synthClass) {
        return NO;
    }
    return [synthClass respondsToSelector:NSSelectorFromString(@"sharedSynthesizer")];
}

+ (NSString *)performClickOnView:(UIView *)view
           allowGestureFallback:(BOOL)allowGestureFallback
                       clickMode:(NSString *)clickMode {
    if (!view || ![NSThread isMainThread]) {
        return @"";
    }
    if (!view.window || view.hidden || view.alpha < 0.02) {
        return @"";
    }
    BOOL isControl = [view isKindOfClass:[UIControl class]];
    UIControl *control = isControl ? (UIControl *)view : nil;

    // Real touch first: a synthesized UITouch hit-tests the screen point exactly like a finger, so
    // it works for labels inside buttons, plain views with tap gestures and even controls whose
    // `enabled` flag is off but which the ad SDK still handles. Do not reject non-UIControl views
    // before trying this path.
    NSString *mode = [clickMode lowercaseString] ?: @"";
    BOOL wantsTouchSynth = [mode isEqualToString:@"touchsynth"] || [mode isEqualToString:@"auto"];
    if (wantsTouchSynth && [self isTouchSynthAvailable]) {
        if ([self tapWithTouchSynthOnView:view]) {
            return @"touchsynth";
        }
        AACLogE(@"TouchSynth tap could not be dispatched, falling back to control events");
    }

    // Non-control candidate (e.g. a "跳过" UILabel or a custom skip view without gestures): try the
    // nearest clickable ancestor, but only when that ancestor is button-sized. Never climb to a
    // full-screen swipe container, which would click the ad centre / CTA instead of skipping.
    if (!isControl && !(view.gestureRecognizers.count > 0 && allowGestureFallback)) {
        UIView *ancestor = AACFindClickableAncestor(view);
        if (ancestor && ancestor != view && ancestor.window) {
            CGRect ancestorFrame = [ancestor convertRect:ancestor.bounds toView:ancestor.window];
            CGFloat windowArea = ancestor.window.bounds.size.width * ancestor.window.bounds.size.height;
            CGFloat ancestorArea = ancestorFrame.size.width * ancestorFrame.size.height;
            BOOL buttonSized = (windowArea > 0.0 && ancestorArea > 0.0 && (ancestorArea / windowArea) <= 0.20);
            if (buttonSized && [ancestor isKindOfClass:[UIControl class]]) {
                UIControl *ancestorControl = (UIControl *)ancestor;
                if (ancestorControl.enabled && ancestorControl.userInteractionEnabled) {
                    [ancestorControl sendActionsForControlEvents:UIControlEventTouchDown];
                    [ancestorControl sendActionsForControlEvents:UIControlEventTouchUpInside];
                    AACLogI(@"clicked button-sized ancestor %@ for %@",
                            NSStringFromClass([ancestor class]), NSStringFromClass([view class]));
                    return @"control";
                }
            } else if (buttonSized && allowGestureFallback && [self invokeTapGestureOnView:ancestor]) {
                return @"gesture";
            }
        }
    }

    if (isControl) {
        if (!control.enabled || !control.userInteractionEnabled) {
            return @"";
        }
        // Full down/up sequence is friendlier to SDKs that listen for touch-down tracking than a bare touch-up.
        [control sendActionsForControlEvents:UIControlEventTouchDown];
        [control sendActionsForControlEvents:UIControlEventTouchUpInside];
        return @"control";
    }
    if (!allowGestureFallback) {
        return @"";
    }
    if ([self invokeTapGestureOnView:view]) {
        return @"gesture";
    }
    return @"";
}

#pragma mark - TouchSynth (optional external libTouchSynth.dylib)

/// Tells TouchSynth to ignore our floating-ball window during hit-testing, so a skip button that
/// happens to sit underneath the ball still receives the synthesized tap (instead of opening our menu).
+ (void)excludeOverlayFromSynthesizer:(id)synthesizer {
    SEL setExcluded = NSSelectorFromString(@"setExcludedView:");
    if (![synthesizer respondsToSelector:setExcluded]) {
        return;
    }
    UIWindow *overlayWindow = nil;
    for (UIWindow *window in [UIApplication sharedApplication].windows) {
        if (window.tag == 0x41414301) { // AACOverlay ball window tag
            overlayWindow = window;
            break;
        }
    }
    if (!overlayWindow) {
        return;
    }
    void (*setFunction)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
    setFunction(synthesizer, setExcluded, overlayWindow);
}

/// Calls TSTouchSynthesizer.sharedSynthesizer through the ObjC runtime (screen coordinates).
/// Weakly coupled on purpose: no link-time dependency, never bundled or redistributed with this project.
///
/// Anti-detection details:
/// - a human-like press duration (60-150 ms, randomized) instead of an instantaneous tap;
/// - a small random offset inside the visible part of the control, so repeated clicks are not
///   pixel-identical to the geometric center.
+ (BOOL)tapWithTouchSynthOnView:(UIView *)view {
    Class synthClass = NSClassFromString(@"TSTouchSynthesizer");
    if (!synthClass) {
        return NO;
    }
    SEL sharedSelector = NSSelectorFromString(@"sharedSynthesizer");
    if (![synthClass respondsToSelector:sharedSelector]) {
        return NO;
    }
    id synthesizer = nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    synthesizer = [(id)synthClass performSelector:sharedSelector];
#pragma clang diagnostic pop
    if (!synthesizer) {
        return NO;
    }
    [self excludeOverlayFromSynthesizer:synthesizer];
    SEL tapSelector = NSSelectorFromString(@"tapAtPoint:");
    SEL timedTapSelector = NSSelectorFromString(@"tapAtPoint:duration:completion:");
    BOOL hasTimedTap = [synthesizer respondsToSelector:timedTapSelector];
    if (!hasTimedTap && ![synthesizer respondsToSelector:tapSelector]) {
        return NO;
    }

    UIWindow *window = view.window;
    if (!window) {
        return NO;
    }

    // Pick a point inside the part of the control that is actually visible on screen.
    CGRect visibleInView = [view convertRect:window.bounds fromView:window];
    CGRect safeRect = CGRectIntersection(view.bounds, visibleInView);
    if (CGRectIsEmpty(safeRect) || CGRectIsNull(safeRect)) {
        safeRect = view.bounds;
    }
    CGFloat safeWidth = CGRectGetWidth(safeRect);
    CGFloat safeHeight = CGRectGetHeight(safeRect);
    CGFloat padX = MIN(4.0, safeWidth * 0.2);
    CGFloat padY = MIN(4.0, safeHeight * 0.2);
    CGFloat jitterX = ((CGFloat)arc4random_uniform(2001) / 1000.0 - 1.0) * MAX(0.0, safeWidth * 0.18);
    CGFloat jitterY = ((CGFloat)arc4random_uniform(2001) / 1000.0 - 1.0) * MAX(0.0, safeHeight * 0.18);
    CGPoint pointInView = CGPointMake(CGRectGetMidX(safeRect) + jitterX,
                                      CGRectGetMidY(safeRect) + jitterY);
    pointInView.x = MIN(MAX(pointInView.x, CGRectGetMinX(safeRect) + padX), CGRectGetMaxX(safeRect) - padX);
    pointInView.y = MIN(MAX(pointInView.y, CGRectGetMinY(safeRect) + padY), CGRectGetMaxY(safeRect) - padY);
    if (safeWidth <= 0.0 || safeHeight <= 0.0) {
        pointInView = CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds));
    }

    CGPoint windowPoint = [view convertPoint:pointInView toView:window];
    CGPoint screenPoint = windowPoint;
    if (@available(iOS 13.0, *)) {
        screenPoint = [window convertPoint:windowPoint toCoordinateSpace:[UIScreen mainScreen].coordinateSpace];
    }

    // Randomized press duration: 0.06s - 0.15s, typical of a human thumb tap.
    NSTimeInterval duration = 0.06 + (NSTimeInterval)arc4random_uniform(91) / 1000.0;

    // TouchSynth runs the gesture asynchronously on the main queue; log the outcome so a blocked
    // point (nothing under it / gesture cancelled) is visible in the log instead of looking like a click.
    CGPoint logPoint = screenPoint;
    void (^completion)(BOOL) = ^(BOOL finished) {
        if (finished) {
            AACLogD(@"TouchSynth tap finished at (%.1f, %.1f)", logPoint.x, logPoint.y);
        } else {
            AACLogE(@"TouchSynth tap did not finish (cancelled or no hit view) at (%.1f, %.1f)",
                    logPoint.x, logPoint.y);
        }
    };

    @try {
        if (hasTimedTap) {
            void (*tapFunction)(id, SEL, CGPoint, NSTimeInterval, id) =
                (void (*)(id, SEL, CGPoint, NSTimeInterval, id))objc_msgSend;
            tapFunction(synthesizer, timedTapSelector, screenPoint, duration, [completion copy]);
        } else {
            void (*tapFunction)(id, SEL, CGPoint) = (void (*)(id, SEL, CGPoint))objc_msgSend;
            tapFunction(synthesizer, tapSelector, screenPoint);
        }
    } @catch (NSException *exception) {
        AACLogE(@"TouchSynth tap exception: %@", exception.reason);
        return NO;
    }
    AACLogI(@"TouchSynth tap dispatched at screen (%.1f, %.1f) duration=%.3fs on %@",
            screenPoint.x, screenPoint.y, duration, NSStringFromClass([view class]));
    return YES;
}

/// Logs whether TouchSynth's private UIKit hooks exist on this iOS build (diagnostics only).
+ (void)logTouchSynthDiagnostics {
    Class synthClass = NSClassFromString(@"TSTouchSynthesizer");
    if (!synthClass) {
        return;
    }
    SEL diagSelector = NSSelectorFromString(@"runtimeDiagnostics");
    if (![synthClass respondsToSelector:diagSelector]) {
        return;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id result = [(id)synthClass performSelector:diagSelector];
#pragma clang diagnostic pop
    if ([result isKindOfClass:[NSDictionary class]]) {
        AACLogI(@"TouchSynth diagnostics: %@", result);
    }
}

#pragma mark - Gesture fallback (private mechanism, disabled by default)

/// Optional private-mechanism fallback for plain UIViews that close ads through a tap gesture.
/// Disabled by default via config.enableGestureFallback.
+ (BOOL)invokeTapGestureOnView:(UIView *)view {
    NSArray<UIGestureRecognizer *> *gestures = view.gestureRecognizers;
    if (gestures.count == 0) {
        return NO;
    }
    BOOL invoked = NO;
    for (UIGestureRecognizer *recognizer in gestures) {
        if (![recognizer isKindOfClass:[UITapGestureRecognizer class]] || !recognizer.enabled) {
            continue;
        }
        NSArray *targets = nil;
        @try {
            targets = [recognizer valueForKey:@"_targets"];
        } @catch (NSException *exception) {
            targets = nil;
        }
        if (![targets isKindOfClass:[NSArray class]]) {
            continue;
        }
        for (id targetEntry in targets) {
            id target = nil;
            id actionValue = nil;
            @try {
                target = [targetEntry valueForKey:@"_target"];
                actionValue = [targetEntry valueForKey:@"_action"];
            } @catch (NSException *exception) {
                continue;
            }
            if (!target) {
                continue;
            }
            SEL selector = NULL;
            if ([actionValue isKindOfClass:[NSString class]]) {
                selector = NSSelectorFromString((NSString *)actionValue);
            } else if ([actionValue isKindOfClass:[NSValue class]]) {
                selector = (SEL)[(NSValue *)actionValue pointerValue];
            }
            if (!selector || ![target respondsToSelector:selector]) {
                continue;
            }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
            @try {
                [target performSelector:selector withObject:recognizer];
                invoked = YES;
            } @catch (NSException *exception) {
                // Keep last "invoked" state; a throwing target means it did not work.
            }
#pragma clang diagnostic pop
        }
    }
    return invoked;
}

@end
