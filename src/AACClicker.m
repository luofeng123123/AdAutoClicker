#import "AACClicker.h"

@implementation AACClicker

+ (BOOL)clickView:(UIView *)view allowGestureFallback:(BOOL)allowGestureFallback {
    if (!view || ![NSThread isMainThread]) {
        return NO;
    }
    if ([view isKindOfClass:[UIControl class]]) {
        UIControl *control = (UIControl *)view;
        if (!control.enabled || !control.userInteractionEnabled || control.hidden || control.alpha < 0.02 || control.window == nil) {
            return NO;
        }
        [control sendActionsForControlEvents:UIControlEventTouchUpInside];
        return YES;
    }
    if (!allowGestureFallback) {
        return NO;
    }
    return [self invokeTapGestureOnView:view];
}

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
