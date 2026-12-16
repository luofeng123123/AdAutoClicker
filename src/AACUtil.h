#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Directory used for config / rules / logs inside the HOST app's sandbox.
NSString *AACDataDirectory(void);

/// Normalize button text: strip whitespace, lowercase, collapse digit runs into '#'.
NSString *AACNormalizeText(NSString *text);

/// Text shown by this view/button (title, accessibility label, or short descendant labels).
NSString *AACExtractText(UIView *view);

/// View controller class name owning this view (or empty string).
NSString *AACViewControllerClassForView(UIView *view);

/// Superview chain class names (window subclasses are normalized to "UIWindow").
NSArray<NSString *> *AACAncestorClasses(UIView *view);

/// Frame relative to the window bounds: [x, y, w, h] all in 0..1.
CGRect AACRelativeFrame(UIView *view, UIWindow *window);

/// Visibility check walking up the superview chain.
BOOL AACViewIsVisible(UIView *view);

/// Frontmost visible window that does not belong to this tweak.
UIWindow *AACFrontmostAppWindow(void);

/// YES for system chrome windows (text-effects, keyboard, status bar...) that must never be
/// treated as an ad window or used as a teaching target.
BOOL AACIsSystemChromeWindow(UIWindow *window);

/// Walk up from a hit-tested view to the nearest clickable control/gesture view.
UIView *AACFindClickableAncestor(UIView *view);

#ifdef __cplusplus
}
#endif
