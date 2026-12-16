#import <UIKit/UIKit.h>

/// Escalating click strategies tried in order when the previous one did not dismiss the ad:
/// 0 = TouchSynth screen tap on the resolved text leaf
/// 1 = TouchSynth screen tap on an alternate point inside the target
/// 2 = response chain: hit-test at the target point -> ancestor UIControl events / tap gesture targets
/// 3 = semantic fallback: zero-argument skip/close selectors on ad-SDK objects in the ad layer
typedef NS_ENUM(NSInteger, AACClickStrategyStep) {
    AACClickStrategyTouchSynth = 0,
    AACClickStrategyTouchSynthRetap = 1,
    AACClickStrategyResponseChain = 2,
    AACClickStrategySemantic = 3,
};

@interface AACClicker : NSObject

/// YES when an external libTouchSynth.dylib (TSTouchSynthesizer) is loaded in this process.
+ (BOOL)isTouchSynthAvailable;

/// Writes TouchSynth.runtimeDiagnostics() to the plugin log (no-op when TouchSynth is absent).
+ (void)logTouchSynthDiagnostics;

/// Turns on TouchSynth's own verbose logging (NSLog "[TouchSynth] ...") once, when available.
+ (void)enableTouchSynthVerboseLogging;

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
