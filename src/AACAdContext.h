#import <UIKit/UIKit.h>
#import "AACConfig.h"

/// Heuristic description of how much a window looks like an ad layer. Computed per window on
/// every scan and fed into AACMatcher so skip-button detection does not depend on taught rules.
@interface AACAdContext : NSObject
@property (nonatomic, assign) BOOL isAdLayer;
@property (nonatomic, assign) BOOL hasCTA;        // "立即下载 / 了解更多 / install now ..." call-to-action
@property (nonatomic, assign) BOOL hasAdMark;     // "广告 / 赞助 / Sponsored" label
@property (nonatomic, assign) BOOL hasAdClass;    // ad-SDK-like class name found in the window tree
@property (nonatomic, assign) BOOL hasSkipText;   // "跳过 / 关闭 / Skip / Close" text somewhere in the window
@property (nonatomic, assign) BOOL hasCountdown;  // "跳过 3 / 3s 后跳过 / 3s" style countdown
@property (nonatomic, assign) NSInteger ctaCount;
/// The view that represents the ad layer inside this window: the presented view controller's view
/// when it covers most of the window, otherwise the window itself. Used to avoid scoring unrelated
/// app controls behind an ad that shares the main window.
@property (nonatomic, strong) UIView *focusView;
@property (nonatomic, copy) NSString *summary;
@end

@interface AACAdLayerDetector : NSObject
+ (AACAdContext *)analyzeWindow:(UIWindow *)window config:(AACConfig *)config;
@end
