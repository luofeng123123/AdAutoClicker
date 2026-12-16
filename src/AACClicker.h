#import <UIKit/UIKit.h>

@interface AACClicker : NSObject

/// YES when an external libTouchSynth.dylib (TSTouchSynthesizer) is loaded in this process.
+ (BOOL)isTouchSynthAvailable;

/// Writes TouchSynth.runtimeDiagnostics() to the plugin log (no-op when TouchSynth is absent).
+ (void)logTouchSynthDiagnostics;

/// Dispatches a click on the main thread.
/// clickMode: "auto" (TouchSynth if loaded, otherwise control events), "touchsynth" (same as auto),
///            "control" (always sendActionsForControlEvents:, never TouchSynth).
/// Returns the mechanism actually used: "touchsynth", "control", "gesture", or "" when the click
/// could not be dispatched at all.
+ (NSString *)performClickOnView:(UIView *)view
            allowGestureFallback:(BOOL)allowGestureFallback
                        clickMode:(NSString *)clickMode;

@end
