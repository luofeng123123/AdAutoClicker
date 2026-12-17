#import <UIKit/UIKit.h>

/// Escalating click strategies tried in order when the previous one did not dismiss the ad:
/// 0 = built-in real touch (AACRealTouch, began -> press -> ended through [window sendEvent:]) on the resolved text leaf
/// 1 = built-in real touch on an alternate point inside the target
/// 2 = response chain: hit-test at the target point -> ancestor UIControl events / tap gesture targets
/// 3 = gesture feed: synthesize a UITouch and feed it to the non-system gesture recognizers on the
///     hit view's ancestor chain (their own state machine computes the real tap location)
/// 4 = direct touch: synthesize a UITouch and call touchesBegan:/touchesEnded: on the hit view
///     (default UIResponder forwarding reaches custom touch handlers up the chain)
/// 5 = semantic fallback: zero-argument skip/close selectors on ad-SDK objects in the ad layer
typedef NS_ENUM(NSInteger, AACClickStrategyStep) {
    AACClickStrategyTouchSynth = 0,
    AACClickStrategyTouchSynthRetap = 1,
    AACClickStrategyResponseChain = 2,
    AACClickStrategyGestureFeed = 3,
    AACClickStrategyDirectTouch = 4,
    AACClickStrategySemantic = 5,
};

@interface AACClicker : NSObject

/// YES when the built-in real-touch synthesizer (AACRealTouch, v0.3.0+) can create private
/// UITouch/UITouchesEvent objects on this iOS build. No external libTouchSynth.dylib is needed.
+ (BOOL)isTouchSynthAvailable;

/// Writes AACRealTouch's private-UIKit diagnostics to the plugin log.
+ (void)logTouchSynthDiagnostics;

/// Logs once whether the built-in real-touch path is available (kept for callers from v0.1.x).
+ (void)enableTouchSynthVerboseLogging;

/// YES when the hit-test ancestor chain of the target contains an enabled UIControl (for such
/// targets a real-touch tap may need a slower dismissal check before it is declared failed).
+ (BOOL)targetChainHasEnabledControl:(UIView *)view;

/// YES when the target's hit-test chain has NO enabled UIControl but DOES have an ad-SDK custom
/// gesture recognizer (e.g. GDTSystemGestureRecognizer). Real-touch taps are ignored by such
/// recognizers, so strategy step 0 is promoted to gesture feed instead of burning seconds on
/// touchsynth retaps (v0.2.0).
+ (BOOL)preferGestureFeedAtView:(UIView *)view;

/// Point-based variants used by manual timed coordinate taps (v0.4.2):
/// YES when the view hit at a window point has NO enabled UIControl ancestor but DOES have a
/// custom (non-UIKit) gesture recognizer on its chain — e.g. React Native's RCTTouchHandler /
/// RCTSurfaceTouchHandler, which ignores [window sendEvent:] real touches and needs gesture feed.
+ (BOOL)preferGestureFeedAtWindowPoint:(CGPoint)pointInWindow inWindow:(UIWindow *)window;

/// Feeds a synthesized tap (began -> ended) at the exact window point into the non-system gesture
/// recognizers on the hit view's ancestor chain, letting them run their own touch handling
/// (React Native dispatches JS touchStart/touchEnd from its root touch handler this way).
/// Returns YES when at least one recognizer accepted the feed.
+ (BOOL)feedSyntheticTapToGesturesAtWindowPoint:(CGPoint)pointInWindow inWindow:(UIWindow *)window;

/// Dispatches a click on the main thread using the given strategy step (see AACClickStrategyStep).
/// clickMode: "auto" (built-in real touch when available, otherwise control events), "touchsynth" (same as auto),
///            "control" (always sendActionsForControlEvents:, never real touch).
/// Returns the mechanism actually used: "realtouch", "realtouch-retap", "control-chain",
/// "gesture-chain", "gesture-feed", "direct-touch", "semantic", "control", "gesture",
/// or "" when nothing could be dispatched.
+ (NSString *)performClickOnView:(UIView *)view
                    strategyStep:(NSInteger)step
            allowGestureFallback:(BOOL)allowGestureFallback
                       clickMode:(NSString *)clickMode;

/// Convenience wrapper for strategy step 0 (kept for callers that only want a plain click).
+ (NSString *)performClickOnView:(UIView *)view
            allowGestureFallback:(BOOL)allowGestureFallback
                        clickMode:(NSString *)clickMode;

@end
