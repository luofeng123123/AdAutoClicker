#import <UIKit/UIKit.h>
#import "AACConfig.h"

@class AACOverlay;

@protocol AACOverlayDelegate <NSObject>
- (void)overlay:(AACOverlay *)overlay didCaptureRule:(NSMutableDictionary *)rule;
- (void)overlayDidRequestClearRules:(AACOverlay *)overlay;
@end

/// YES for windows owned by this tweak (floating ball, teaching panel, coordinate grabber).
BOOL AACIsOwnOverlayWindow(UIWindow *window);

@interface AACOverlay : NSObject

- (instancetype)initWithConfig:(AACConfig *)config delegate:(id<AACOverlayDelegate>)delegate;
/// Creates the floating-window UI. Safe to call once on the main thread.
- (void)install;
/// YES while teaching, while the coordinate grabber is open, or while one of our own panels is presented.
- (BOOL)isBusy;
- (void)showToast:(NSString *)text;
/// Raises the floating-ball / teach windows above every visible app window
/// (some splash-ad SDKs use their own UIWindow at UIWindowLevelAlert + N).
- (void)ensureOnTop;

/// Shows the floating ball and (re)starts the auto-hide countdown (ballAutoHideSeconds; <=0 = never hide).
- (void)revealBall;
/// Shows the floating ball for `seconds` (three-finger press reveals it for ballRevealSeconds);
/// passes through to revealBall when seconds <= 0.
- (void)revealBallForSeconds:(NSTimeInterval)seconds;
/// Hides only the floating ball; detection/scanning keeps running. No-op while a menu or the
/// teaching panel is open.
- (void)hideBall;

@end
