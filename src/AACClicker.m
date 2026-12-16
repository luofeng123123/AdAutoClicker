#import "AACClicker.h"
#import "AACLogger.h"
#import "AACUtil.h"
#import <objc/message.h>
#import <objc/runtime.h>

@implementation AACClicker

+ (BOOL)isTouchSynthAvailable {
    return [self sharedSynthesizer] != nil;
}

+ (id)sharedSynthesizer {
    Class synthClass = NSClassFromString(@"TSTouchSynthesizer");
    if (!synthClass) {
        return nil;
    }
    SEL sharedSelector = NSSelectorFromString(@"sharedSynthesizer");
    if (![synthClass respondsToSelector:sharedSelector]) {
        return nil;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [(id)synthClass performSelector:sharedSelector];
#pragma clang diagnostic pop
}

+ (void)enableTouchSynthVerboseLogging {
    static BOOL attempted = NO;
    if (attempted) {
        return;
    }
    attempted = YES;
    id synthesizer = [self sharedSynthesizer];
    if (!synthesizer) {
        return;
    }
    SEL setter = NSSelectorFromString(@"setVerboseLogging:");
    if ([synthesizer respondsToSelector:setter]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(synthesizer, setter, YES);
        AACLogI(@"TouchSynth verbose logging enabled; [TouchSynth] lines now show the hit view and delivery path");
    } else {
        AACLogD(@"TouchSynth verbose logging setter not available");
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
                return variant == 0 ? @"touchsynth" : @"touchsynth-retap";
            }
            AACLogE(@"TouchSynth tap could not be dispatched at strategy step %ld", (long)step);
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
    return [self invokeSemanticCloseFromView:view];
}

/// Original control-event path: used when TouchSynth is not loaded (clickMode=auto) or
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

#pragma mark - Strategy 3: semantic skip/close on ad-SDK objects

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

    NSMutableArray<NSArray *> *candidates = [NSMutableArray array];
    NSMutableArray<NSString *> *probe = [NSMutableArray array];
    NSMutableArray<NSString *> *objectNames = [NSMutableArray array];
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
                unsigned int count = 0;
                Method *methods = class_copyMethodList(cls, &count);
                for (unsigned int i = 0; i < count; i++) {
                    NSString *selName = NSStringFromSelector(method_getName(methods[i]));
                    NSString *lower = selName.lowercaseString;
                    BOOL keywordHit = ([lower containsString:@"skip"] || [lower containsString:@"close"] ||
                                       [lower containsString:@"dismiss"] || [lower containsString:@"hidead"] ||
                                       [lower containsString:@"removead"] || [lower containsString:@"exitad"]);
                    if (keywordHit && probe.count < 30) {
                        NSString *tag = [NSString stringWithFormat:@"%@.%@", NSStringFromClass(cls), selName];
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
        if (attempts >= 3) {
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
///   pixel-identical to the geometric center;
/// - variant 1 (retap) deliberately uses another part of the target instead of repeating the point.
+ (BOOL)tapWithTouchSynthOnView:(UIView *)view variant:(NSInteger)variant {
    id synthesizer = [self sharedSynthesizer];
    if (!synthesizer) {
        return NO;
    }
    [self enableTouchSynthVerboseLogging];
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
    AACLogI(@"TouchSynth tap dispatched at screen (%.1f, %.1f) duration=%.3fs variant=%ld on %@",
            screenPoint.x, screenPoint.y, duration, (long)variant, NSStringFromClass([view class]));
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
