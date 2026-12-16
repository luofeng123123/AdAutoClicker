#import <UIKit/UIKit.h>
#import "AACMatch.h"
#import "AACConfig.h"
#import "AACAdContext.h"

@interface AACMatcher : NSObject
/// Returns a scored candidate, or nil when the control is rejected outright
/// (e.g. its text contains a risky keyword). Caller decides against the threshold.
+ (AACMatch *)evaluateView:(UIView *)view
                    window:(UIWindow *)window
                    config:(AACConfig *)config
                 adContext:(AACAdContext *)adContext;
@end
