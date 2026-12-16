#import <UIKit/UIKit.h>

/// Escalating click strategies tried in order when the previous one did not dismiss the ad:
/// 0 = TouchSynth screen tap on the resolved text leaf
/// 1 = TouchSynth screen tap on an alternate point inside the target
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

/// YES when an external libTouchSynth.dylib (TSTouchSynthesizer) is loaded in this process.
+ (BOOL)isTouchSynthAvailable;

/// Writes TouchSynth.runtimeDiagnostics() to the plugin log (no-op when TouchSynth is absent).
+ (void)logTouchSynthDiagnostics;

/// Turns on TouchSynth's own verbose logging (NSLog "[TouchSynth] ...") once, when available.
+ (void)enableTouchSynthVerboseLogging;

/// YES when the hit-test ancestor chain of the target contains an enabled UIControl (for such
/// targets a real-touch tap may need a slower dismissal check before it is declared failed).
+ (BOOL)targetChainHasEnabledControl:(UIView *)view;

/// YES when the target's hit-test chain has NO enabled UIControl but DOES have an ad-SDK custom
/// gesture recognizer (e.g. GDTSystemGestureRecognizer). Real-touch taps are ignored by such
/// recognizers, so strategy step 0 is promoted to gesture feed instead of burning seconds on
/// touchsynth retaps (v0.2.0).
+ (BOOL)preferGestureFeedAtView:(UIView *)view;

/// Dispatches a click on the main thread using the given strategy step (see AACClickStrategyStep).
/// clickMode: "auto" (TouchSynth if loaded, otherwise control events), "touchsynth" (same as auto),
///            "control" (always sendActionsForControlEvents:, never TouchSynth).
/// Returns the mechanism actually used: "touchsynth", "touchsynth-retap", "control-chain",
/// "gesture-chain", "semantic", "control", "gesture", or "" when nothing could be dispatched.
+ (NSString *)performClickOnView:(UIView *)view
                    strategyStep:(NSInteger)step
            allowGestureFallback:(BOOL)allowGestureFallback
                       clickMode:(NSString *)clickMode;

/// Convenience wrapper for strategy step 0 (kept for callers that only want a plain click).
+ (NSString *)performClickOnView:(UIView *)view
            allowGestureFallback:(BOOL)allowGestureFallback
                        clickMode:(NSString *)clickMode;

@end
