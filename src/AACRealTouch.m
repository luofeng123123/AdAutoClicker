#import "AACRealTouch.h"
#import "AACLogger.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

/// Layout of the GSEvent object that -[UITouchesEvent _initWithEvent:touches:] reads (offsets match
/// the GSEvent proxy used by UIKit: flags at 0x08, type at 0x0c, coordinates from 0x14 onward).
@interface AACGSEventProxy : NSObject {
@public
    unsigned int flags;
    unsigned int type;
    unsigned int reserved0;
    float x1;
    float y1;
    float x2;
    float y2;
    unsigned int reserved1[10];
    unsigned int reserved2[7];
    float sizeX;
    float sizeY;
    float x3;
    float y3;
    unsigned int reserved3[3];
}
@end

@implementation AACGSEventProxy
@end

static const unsigned int kAACGSEventTypeHand = 3001;          // touch event type UIKit expects
static const unsigned int kAACGSFlagsTouchActive = 0x3010180;
static const unsigned int kAACGSFlagsTouchFinished = 0x1010180;
static const unsigned short kAACTouchFlagFirstTouchForView = 1 << 0;
static const unsigned short kAACTouchFlagIsTap = 1 << 1;
static const NSInteger kAACTouchIdentifierBase = 1 << 20;

static char kAACFallbackWindowKey;
static char kAACFallbackViewKey;

static id (*gAACOrigTouchView)(id, SEL);
static id (*gAACOrigTouchWindow)(id, SEL);

#pragma mark - Private ivar helpers

static void *AACIvarAddress(id object, const char *name) {
    if (!object) {
        return NULL;
    }
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    if (!ivar) {
        return NULL;
    }
    return (char *)(__bridge void *)object + ivar_getOffset(ivar);
}

/// Writes an integer to a private ivar using the ivar's own encoding, so a narrower field never
/// spills into the neighbouring ivar. Returns NO when the ivar is missing or not an integer.
static BOOL AACStoreInteger(id object, const char *name, long long value) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type) {
        return NO;
    }
    void *address = (char *)(__bridge void *)object + ivar_getOffset(ivar);
    switch (type[0]) {
        case 'q':
        case 'Q':
        case 'l':
        case 'L':
            *(long long *)address = value;
            return YES;
        case 'i':
        case 'I':
            *(int *)address = (int)value;
            return YES;
        case 's':
        case 'S':
            *(short *)address = (short)value;
            return YES;
        case 'c':
        case 'C':
            *(signed char *)address = (signed char)value;
            return YES;
        default:
            return NO;
    }
}

static long long AACReadInteger(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    if (!type) {
        return 0;
    }
    void *address = (char *)(__bridge void *)object + ivar_getOffset(ivar);
    switch (type[0]) {
        case 'q':
        case 'Q':
        case 'l':
        case 'L':
            return *(long long *)address;
        case 'i':
        case 'I':
            return *(int *)address;
        case 's':
        case 'S':
            return *(short *)address;
        case 'c':
        case 'C':
            return *(signed char *)address;
        default:
            return 0;
    }
}

static NSTimeInterval AACUptime(void) {
    // UIKit touch/event timestamps are based on system uptime, not CACurrentMediaTime's epoch.
    return [NSProcessInfo processInfo].systemUptime;
}

#pragma mark - Getter fallback hooks

// A synthetic UITouch's stored _view/_window ivars do not always read back through the original
// getters. Remember the objects at creation and fall back to them; real touches are unaffected.
static id AACFallbackTouchView(id self, SEL _cmd) {
    id value = gAACOrigTouchView ? gAACOrigTouchView(self, _cmd) : nil;
    return value ?: objc_getAssociatedObject(self, &kAACFallbackViewKey);
}

static id AACFallbackTouchWindow(id self, SEL _cmd) {
    id value = gAACOrigTouchWindow ? gAACOrigTouchWindow(self, _cmd) : nil;
    return value ?: objc_getAssociatedObject(self, &kAACFallbackWindowKey);
}

static void AACInstallTouchGetterFallbacks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method viewMethod = class_getInstanceMethod([UITouch class], @selector(view));
        if (viewMethod) {
            gAACOrigTouchView = (id (*)(id, SEL))method_setImplementation(viewMethod, (IMP)AACFallbackTouchView);
        }
        Method windowMethod = class_getInstanceMethod([UITouch class], @selector(window));
        if (windowMethod) {
            gAACOrigTouchWindow = (id (*)(id, SEL))method_setImplementation(windowMethod, (IMP)AACFallbackTouchWindow);
        }
        if (!gAACOrigTouchView || !gAACOrigTouchWindow) {
            AACLogD(@"real touch: getter fallback partially installed (view=%d window=%d)",
                    gAACOrigTouchView != NULL, gAACOrigTouchWindow != NULL);
        }
    });
}

#pragma mark - Touch construction

static void AACCallObjectSetter(id object, NSString *selectorName, id value) {
    SEL selector = NSSelectorFromString(selectorName);
    if ([object respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(object, selector, value);
    }
}

/// Stores window/view on the touch: setters first (they retain like UITouch's dealloc expects),
/// then the raw ivar, then KVC. The object is also kept as an associated object for the getter
/// fallback hooks above.
static void AACAssignTouchObject(UITouch *touch, id value, NSString *key, const char *ivarName, const void *assocKey) {
    if (!touch || !value) {
        return;
    }
    objc_setAssociatedObject(touch, assocKey, value, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    Ivar ivar = class_getInstanceVariable([UITouch class], ivarName);
    if (ivar && object_getIvar(touch, ivar) == value) {
        return;
    }
    NSString *capitalized = key.capitalizedString;
    AACCallObjectSetter(touch, [NSString stringWithFormat:@"set%@:", capitalized], value);
    if (ivar && object_getIvar(touch, ivar) == value) {
        return;
    }
    AACCallObjectSetter(touch, [NSString stringWithFormat:@"_set%@:", capitalized], value);
    if (ivar && object_getIvar(touch, ivar) == value) {
        return;
    }
    if (ivar) {
        object_setIvar(touch, ivar, value);
        if (object_getIvar(touch, ivar) == value) {
            return;
        }
    }
    @try {
        [touch setValue:value forKey:key];
    } @catch (__unused NSException *exception) {
    }
}

static UITouch *AACMakeTouch(UIWindow *window, UIView *view, CGPoint windowPoint) {
    UITouch *touch = [[UITouch alloc] init];
    if (!touch) {
        return nil;
    }
    CGPoint *location = AACIvarAddress(touch, "_locationInWindow");
    CGPoint *previous = AACIvarAddress(touch, "_previousLocationInWindow");
    unsigned short *flags = AACIvarAddress(touch, "_touchFlags");
    NSTimeInterval *timestamp = AACIvarAddress(touch, "_timestamp");
    if (!location || !previous || !flags || !timestamp) {
        return nil;
    }
    if (!AACStoreInteger(touch, "_tapCount", 1) || !AACStoreInteger(touch, "_phase", (long long)UITouchPhaseBegan)) {
        return nil;
    }
    *location = windowPoint;
    *previous = windowPoint;
    *flags |= (unsigned short)(kAACTouchFlagFirstTouchForView | kAACTouchFlagIsTap);
    *timestamp = AACUptime();
    AACStoreInteger(touch, "_touchIdentifier",
                    (long long)(kAACTouchIdentifierBase + (NSInteger)arc4random_uniform(1 << 20)));
    AACAssignTouchObject(touch, window, @"window", "_window", &kAACFallbackWindowKey);
    AACAssignTouchObject(touch, view, @"view", "_view", &kAACFallbackViewKey);
    return touch;
}

static void AACUpdateTouchForPhase(UITouch *touch, UITouchPhase phase, CGPoint windowPoint) {
    CGPoint *location = AACIvarAddress(touch, "_locationInWindow");
    CGPoint *previous = AACIvarAddress(touch, "_previousLocationInWindow");
    NSTimeInterval *timestamp = AACIvarAddress(touch, "_timestamp");
    if (previous && location) {
        *previous = *location;
    }
    if (location) {
        *location = windowPoint;
    }
    AACStoreInteger(touch, "_phase", (long long)phase);
    if (timestamp) {
        *timestamp = AACUptime();
    }
}

#pragma mark - Event construction

static UIEvent *AACMakeTouchesEvent(UITouch *touch, CGPoint location, CGPoint previous, BOOL finished) {
    Class eventClass = NSClassFromString(@"UITouchesEvent");
    SEL initializer = NSSelectorFromString(@"_initWithEvent:touches:");
    if (!eventClass || !class_respondsToSelector(eventClass, initializer)) {
        return nil;
    }
    AACGSEventProxy *proxy = [[AACGSEventProxy alloc] init];
    proxy->x1 = (float)location.x;
    proxy->y1 = (float)location.y;
    proxy->x2 = (float)previous.x;
    proxy->y2 = (float)previous.y;
    proxy->x3 = (float)location.x;
    proxy->y3 = (float)location.y;
    proxy->sizeX = 1.0f;
    proxy->sizeY = 1.0f;
    proxy->flags = finished ? kAACGSFlagsTouchFinished : kAACGSFlagsTouchActive;
    proxy->type = kAACGSEventTypeHand;

    UIEvent *event = nil;
    typedef id (*AACEventInitializer)(__attribute__((ns_consumed)) id, SEL, id, id)
        __attribute__((ns_returns_retained));
    @try {
        event = ((AACEventInitializer)objc_msgSend)([eventClass alloc], initializer,
                                                    proxy, [NSSet setWithObject:touch]);
    } @catch (NSException *exception) {
        AACLogD(@"real touch: event init threw %@", exception.reason);
        return nil;
    }
    if (!event) {
        return nil;
    }
    NSTimeInterval *timestamp = AACIvarAddress(event, "_timestamp");
    if (timestamp) {
        *timestamp = AACUptime();
    }
    return event;
}

#pragma mark - Delivery

static BOOL AACViewIsInsideControl(UIView *view) {
    UIView *cursor = view;
    NSInteger steps = 0;
    while (cursor && steps < 16) {
        if ([cursor isKindOfClass:[UIControl class]]) {
            return YES;
        }
        cursor = cursor.superview;
        steps++;
    }
    return NO;
}

static BOOL AACDeliverTouchDirectly(UIView *view, UITouch *touch, UIEvent *event, UITouchPhase phase) {
    if (!view) {
        return NO;
    }
    NSSet *touches = [NSSet setWithObject:touch];
    @try {
        switch (phase) {
            case UITouchPhaseBegan:
                [view touchesBegan:touches withEvent:event];
                return YES;
            case UITouchPhaseMoved:
                [view touchesMoved:touches withEvent:event];
                return YES;
            case UITouchPhaseEnded:
                [view touchesEnded:touches withEvent:event];
                return YES;
            case UITouchPhaseCancelled:
                [view touchesCancelled:touches withEvent:event];
                return YES;
            default:
                return NO;
        }
    } @catch (NSException *exception) {
        AACLogD(@"real touch: direct delivery on %@ threw %@", NSStringFromClass([view class]), exception.reason);
        return NO;
    }
}

@implementation AACRealTouch

+ (BOOL)isAvailable {
    static BOOL available = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class touchClass = [UITouch class];
        BOOL ivars = class_getInstanceVariable(touchClass, "_locationInWindow") != NULL &&
                     class_getInstanceVariable(touchClass, "_previousLocationInWindow") != NULL &&
                     class_getInstanceVariable(touchClass, "_touchFlags") != NULL &&
                     class_getInstanceVariable(touchClass, "_timestamp") != NULL &&
                     class_getInstanceVariable(touchClass, "_tapCount") != NULL &&
                     class_getInstanceVariable(touchClass, "_phase") != NULL;
        Class eventClass = NSClassFromString(@"UITouchesEvent");
        BOOL initializer = eventClass != Nil &&
                           class_respondsToSelector(eventClass, NSSelectorFromString(@"_initWithEvent:touches:"));
        available = ivars && initializer;
    });
    return available;
}

+ (NSDictionary<NSString *, NSNumber *> *)runtimeDiagnostics {
    NSMutableDictionary<NSString *, NSNumber *> *result = [NSMutableDictionary dictionary];
    const char *const touchIvars[] = {
        "_tapCount", "_locationInWindow", "_previousLocationInWindow", "_phase",
        "_touchFlags", "_timestamp", "_touchIdentifier", "_window", "_view",
    };
    for (size_t i = 0; i < sizeof(touchIvars) / sizeof(touchIvars[0]); i++) {
        BOOL present = class_getInstanceVariable([UITouch class], touchIvars[i]) != NULL;
        result[[NSString stringWithFormat:@"touch.%s", touchIvars[i]]] = @(present);
    }
    Class eventClass = NSClassFromString(@"UITouchesEvent");
    result[@"event.UITouchesEvent"] = @(eventClass != Nil);
    result[@"event._initWithEvent:touches:"] =
        @(class_respondsToSelector(eventClass ?: [UIEvent class], NSSelectorFromString(@"_initWithEvent:touches:")));
    result[@"touch.setWindow:"] = @([[UITouch class] instancesRespondToSelector:NSSelectorFromString(@"setWindow:")]);
    result[@"touch.setView:"] = @([[UITouch class] instancesRespondToSelector:NSSelectorFromString(@"setView:")]);
    result[@"available"] = @([self isAvailable]);
    return result;
}

+ (void)logDiagnostics {
    AACLogI(@"RealTouch diagnostics: %@", [self runtimeDiagnostics]);
}

+ (BOOL)tapInWindow:(UIWindow *)window
            atPoint:(CGPoint)windowPoint
           duration:(NSTimeInterval)duration
         completion:(void (^)(BOOL))completion {
    if (!window || ![NSThread isMainThread] || ![self isAvailable]) {
        return NO;
    }
    AACInstallTouchGetterFallbacks();

    UIView *hit = CGRectContainsPoint(window.bounds, windowPoint)
                      ? [window hitTest:windowPoint withEvent:nil]
                      : nil;
    UIView *target = hit ?: window;
    BOOL directDelivery = !AACViewIsInsideControl(target);

    UITouch *touch = AACMakeTouch(window, target, windowPoint);
    if (!touch) {
        AACLogD(@"real touch: could not build UITouch (ivars missing)");
        return NO;
    }

    UIEvent *beganEvent = AACMakeTouchesEvent(touch, windowPoint, windowPoint, NO);
    BOOL sentEvent = NO;
    if (beganEvent) {
        @try {
            [window sendEvent:beganEvent];
            sentEvent = YES;
        } @catch (NSException *exception) {
            AACLogD(@"real touch: sendEvent(began) threw %@", exception.reason);
        }
    }
    BOOL sentDirect = NO;
    if (directDelivery) {
        sentDirect = AACDeliverTouchDirectly(target, touch, beganEvent, UITouchPhaseBegan);
    }
    if (!sentEvent && !sentDirect) {
        AACLogD(@"real touch: could not dispatch began on %@", NSStringFromClass([target class]));
        return NO;
    }
    AACLogI(@"real touch: window=%@ hit=%@ target=%@ point=(%.1f, %.1f) duration=%.3fs "
            @"sendEvent=%d direct=%d control=%d",
            NSStringFromClass([window class]),
            hit ? NSStringFromClass([hit class]) : @"nil",
            NSStringFromClass([target class]),
            windowPoint.x, windowPoint.y, duration,
            sentEvent ? 1 : 0, directDelivery ? 1 : 0,
            directDelivery ? 0 : 1);

    __weak UIWindow *weakWindow = window;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.01, duration) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIWindow *strongWindow = weakWindow;
        BOOL finished = NO;
        UITouchPhase endPhase = UITouchPhaseCancelled;
        if (strongWindow) {
            endPhase = (target.window == strongWindow) ? UITouchPhaseEnded : UITouchPhaseCancelled;
            AACUpdateTouchForPhase(touch, endPhase, windowPoint);
            BOOL isFinished = (endPhase == UITouchPhaseEnded || endPhase == UITouchPhaseCancelled);
            UIEvent *endedEvent = AACMakeTouchesEvent(touch, windowPoint, windowPoint, isFinished);
            if (endedEvent) {
                @try {
                    [strongWindow sendEvent:endedEvent];
                    finished = YES;
                } @catch (NSException *exception) {
                    AACLogD(@"real touch: sendEvent(ended) threw %@", exception.reason);
                }
            }
            if (directDelivery) {
                if (AACDeliverTouchDirectly(target, touch, endedEvent, endPhase)) {
                    finished = YES;
                }
            }
        }
        AACLogD(@"real touch: %@ at (%.1f, %.1f) finished=%d",
                endPhase == UITouchPhaseEnded ? @"ended" : @"cancelled",
                windowPoint.x, windowPoint.y, finished ? 1 : 0);
        if (completion) {
            completion(finished);
        }
    });
    return YES;
}

@end
