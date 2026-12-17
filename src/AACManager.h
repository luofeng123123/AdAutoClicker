#import <Foundation/Foundation.h>

@interface AACManager : NSObject
+ (instancetype)shared;
- (void)start;
- (void)recordUserTouch;
- (void)handleThreeFingerPress;
@end
