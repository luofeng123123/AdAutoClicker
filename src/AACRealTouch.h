#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Built-in real-touch synthesizer (v0.3.0): creates private UITouch / UITouchesEvent objects and
/// delivers a full began -> duration -> ended tap through -[UIWindow sendEvent:], the same event
/// pipeline a finger goes through (hit-test, UIControl tracking, gesture recognizers, touches*).
/// No external libTouchSynth.dylib is needed; the private UIKit details are the same mechanism
/// documented by the TouchSynth project, implemented independently here.
@interface AACRealTouch : NSObject

/// YES when this iOS build exposes the private UITouch ivars and UITouchesEvent initializer the
/// synthesizer relies on.
+ (BOOL)isAvailable;

/// Private UIKit capabilities used for diagnostics (logged at startup).
+ (NSDictionary<NSString *, NSNumber *> *)runtimeDiagnostics;

/// Logs runtimeDiagnostics + current availability to the plugin log.
+ (void)logDiagnostics;

/// Dispatches a human-like tap on the main thread: `began` now, `ended` after `duration` seconds,
/// both at `windowPoint` in `window` coordinates (the view under the point is hit-tested here).
/// Views that are not inside a UIControl also get direct touchesBegan:/touchesEnded: calls because
/// -[UIWindow sendEvent:] alone does not reliably reach plain views.
/// completion(finished) is called on the main thread after the ended phase.
/// Returns NO when unavailable or nothing could be dispatched.
+ (BOOL)tapInWindow:(UIWindow *)window
            atPoint:(CGPoint)windowPoint
           duration:(NSTimeInterval)duration
         completion:(void (^ _Nullable)(BOOL finished))completion;

@end

NS_ASSUME_NONNULL_END
