#import <UIKit/UIKit.h>
#import "AACMatch.h"
#import "AACConfig.h"

@interface AACScanner : NSObject
/// Scans all visible app windows (excluding this tweak's own windows) and returns
/// matches sorted by descending score.
- (NSArray<AACMatch *> *)scanWithConfig:(AACConfig *)config;
@end
