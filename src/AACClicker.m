#import "AACClicker.h"
#import "AACLogger.h"
#import "AACUtil.h"
#import "AACRealTouch.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>

@implementation AACClicker

+ (BOOL)isTouchSynthAvailable {
    // v0.3.0: real-touch synthesis is built into this dylib (AACRealTouch); libTouchSynth.dylib
    // is no longer required or called.
    return [AACRealTouch isAvailable];
}

+ (void)enableTouchSynthVerboseLogging {
    static BOOL logged = NO;
    if (logged) {
        return;
    }
    logged = YES;
    if ([self isTouchSynthAvailable]) {
        AACLogI(@"Built-in real touch enabled (v0.3.0); libTouchSynth.dylib is not required");
    } else {
        AACLogE(@"Built-in real touch unavailable on this iOS build; falling back to UIControl events");
    }
}

+ (NSString *)performClickOnView:(UIView *)view
           allowGestureFallback:(BOOL)allowGestureFallback
                       clickMode:(NSString *)clickMode {
    return [self performClickOnView:view
                      strategyStep:AACClickStrategyTouchSynth
              allowGestureFallback:allowGestureFallback
                         clickMode:clickMode];
}

+ (NSString *)performClickOnView:(UIView *)view
                    strategyStep:(NSInteger)step
            allowGestureFallback:(BOOL)allowGestureFallback
                       clickMode:(NSString *)clickMode {
    if (!view || ![NSThread isMainThread]) {
        return @"";
    }
    if (!view.window || view.hidden || view.alpha < 0.02) {
        return @"";
    }
    NSString *mode = [clickMode lowercaseString] ?: @"";
    BOOL wantsTouchSynth = [mode isEqualToString:@"touchsynth"] || [mode isEqualToString:@"auto"];

    if (step <= AACClickStrategyTouchSynthRetap) {
        if (wantsTouchSynth && [self isTouchSynthAvailable]) {
            NSInteger variant = (step == AACClickStrategyTouchSynthRetap) ? 1 : 0;
            if ([self tapWithTouchSynthOnView:view variant:variant]) {
                return variant == 0 ? @"realtouch" : @"realtouch-retap";
            }
            AACLogE(@"RealTouch tap could not be dispatched at strategy step %ld", (long)step);
            return @"";
        }
        if (step == AACClickStrategyTouchSynthRetap) {
            return @"";
        }
        return [self legacyControlClickOnView:view allowGestureFallback:allowGestureFallback];
    }
    if (step == AACClickStrategyResponseChain) {
        return [self invokeResponseChainAtView:view];
    }
    if (step == AACClickStrategyGestureFeed) {
        return [self feedSyntheticTouchToGesturesAtView:view];
    }
    if (step == AACClickStrategyDirectTouch) {
        return [self deliverDirectTouchAtView:view];
    }
    return [self invokeSemanticCloseFromView:view];
}

/// Original control-event path: used when built-in real touch is unavailable (clickMode=auto) or
/// clickMode=control. Non-UIControl candidates climb to a button-sized clickable ancestor only.
+ (NSString *)legacyControlClickOnView:(UIView *)view allowGestureFallback:(BOOL)allowGestureFallback {
    BOOL isControl = [view isKindOfClass:[UIControl class]];
    UIControl *control = isControl ? (UIControl *)view : nil;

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

#pragma mark - Strategy 2: direct response-chain invocation

/// Hit-tests the target's centre, then walks from the hit view up the superview chain:
/// enabled UIControl -> TouchDown/TouchUpInside events; enabled UITapGestureRecognizer ->
/// directly fires its target/action entries. Used only after synthetic touches failed.
+ (NSString *)invokeResponseChainAtView:(UIView *)view {
    UIWindow *window = view.window;
    if (!window) {
        return @"";
    }
    CGPoint centerInWindow = [view convertPoint:CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds))
                                         toView:window];
    UIView *hit = nil;
    if (CGRectContainsPoint(window.bounds, centerInWindow)) {
        hit = [window hitTest:centerInWindow withEvent:nil];
    }
    UIView *start = hit ?: view;
    NSMutableArray<NSString *> *chainInfo = [NSMutableArray array];
    UIView *probe = start;
    NSInteger probeSteps = 0;
    while (probe && probeSteps < 16) {
        [chainInfo addObject:[NSString stringWithFormat:@"%@(g=%lu,c=%d)",
                              NSStringFromClass([probe class]),
                              (unsigned long)probe.gestureRecognizers.count,
                              [probe isKindOfClass:[UIControl class]] ? 1 : 0]];
        probe = probe.superview;
        probeSteps++;
    }
    AACLogI(@"response chain: hit=%@ target=%@ chain=%@",
            NSStringFromClass([start class]), NSStringFromClass([view class]),
            [chainInfo componentsJoinedByString:@"<-"]);

    UIView *cursor = start;
    NSInteger steps = 0;
    while (cursor && steps < 16) {
        if (![cursor isKindOfClass:[UIWindow class]] && !cursor.hidden && cursor.alpha > 0.02) {
            if ([cursor isKindOfClass:[UIControl class]]) {
                UIControl *control = (UIControl *)cursor;
                if (control.enabled && control.userInteractionEnabled) {
                    [control sendActionsForControlEvents:UIControlEventTouchDown];
                    [control sendActionsForControlEvents:UIControlEventTouchUpInside];
                    AACLogI(@"response chain: sent UIControl down/up to %@", NSStringFromClass([control class]));
                    return @"control-chain";
                }
            }
            if (cursor.gestureRecognizers.count > 0 && cursor.userInteractionEnabled) {
                if ([self invokeTapGestureOnView:cursor]) {
                    AACLogI(@"response chain: invoked tap gesture on %@", NSStringFromClass([cursor class]));
                    return @"gesture-chain";
                }
            }
        }
        cursor = cursor.superview;
        steps++;
    }
    AACLogD(@"response chain: no enabled UIControl or tap gesture found from %@",
            NSStringFromClass([start class]));
    return @"";
}

#pragma mark - Strategy 3/4: own synthesized touch (gesture feed + direct delivery)

static BOOL AACSetTouchObject(UITouch *touch, NSString *kvcKey, const char *ivarName, id value) {
    if (!touch || !value) {
        return NO;
    }
    @try {
        [touch setValue:value forKey:kvcKey];
        return YES;
    } @catch (__unused NSException *exception) {
    }
    Ivar ivar = class_getInstanceVariable([UITouch class], ivarName);
    if (ivar) {
        const char *type = ivar_getTypeEncoding(ivar);
        if (type && type[0] == '@') {
            object_setIvar(touch, ivar, value);
            return YES;
        }
    }
    return NO;
}

static BOOL AACSetTouchPoint(UITouch *touch, NSString *kvcKey, const char *ivarName, CGPoint point) {
    if (!touch) {
        return NO;
    }
    @try {
        [touch setValue:[NSValue valueWithCGPoint:point] forKey:kvcKey];
        return YES;
    } @catch (__unused NSException *exception) {
    }
    Ivar ivar = class_getInstanceVariable([UITouch class], ivarName);
    if (ivar) {
        const char *type = ivar_getTypeEncoding(ivar);
        if (type && strcmp(type, @encode(CGPoint)) == 0) {
            *((CGPoint *)((char *)(__bridge void *)touch + ivar_getOffset(ivar))) = point;
            return YES;
        }
    }
    return NO;
}

static BOOL AACSetTouchDouble(UITouch *touch, NSString *kvcKey, const char *ivarName, double value) {
    if (!touch) {
        return NO;
    }
    @try {
        [touch setValue:@(value) forKey:kvcKey];
        return YES;
    } @catch (__unused NSException *exception) {
    }
    Ivar ivar = class_getInstanceVariable([UITouch class], ivarName);
    if (!ivar) {
        return NO;
    }
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type) {
        return NO;
    }
    char *base = (char *)(__bridge void *)touch + ivar_getOffset(ivar);
    if (type[0] == 'd') {
        *((double *)base) = value;
        return YES;
    }
    if (type[0] == 'f') {
        *((float *)base) = (float)value;
        return YES;
    }
    return NO;
}

static BOOL AACSetTouchInteger(UITouch *touch, NSString *kvcKey, const char *ivarName, NSInteger value) {
    if (!touch) {
        return NO;
    }
    @try {
        [touch setValue:@(value) forKey:kvcKey];
        return YES;
    } @catch (__unused NSException *exception) {
    }
    Ivar ivar = class_getInstanceVariable([UITouch class], ivarName);
    if (!ivar) {
        return NO;
    }
    const char *type = ivar_getTypeEncoding(ivar);
    if (!type) {
        return NO;
    }
    char *base = (char *)(__bridge void *)touch + ivar_getOffset(ivar);
    switch (type[0]) {
        case 'i':
        case 'I':
            *((int32_t *)base) = (int32_t)value;
            return YES;
        case 'q':
        case 'Q':
            *((int64_t *)base) = (int64_t)value;
            return YES;
        case 's':
        case 'S':
            *((int16_t *)base) = (int16_t)value;
            return YES;
        case 'c':
        case 'C':
            *((int8_t *)base) = (int8_t)value;
            return YES;
        default:
            return NO;
    }
}

/// Builds a UITouch like TouchSynth does, but fails soft: each field is set through KVC when a
/// setter exists and through the runtime ivar otherwise, so one missing ivar does not abort the tap.
static UITouch *AACCreateTouch(UIWindow *window, UIView *view, CGPoint windowPoint) {
    if (!window) {
        return nil;
    }
    UITouch *touch = [[UITouch alloc] init];
    if (!touch) {
        return nil;
    }
    BOOL windowSet = AACSetTouchObject(touch, @"window", "_window", window);
    BOOL viewSet = AACSetTouchObject(touch, @"view", "_view", view);
    if (!viewSet && view) {
        // Some iOS builds keep the hit view in a differently named ivar.
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList([UITouch class], &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *name = ivar_getName(ivars[i]);
            if (!name) {
                continue;
            }
            if (strstr(name, "view") || strstr(name, "responder")) {
                const char *type = ivar_getTypeEncoding(ivars[i]);
                if (type && type[0] == '@') {
                    object_setIvar(touch, ivars[i], view);
                    viewSet = YES;
                    AACLogD(@"own touch: view stored via ivar %s", name);
                    break;
                }
            }
        }
        if (ivars) {
            free(ivars);
        }
    }
    BOOL locationSet = AACSetTouchPoint(touch, @"locationInWindow", "_locationInWindow", windowPoint);
    AACSetTouchPoint(touch, @"previousLocationInWindow", "_previousLocationInWindow", windowPoint);
    AACSetTouchInteger(touch, @"phase", "_phase", (NSInteger)UITouchPhaseBegan);
    AACSetTouchInteger(touch, @"tapCount", "_tapCount", 1);
    AACSetTouchInteger(touch, @"touchIdentifier", "_touchIdentifier",
                       1 + (NSInteger)arc4random_uniform(100000));
    AACSetTouchDouble(touch, @"timestamp", "_timestamp", CACurrentMediaTime());
    AACLogD(@"own touch: window=%d view=%d location=%d",
            windowSet ? 1 : 0, viewSet ? 1 : 0, locationSet ? 1 : 0);
    return touch;
}

static id AACCreateTouchesEvent(NSSet *touches) {
    Class eventClass = NSClassFromString(@"UITouchesEvent");
    if (!eventClass) {
        return nil;
    }
    id event = [[eventClass alloc] init];
    SEL initSelector = NSSelectorFromString(@"_initWithEvent:touches:");
    if ([event respondsToSelector:initSelector]) {
        @try {
            id initialized = ((id (*)(id, SEL, id, id))objc_msgSend)(event, initSelector, nil, touches);
            if (initialized) {
                return initialized;
            }
            return event;
        } @catch (__unused NSException *exception) {
        }
    }
    @try {
        [event setValue:touches forKey:@"touches"];
    } @catch (__unused NSException *exception) {
    }
    return event;
}

static NSArray<NSString *> *AACGestureTargetDescriptions(UIGestureRecognizer *recognizer) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    id targets = nil;
    @try {
        targets = [recognizer valueForKey:@"_targets"];
    } @catch (__unused NSException *exception) {
        targets = nil;
    }
    NSArray *targetList = nil;
    if ([targets isKindOfClass:[NSArray class]]) {
        targetList = (NSArray *)targets;
    } else if ([targets isKindOfClass:[NSSet class]]) {
        targetList = [(NSSet *)targets allObjects];
    }
    if (targetList.count == 0) {
        return out;
    }
    for (id entry in targetList) {
        id target = nil;
        id action = nil;
        @try {
            target = [entry valueForKey:@"_target"];
            if (!target) {
                target = [entry valueForKey:@"target"];
            }
            action = [entry valueForKey:@"_action"];
            if (!action) {
                action = [entry valueForKey:@"action"];
            }
        } @catch (__unused NSException *exception) {
            continue;
        }
        NSString *selectorName = @"?";
        if ([action isKindOfClass:[NSString class]]) {
            selectorName = (NSString *)action;
        } else if ([action isKindOfClass:[NSValue class]]) {
            SEL selector = (SEL)[(NSValue *)action pointerValue];
            if (selector) {
                selectorName = NSStringFromSelector(selector);
            }
        }
        [out addObject:[NSString stringWithFormat:@"%@.%@",
                        target ? NSStringFromClass([target class]) : @"nil", selectorName]];
    }
    return out;
}

static void AACCollectChainGesturesUpTo(UIView *start,
                                        NSMutableArray<UIGestureRecognizer *> *gestures,
                                        NSMutableArray<UIView *> *owners,
                                        NSInteger maxSteps) {
    UIView *cursor = start;
    NSInteger steps = 0;
    while (cursor && steps < maxSteps) {
        if (![cursor isKindOfClass:[UIWindow class]] && cursor.userInteractionEnabled) {
            for (UIGestureRecognizer *gesture in cursor.gestureRecognizers) {
                if (gesture.view != cursor) {
                    continue;
                }
                NSString *name = NSStringFromClass([gesture class]) ?: @"";
                // Only skip UIKit's own private recognizers; ad-SDK/RN recognizers may well have
                // "SystemGesture" in their class name (e.g. GDT's GDTSystemGestureRecognizer).
                if ([name hasPrefix:@"_UI"]) {
                    continue;
                }
                [gestures addObject:gesture];
                [owners addObject:cursor];
            }
        }
        cursor = cursor.superview;
        steps++;
    }
}

static void AACCollectChainGestures(UIView *start,
                                    NSMutableArray<UIGestureRecognizer *> *gestures,
                                    NSMutableArray<UIView *> *owners) {
    AACCollectChainGesturesUpTo(start, gestures, owners, 16);
}

static UIView *AACHitViewAtWindowPoint(UIWindow *window, CGPoint pointInWindow) {
    if (!window || ![NSThread isMainThread]) {
        return nil;
    }
    if (!CGRectContainsPoint(window.bounds, pointInWindow)) {
        return nil;
    }
    UIView *hit = [window hitTest:pointInWindow withEvent:nil];
    if (!hit || hit == window) {
        return nil;
    }
    return hit;
}

/// UIKit's stock recognizer families. Anything else on the chain is an app/SDK custom recognizer
/// (e.g. GDTSystemGestureRecognizer) whose behaviour a real-touch tap does not reliably trigger.
static BOOL AACIsBuiltinGestureFamily(UIGestureRecognizer *gesture) {
    return [gesture isKindOfClass:[UITapGestureRecognizer class]] ||
           [gesture isKindOfClass:[UIPanGestureRecognizer class]] ||
           [gesture isKindOfClass:[UIPinchGestureRecognizer class]] ||
           [gesture isKindOfClass:[UIRotationGestureRecognizer class]] ||
           [gesture isKindOfClass:[UISwipeGestureRecognizer class]] ||
           [gesture isKindOfClass:[UILongPressGestureRecognizer class]];
}

static UIView *AACHitViewAtCenter(UIView *view) {
    UIWindow *window = view.window;
    if (!window) {
        return view;
    }
    CGPoint centerInWindow = [view convertPoint:CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds))
                                         toView:window];
    if (!CGRectContainsPoint(window.bounds, centerInWindow)) {
        return view;
    }
    return [window hitTest:centerInWindow withEvent:nil] ?: view;
}

+ (BOOL)targetChainHasEnabledControl:(UIView *)view {
    if (!view) {
        return NO;
    }
    UIView *cursor = AACHitViewAtCenter(view);
    NSInteger steps = 0;
    while (cursor && steps < 16) {
        if (![cursor isKindOfClass:[UIWindow class]] && cursor.userInteractionEnabled &&
            [cursor isKindOfClass:[UIControl class]] && ((UIControl *)cursor).enabled) {
            return YES;
        }
        cursor = cursor.superview;
        steps++;
    }
    return NO;
}

+ (BOOL)preferGestureFeedAtView:(UIView *)view {
    if (!view || ![NSThread isMainThread]) {
        return NO;
    }
    if ([self targetChainHasEnabledControl:view]) {
        return NO;
    }
    UIView *hit = AACHitViewAtCenter(view);
    NSMutableArray<UIGestureRecognizer *> *gestures = [NSMutableArray array];
    NSMutableArray<UIView *> *owners = [NSMutableArray array];
    AACCollectChainGestures(hit, gestures, owners);
    for (UIGestureRecognizer *gesture in gestures) {
        if (AACIsBuiltinGestureFamily(gesture)) {
            // Standard recognizers (tap/pan/...) react to a normal real-touch tap, except a tap
            // recognizer with no target/action that only overrides its own state machine.
            if ([gesture isKindOfClass:[UITapGestureRecognizer class]] &&
                AACGestureTargetDescriptions(gesture).count == 0) {
                return YES;
            }
            continue;
        }
        return YES;
    }
    return NO;
}

/// Feeds a synthesized touch into the non-system gesture recognizers on the hit view's ancestor
/// chain, letting each recognizer run its own state machine so location-based handlers (e.g. a
/// root-view tap that distinguishes the skip rect from the ad body) receive a real location.
+ (NSString *)feedSyntheticTouchToGesturesAtView:(UIView *)view {
    UIWindow *window = view.window;
    if (!window || ![NSThread isMainThread]) {
        return @"";
    }
    CGPoint centerInWindow = [view convertPoint:CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds))
                                         toView:window];
    UIView *hit = CGRectContainsPoint(window.bounds, centerInWindow)
                      ? [window hitTest:centerInWindow withEvent:nil]
                      : nil;
    UIView *hitView = hit ?: view;

    NSMutableArray<UIGestureRecognizer *> *gestures = [NSMutableArray array];
    NSMutableArray<UIView *> *owners = [NSMutableArray array];
    AACCollectChainGestures(hitView, gestures, owners);
    if (gestures.count == 0) {
        AACLogD(@"gesture feed: no non-system recognizer on chain from %@",
                NSStringFromClass([hitView class]));
        return @"";
    }
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    for (NSUInteger i = 0; i < gestures.count; i++) {
        UIGestureRecognizer *gesture = gestures[i];
        [details addObject:[NSString stringWithFormat:@"%@@%@(enabled=%d,state=%ld,targets=%@)",
                            NSStringFromClass([gesture class]),
                            NSStringFromClass([owners[i] class]),
                            gesture.enabled ? 1 : 0,
                            (long)gesture.state,
                            [AACGestureTargetDescriptions(gesture) componentsJoinedByString:@","]]];
    }
    AACLogI(@"gesture feed: hit=%@ recognizers=%@",
            NSStringFromClass([hitView class]), [details componentsJoinedByString:@" | "]);

    UITouch *touch = AACCreateTouch(window, hitView, centerInWindow);
    if (!touch) {
        return @"";
    }
    id event = AACCreateTouchesEvent([NSSet setWithObject:touch]);
    if (!event) {
        AACLogE(@"gesture feed: could not create UITouchesEvent");
        return @"";
    }

    SEL beganSelector = NSSelectorFromString(@"touchesBegan:withEvent:");
    SEL endedSelector = NSSelectorFromString(@"touchesEnded:withEvent:");
    BOOL fedAny = NO;
    for (UIGestureRecognizer *gesture in gestures) {
        BOOL wasEnabled = gesture.enabled;
        if (![gesture respondsToSelector:beganSelector] || ![gesture respondsToSelector:endedSelector]) {
            AACLogD(@"gesture feed: %@ has no touchesBegan:/touchesEnded:, invoking targets directly",
                    NSStringFromClass([gesture class]));
            if ([self invokeGestureRecognizerTargets:gesture]) {
                fedAny = YES;
            }
            continue;
        }
        if (!wasEnabled) {
            // Some SDKs keep the skip recognizer disabled until the countdown ends; enable it for
            // the feed and leave it enabled so deferred recognition still fires.
            gesture.enabled = YES;
        }
        BOOL fed = NO;
        AACSetTouchInteger(touch, @"phase", "_phase", (NSInteger)UITouchPhaseBegan);
        AACSetTouchPoint(touch, @"locationInWindow", "_locationInWindow", centerInWindow);
        AACSetTouchDouble(touch, @"timestamp", "_timestamp", CACurrentMediaTime());
        @try {
            ((void (*)(id, SEL, id, id))objc_msgSend)(gesture, beganSelector,
                                                      [NSSet setWithObject:touch], (UIEvent *)event);
            AACSetTouchInteger(touch, @"phase", "_phase", (NSInteger)UITouchPhaseEnded);
            AACSetTouchPoint(touch, @"previousLocationInWindow", "_previousLocationInWindow", centerInWindow);
            AACSetTouchDouble(touch, @"timestamp", "_timestamp", CACurrentMediaTime() + 0.09);
            ((void (*)(id, SEL, id, id))objc_msgSend)(gesture, endedSelector,
                                                      [NSSet setWithObject:touch], (UIEvent *)event);
            fed = YES;
        } @catch (NSException *exception) {
            AACLogE(@"gesture feed: %@ threw %@", NSStringFromClass([gesture class]), exception.reason);
        }
        if (fed) {
            fedAny = YES;
            AACLogI(@"gesture feed: fed %@ on %@ enabled=%d state->%ld",
                    NSStringFromClass([gesture class]),
                    NSStringFromClass([gesture.view class]),
                    wasEnabled ? 1 : 0, (long)gesture.state);
            if (gesture.state == UIGestureRecognizerStatePossible) {
                // The fake touch did not move the recognizer; fire its actions as a fallback.
                if ([self invokeGestureRecognizerTargets:gesture]) {
                    AACLogD(@"gesture feed: targets invoked directly for %@",
                            NSStringFromClass([gesture class]));
                }
            }
        }
    }
    return fedAny ? @"gesture-feed" : @"";
}

+ (BOOL)preferGestureFeedAtWindowPoint:(CGPoint)pointInWindow inWindow:(UIWindow *)window {
    if (![NSThread isMainThread]) {
        return NO;
    }
    UIView *hit = AACHitViewAtWindowPoint(window, pointInWindow);
    if (!hit) {
        return NO;
    }
    // An enabled UIControl on the ancestor chain: the regular real-touch path handles it.
    UIView *cursor = hit;
    NSInteger steps = 0;
    while (cursor && steps < 16) {
        if (![cursor isKindOfClass:[UIWindow class]] && cursor.userInteractionEnabled &&
            [cursor isKindOfClass:[UIControl class]] && ((UIControl *)cursor).enabled) {
            return NO;
        }
        cursor = cursor.superview;
        steps++;
    }
    NSMutableArray<UIGestureRecognizer *> *gestures = [NSMutableArray array];
    NSMutableArray<UIView *> *owners = [NSMutableArray array];
    // Deep walk (24 levels): RN wraps text deeply inside RCTView stacks before the root view that
    // owns RCTTouchHandler / RCTSurfaceTouchHandler.
    AACCollectChainGesturesUpTo(hit, gestures, owners, 24);
    for (UIGestureRecognizer *gesture in gestures) {
        if (AACIsBuiltinGestureFamily(gesture)) {
            if ([gesture isKindOfClass:[UITapGestureRecognizer class]] &&
                AACGestureTargetDescriptions(gesture).count == 0) {
                return YES;
            }
            continue;
        }
        return YES;
    }
    return NO;
}

+ (BOOL)feedSyntheticTapToGesturesAtWindowPoint:(CGPoint)pointInWindow inWindow:(UIWindow *)window {
    if (![NSThread isMainThread] || !window) {
        return NO;
    }
    UIView *hitView = AACHitViewAtWindowPoint(window, pointInWindow);
    if (!hitView) {
        return NO;
    }
    NSMutableArray<UIGestureRecognizer *> *gestures = [NSMutableArray array];
    NSMutableArray<UIView *> *owners = [NSMutableArray array];
    AACCollectChainGesturesUpTo(hitView, gestures, owners, 24);
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    for (NSUInteger i = 0; i < gestures.count; i++) {
        UIGestureRecognizer *gesture = gestures[i];
        [details addObject:[NSString stringWithFormat:@"%@@%@(enabled=%d,state=%ld,targets=%@)",
                            NSStringFromClass([gesture class]),
                            NSStringFromClass([owners[i] class]),
                            gesture.enabled ? 1 : 0,
                            (long)gesture.state,
                            [AACGestureTargetDescriptions(gesture) componentsJoinedByString:@","]]];
    }
    AACLogI(@"coord tap gesture feed: hit=%@ recognizers=%@",
            NSStringFromClass([hitView class]), [details componentsJoinedByString:@" | "]);
    if (gestures.count == 0) {
        return NO;
    }
    UITouch *touch = AACCreateTouch(window, hitView, pointInWindow);
    if (!touch) {
        AACLogE(@"coord tap gesture feed: could not build UITouch");
        return NO;
    }
    id event = AACCreateTouchesEvent([NSSet setWithObject:touch]);
    if (!event) {
        AACLogE(@"coord tap gesture feed: could not create UITouchesEvent");
        return NO;
    }
    SEL beganSelector = NSSelectorFromString(@"touchesBegan:withEvent:");
    SEL endedSelector = NSSelectorFromString(@"touchesEnded:withEvent:");
    BOOL fedAny = NO;
    for (UIGestureRecognizer *gesture in gestures) {
        BOOL wasEnabled = gesture.enabled;
        if (![gesture respondsToSelector:beganSelector] || ![gesture respondsToSelector:endedSelector]) {
            AACLogD(@"coord tap gesture feed: %@ has no touchesBegan:/touchesEnded:, invoking targets directly",
                    NSStringFromClass([gesture class]));
            if ([self invokeGestureRecognizerTargets:gesture]) {
                fedAny = YES;
            }
            continue;
        }
        if (!wasEnabled) {
            gesture.enabled = YES;
        }
        BOOL fed = NO;
        AACSetTouchInteger(touch, @"phase", "_phase", (NSInteger)UITouchPhaseBegan);
        AACSetTouchPoint(touch, @"locationInWindow", "_locationInWindow", pointInWindow);
        AACSetTouchDouble(touch, @"timestamp", "_timestamp", CACurrentMediaTime());
        @try {
            ((void (*)(id, SEL, id, id))objc_msgSend)(gesture, beganSelector,
                                                      [NSSet setWithObject:touch], (UIEvent *)event);
            AACSetTouchInteger(touch, @"phase", "_phase", (NSInteger)UITouchPhaseEnded);
            AACSetTouchPoint(touch, @"previousLocationInWindow", "_previousLocationInWindow", pointInWindow);
            AACSetTouchDouble(touch, @"timestamp", "_timestamp", CACurrentMediaTime() + 0.09);
            ((void (*)(id, SEL, id, id))objc_msgSend)(gesture, endedSelector,
                                                      [NSSet setWithObject:touch], (UIEvent *)event);
            fed = YES;
        } @catch (NSException *exception) {
            AACLogE(@"coord tap gesture feed: %@ threw %@", NSStringFromClass([gesture class]), exception.reason);
        }
        if (fed) {
            fedAny = YES;
            AACLogI(@"coord tap gesture feed: fed %@ on %@ enabled=%d state->%ld",
                    NSStringFromClass([gesture class]),
                    NSStringFromClass([gesture.view class]),
                    wasEnabled ? 1 : 0, (long)gesture.state);
            if (gesture.state == UIGestureRecognizerStatePossible) {
                // The fake touch did not move the recognizer; fire its actions as a fallback.
                if ([self invokeGestureRecognizerTargets:gesture]) {
                    AACLogD(@"coord tap gesture feed: targets invoked directly for %@",
                            NSStringFromClass([gesture class]));
                }
            }
        }
    }
    return fedAny;
}

/// Synthesizes a touch and calls touchesBegan:/touchesEnded: on the hit view, exactly like UIKit
/// would deliver a finger tap to that view (default UIResponder forwarding carries it up to any
/// ancestor that overrides the touch methods).
+ (NSString *)deliverDirectTouchAtView:(UIView *)view {
    UIWindow *window = view.window;
    if (!window || ![NSThread isMainThread]) {
        return @"";
    }
    CGPoint centerInWindow = [view convertPoint:CGPointMake(CGRectGetMidX(view.bounds), CGRectGetMidY(view.bounds))
                                         toView:window];
    UIView *hit = CGRectContainsPoint(window.bounds, centerInWindow)
                      ? [window hitTest:centerInWindow withEvent:nil]
                      : nil;
    UIView *target = hit ?: view;
    UITouch *touch = AACCreateTouch(window, target, centerInWindow);
    if (!touch) {
        return @"";
    }
    id event = AACCreateTouchesEvent([NSSet setWithObject:touch]);
    if (!event) {
        AACLogE(@"direct touch: could not create UITouchesEvent");
        return @"";
    }
    BOOL began = NO;
    BOOL ended = NO;
    @try {
        if ([target respondsToSelector:@selector(touchesBegan:withEvent:)]) {
            [target touchesBegan:[NSSet setWithObject:touch] withEvent:(UIEvent *)event];
            began = YES;
        }
    } @catch (NSException *exception) {
        AACLogE(@"direct touch: touchesBegan on %@ threw %@",
                NSStringFromClass([target class]), exception.reason);
    }
    AACSetTouchInteger(touch, @"phase", "_phase", (NSInteger)UITouchPhaseEnded);
    AACSetTouchPoint(touch, @"previousLocationInWindow", "_previousLocationInWindow", centerInWindow);
    AACSetTouchDouble(touch, @"timestamp", "_timestamp", CACurrentMediaTime() + 0.09);
    @try {
        if ([target respondsToSelector:@selector(touchesEnded:withEvent:)]) {
            [target touchesEnded:[NSSet setWithObject:touch] withEvent:(UIEvent *)event];
            ended = YES;
        }
    } @catch (NSException *exception) {
        AACLogE(@"direct touch: touchesEnded on %@ threw %@",
                NSStringFromClass([target class]), exception.reason);
    }
    AACLogI(@"direct touch: target=%@(hit=%@) point=(%.1f, %.1f) began=%d ended=%d",
            NSStringFromClass([target class]), hit ? NSStringFromClass([hit class]) : @"nil",
            centerInWindow.x, centerInWindow.y, began ? 1 : 0, ended ? 1 : 0);
    return (began || ended) ? @"direct-touch" : @"";
}

#pragma mark - Strategy 5: semantic skip/close on ad-SDK objects

static BOOL AACClassLooksLikeAdSDK(Class cls) {
    static NSArray<NSString *> *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @[ @"gdt", @"csj", @"buad", @"pangle", @"ksad", @"kuaishou", @"mintegral", @"mtg",
                  @"applovin", @"unityads", @"vungle", @"sigmob", @"baidu", @"mobads", @"admob",
                  @"splash", @"advert", @"admanager", @"adview", @"adcontroller", @"adsdk" ];
    });
    NSString *name = [NSStringFromClass(cls) lowercaseString] ?: @"";
    for (NSString *key in keys) {
        if ([name containsString:key]) {
            return YES;
        }
    }
    return NO;
}

static NSInteger AACSemanticSelectorPriority(NSString *selectorName) {
    if (selectorName.length == 0 || [selectorName containsString:@":"]) {
        return -1; // zero-argument methods only
    }
    NSString *lower = selectorName.lowercaseString;
    NSInteger priority = -1;
    if ([lower containsString:@"skip"]) {
        priority = 0;
    } else if ([lower containsString:@"close"]) {
        priority = 1;
    } else if ([lower containsString:@"dismiss"]) {
        priority = 2;
    } else if ([lower containsString:@"hidead"] || [lower containsString:@"removead"] || [lower containsString:@"exitad"]) {
        priority = 3;
    }
    if (priority < 0) {
        return -1;
    }
    static NSArray<NSString *> *blocked = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        blocked = @[ @"set", @"init", @"dealloc", @"dele", @"notif", @"observ", @"regist", @"gesture",
                     @"recognizer", @"timer", @"layout", @"animat", @"enable", @"alpha", @"hidden",
                     @"status", @"state", @"present", @"rotate" ];
    });
    for (NSString *word in blocked) {
        if ([lower hasPrefix:word] || [lower containsString:word]) {
            return -1;
        }
    }
    if ([lower hasPrefix:@"is"] || [lower hasPrefix:@"has"] || [lower hasPrefix:@"can"] ||
        [lower hasPrefix:@"should"]) {
        return -1;
    }
    // Delegate callbacks like splashAdDidClose / splashAdWillClose must never be invoked, but
    // button handlers like skipButtonDidClick / closeButtonClicked are exactly what we want.
    BOOL clickLike = ([lower containsString:@"click"] || [lower containsString:@"tap"] ||
                      [lower containsString:@"action"] || [lower containsString:@"button"] ||
                      [lower containsString:@"press"]);
    if (([lower containsString:@"will"] || [lower containsString:@"did"]) && !clickLike) {
        return -1;
    }
    // Property getters like originSkipView / skipButtonCenter / closeNodes are not actions.
    if (!clickLike) {
        static NSArray<NSString *> *getterSuffixes = nil;
        static dispatch_once_t getterOnce;
        dispatch_once(&getterOnce, ^{
            getterSuffixes = @[ @"view", @"center", @"nodes", @"time", @"frame", @"rect", @"size",
                                @"color", @"image", @"title", @"state", @"button" ];
        });
        for (NSString *suffix in getterSuffixes) {
            if ([lower hasSuffix:suffix]) {
                return -1;
            }
        }
    }
    return priority;
}

/// Last-resort fallback for ad SDKs whose skip area ignores both synthetic touches and gesture
/// invocation: scans the ad layer's SDK objects (presented splash VC, its view, superviews) for
/// zero-argument -skip*/-close*/-dismiss* selectors and invokes the best match. The click verify
/// step still decides whether the ad actually went away.
+ (NSString *)invokeSemanticCloseFromView:(UIView *)view {
    if (!view || ![NSThread isMainThread]) {
        return @"";
    }
    NSMutableArray *objects = [NSMutableArray array];
    void (^addObject)(id) = ^(id obj) {
        if (obj && ![objects containsObject:obj]) {
            [objects addObject:obj];
        }
    };

    UIViewController *vc = nil;
    UIResponder *responder = view.nextResponder;
    NSInteger guard = 0;
    while (responder && guard < 24) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            vc = (UIViewController *)responder;
            break;
        }
        responder = responder.nextResponder;
        guard++;
    }
    if (vc) {
        addObject(vc);
        addObject(vc.view);
        UIViewController *presented = vc.presentedViewController;
        NSInteger presentedGuard = 0;
        while (presented && presentedGuard < 4) {
            addObject(presented);
            addObject(presented.view);
            presented = presented.presentedViewController;
            presentedGuard++;
        }
    }
    UIView *cursor = view;
    guard = 0;
    while (cursor && guard < 14) {
        addObject(cursor);
        cursor = cursor.superview;
        guard++;
    }
    // Also pull in ad-SDK objects referenced by ivars (e.g. a splash VC holding its ad/manager).
    NSArray *initialObjects = [objects copy];
    for (id obj in initialObjects) {
        unsigned int ivarCount = 0;
        Ivar *ivars = class_copyIvarList(object_getClass(obj), &ivarCount);
        for (unsigned int i = 0; i < ivarCount; i++) {
            const char *type = ivar_getTypeEncoding(ivars[i]);
            if (!type || type[0] != '@') {
                continue;
            }
            @try {
                id value = object_getIvar(obj, ivars[i]);
                if (value && AACClassLooksLikeAdSDK(object_getClass(value))) {
                    addObject(value);
                }
            } @catch (__unused NSException *exception) {
            }
        }
        if (ivars) {
            free(ivars);
        }
    }

    NSMutableArray<NSArray *> *candidates = [NSMutableArray array];
    NSMutableArray<NSString *> *probe = [NSMutableArray array];
    NSMutableArray<NSString *> *objectNames = [NSMutableArray array];
    NSMutableArray<NSString *> *dumps = [NSMutableArray array];
    for (id obj in objects) {
        Class objCls = object_getClass(obj);
        BOOL loggedObject = NO;
        Class cls = objCls;
        NSInteger depth = 0;
        while (cls && depth < 8) {
            NSString *clsName = NSStringFromClass(cls) ?: @"";
            if ([clsName isEqualToString:@"NSObject"] || [clsName isEqualToString:@"UIResponder"] ||
                [clsName isEqualToString:@"UIView"] || [clsName isEqualToString:@"UIViewController"] ||
                [clsName isEqualToString:@"UIApplication"]) {
                break;
            }
            if (AACClassLooksLikeAdSDK(cls)) {
                if (!loggedObject) {
                    [objectNames addObject:NSStringFromClass(objCls)];
                    loggedObject = YES;
                }
                NSString *clsLower = clsName.lowercaseString;
                BOOL dumpClass = ([clsLower containsString:@"gesture"] ||
                                  [clsLower containsString:@"slidecontrol"] ||
                                  [clsLower containsString:@"splashmediator"]);
                unsigned int count = 0;
                Method *methods = class_copyMethodList(cls, &count);
                for (unsigned int i = 0; i < count; i++) {
                    NSString *selName = NSStringFromSelector(method_getName(methods[i]));
                    NSString *lower = selName.lowercaseString;
                    if (dumpClass && dumps.count < 50) {
                        NSString *dumpTag = [NSString stringWithFormat:@"%@.%@", clsName, selName];
                        if (![dumps containsObject:dumpTag]) {
                            [dumps addObject:dumpTag];
                        }
                    }
                    BOOL keywordHit = ([lower containsString:@"skip"] || [lower containsString:@"close"] ||
                                       [lower containsString:@"dismiss"] || [lower containsString:@"hidead"] ||
                                       [lower containsString:@"removead"] || [lower containsString:@"exitad"] ||
                                       [lower containsString:@"forceclose"]);
                    if (keywordHit && probe.count < 30) {
                        const char *encoding = method_getTypeEncoding(methods[i]);
                        NSString *tag = [NSString stringWithFormat:@"%@.%@%@", clsName, selName,
                                         (encoding && [selName containsString:@":"]) ? [NSString stringWithFormat:@"{%s}", encoding] : @""];
                        if (![probe containsObject:tag]) {
                            [probe addObject:tag];
                        }
                    }
                    NSInteger priority = AACSemanticSelectorPriority(selName);
                    if (priority >= 0) {
                        [candidates addObject:@[@(priority), obj, selName]];
                    }
                }
                if (methods) {
                    free(methods);
                }
            }
            cls = class_getSuperclass(cls);
            depth++;
        }
    }
    AACLogI(@"semantic fallback: ad objects=[%@] matches=%lu probe=[%@]",
            [objectNames componentsJoinedByString:@","],
            (unsigned long)candidates.count,
            [probe componentsJoinedByString:@","]);
    if (dumps.count > 0) {
        AACLogI(@"semantic dump: [%@]", [dumps componentsJoinedByString:@","]);
    }
    if (candidates.count == 0) {
        AACLogD(@"semantic fallback: no zero-arg skip/close selector found on ad-SDK objects (%lu objects)",
                (unsigned long)objects.count);
        return @"";
    }
    [candidates sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [a[0] compare:b[0]];
    }];

    BOOL invokedAny = NO;
    NSUInteger attempts = 0;
    for (NSArray *entry in candidates) {
        if (attempts >= 5) {
            break;
        }
        id obj = entry[1];
        NSString *selName = entry[2];
        SEL selector = NSSelectorFromString(selName);
        if (![obj respondsToSelector:selector]) {
            continue;
        }
        attempts++;
        @try {
            ((void (*)(id, SEL))objc_msgSend)(obj, selector);
            invokedAny = YES;
            AACLogI(@"semantic fallback: invoked -[%@ %@]", NSStringFromClass([obj class]), selName);
        } @catch (NSException *exception) {
            AACLogE(@"semantic fallback: -[%@ %@] threw %@",
                    NSStringFromClass([obj class]), selName, exception.reason);
        }
    }
    return invokedAny ? @"semantic" : @"";
}

#pragma mark - Built-in real touch (AACRealTouch; no external libTouchSynth.dylib needed)

/// Taps the visible part of the view with the built-in touch synthesizer: a full began -> 60-150ms
/// press -> ended touch delivered through -[UIWindow sendEvent:], i.e. the same UIKit event
/// pipeline a finger goes through, targeted at the view's own window.
///
/// Anti-detection details:
/// - a human-like press duration (60-150 ms, randomized) instead of an instantaneous tap;
/// - a small random offset inside the visible part of the control, so repeated clicks are not
///   pixel-identical to the geometric center;
/// - variant 1 (retap) deliberately uses another part of the target instead of repeating the point.
+ (BOOL)tapWithTouchSynthOnView:(UIView *)view variant:(NSInteger)variant {
    if (![self isTouchSynthAvailable]) {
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
    CGFloat baseX = CGRectGetMidX(safeRect);
    CGFloat baseY = CGRectGetMidY(safeRect);
    CGFloat jitterRange = 0.18;
    if (variant == 1) {
        // Alternate spot (lower-right quadrant) so a retry never repeats the previous point.
        baseX = CGRectGetMinX(safeRect) + safeWidth * 0.72;
        baseY = CGRectGetMinY(safeRect) + safeHeight * 0.72;
        jitterRange = 0.08;
    }
    CGFloat jitterX = ((CGFloat)arc4random_uniform(2001) / 1000.0 - 1.0) * MAX(0.0, safeWidth * jitterRange);
    CGFloat jitterY = ((CGFloat)arc4random_uniform(2001) / 1000.0 - 1.0) * MAX(0.0, safeHeight * jitterRange);
    CGPoint pointInView = CGPointMake(baseX + jitterX, baseY + jitterY);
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

    // Diagnostic: what does UIKit's own hit-test say is under the tap point?
    UIView *hit = CGRectContainsPoint(window.bounds, windowPoint) ? [window hitTest:windowPoint withEvent:nil] : nil;
    NSString *hitChain = @"-";
    if (hit) {
        NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObject:NSStringFromClass([hit class])];
        [names addObjectsFromArray:AACAncestorClasses(hit)];
        hitChain = [names componentsJoinedByString:@"<-"];
    }
    AACLogI(@"tap point (%.1f, %.1f) variant=%ld target=%@ hit=%@ gestures=%lu control=%d chain=%@",
            screenPoint.x, screenPoint.y, (long)variant, NSStringFromClass([view class]),
            hit ? NSStringFromClass([hit class]) : @"nil",
            (unsigned long)hit.gestureRecognizers.count,
            hit && [hit isKindOfClass:[UIControl class]] ? 1 : 0,
            hitChain);

    // Randomized press duration: 0.06s - 0.15s, typical of a human thumb tap.
    NSTimeInterval duration = 0.06 + (NSTimeInterval)arc4random_uniform(91) / 1000.0;

    // The tap runs asynchronously on the main queue (began now, ended after the press duration);
    // log the outcome so a cancelled tap is visible in the log instead of looking like a click.
    CGPoint logPoint = screenPoint;
    void (^completion)(BOOL) = ^(BOOL finished) {
        if (finished) {
            AACLogD(@"RealTouch tap finished at (%.1f, %.1f)", logPoint.x, logPoint.y);
        } else {
            AACLogE(@"RealTouch tap did not finish (cancelled or window gone) at (%.1f, %.1f)",
                    logPoint.x, logPoint.y);
        }
    };

    if (![AACRealTouch tapInWindow:window
                           atPoint:windowPoint
                          duration:duration
                        completion:[completion copy]]) {
        AACLogE(@"RealTouch tap could not be dispatched at screen (%.1f, %.1f) on %@",
                screenPoint.x, screenPoint.y, NSStringFromClass([view class]));
        return NO;
    }
    AACLogI(@"RealTouch tap dispatched at screen (%.1f, %.1f) duration=%.3fs variant=%ld on %@",
            screenPoint.x, screenPoint.y, duration, (long)variant, NSStringFromClass([view class]));
    return YES;
}

/// Logs the built-in synthesizer's private-UIKit diagnostics on this iOS build.
+ (void)logTouchSynthDiagnostics {
    [AACRealTouch logDiagnostics];
}

#pragma mark - Gesture invocation helpers

/// Optional private-mechanism fallback for plain UIViews that close ads through a tap gesture.
+ (BOOL)invokeTapGestureOnView:(UIView *)view {
    BOOL invoked = NO;
    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if (![recognizer isKindOfClass:[UITapGestureRecognizer class]] || !recognizer.enabled) {
            continue;
        }
        if ([self invokeGestureRecognizerTargets:recognizer]) {
            invoked = YES;
        }
    }
    return invoked;
}

/// Fires a tap recognizer's target/action entries directly, pretending the recognizer reached
/// UIGestureRecognizerStateEnded (state is restored afterwards). Works for both string and SEL
/// `_action` representations and for 0-arg / 1-arg (sender) target methods.
+ (BOOL)invokeGestureRecognizerTargets:(UIGestureRecognizer *)recognizer {
    NSArray *targets = nil;
    @try {
        targets = [recognizer valueForKey:@"_targets"];
    } @catch (NSException *exception) {
        targets = nil;
    }
    if (![targets isKindOfClass:[NSArray class]] || targets.count == 0) {
        return NO;
    }
    id previousState = nil;
    @try {
        previousState = [recognizer valueForKey:@"state"];
    } @catch (NSException *exception) {
        previousState = nil;
    }
    @try {
        [recognizer setValue:@(UIGestureRecognizerStateEnded) forKey:@"state"];
    } @catch (NSException *exception) {
        // State is read-only on some builds; targets that ignore state still work.
    }

    BOOL invoked = NO;
    for (id targetEntry in targets) {
        id target = nil;
        id actionValue = nil;
        @try {
            target = [targetEntry valueForKey:@"_target"];
            if (!target) {
                target = [targetEntry valueForKey:@"target"];
            }
            actionValue = [targetEntry valueForKey:@"_action"];
            if (!actionValue) {
                actionValue = [targetEntry valueForKey:@"action"];
            }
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
        if ([self invokeAction:selector onTarget:target withSender:recognizer]) {
            invoked = YES;
        }
    }

    if (previousState) {
        @try {
            [recognizer setValue:previousState forKey:@"state"];
        } @catch (NSException *exception) {
            // ignore restore failure
        }
    }
    return invoked;
}

+ (BOOL)invokeAction:(SEL)selector onTarget:(id)target withSender:(id)sender {
    Method method = class_getInstanceMethod(object_getClass(target), selector);
    if (!method) {
        return NO;
    }
    NSUInteger argumentCount = method_getNumberOfArguments(method);
    @try {
        if (argumentCount == 2) {
            ((void (*)(id, SEL))objc_msgSend)(target, selector);
            return YES;
        }
        if (argumentCount == 3) {
            ((void (*)(id, SEL, id))objc_msgSend)(target, selector, sender);
            return YES;
        }
    } @catch (NSException *exception) {
        AACLogE(@"invoke %@ on %@ threw: %@",
                NSStringFromSelector(selector), NSStringFromClass([target class]), exception.reason);
    }
    return NO;
}

@end
