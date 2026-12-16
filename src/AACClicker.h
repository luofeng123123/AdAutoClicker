#import <UIKit/UIKit.h>

@interface AACClicker : NSObject
/// Dispatches a click on the main thread. Returns NO when the click could not be dispatched.
+ (BOOL)clickView:(UIView *)view allowGestureFallback:(BOOL)allowGestureFallback;
@end
