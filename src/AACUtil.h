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

/// YES when the view's own text / accessibility label matches one of targetTexts
/// (same rules used by AACScanner: label text, <= 24 chars, normalized contains target).
BOOL AACViewTextMatchesTargets(UIView *view, NSArray *targetTexts);

/// Deepest visible descendant text label matching targetTexts inside a candidate container
/// (e.g. the GDTDLLabel showing "跳过" inside a plain UIView), or `view` itself when none exists.
/// Used to aim synthesized taps at the actual text instead of the container's centre.
UIView *AACTapTargetInView(UIView *view, NSArray *targetTexts);

/// YES when `text` (short, <= 64 chars) matches any regular expression in `patterns`.
/// Patterns are matched case-insensitively; invalid entries are ignored (never throws).
BOOL AACTextMatchesPatterns(NSString *text, NSArray *patterns);

/// Countdown number in strings such as "跳过 5", "5s 后跳过", "跳过广告3", "广告5s" -> 5/3/5; -1 when absent.
NSInteger AACCountdownValue(NSString *text);

#ifdef __cplusplus
}
#endif
