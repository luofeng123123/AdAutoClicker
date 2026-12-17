#import <Foundation/Foundation.h>

/// Per-app learning store (Sandbox Documents/AdAutoClicker/learn.json).
/// Remembers which click delivery channel worked for a given target signature (UIKit candidate key
/// or OCR text) so the next session tries that channel first instead of walking every strategy.
@interface AACLearning : NSObject

+ (instancetype)shared;

/// Returns the remembered preferred channel for a signature, or nil when unknown.
- (NSString *)preferredChannelForSignature:(NSString *)signature;

/// Records a successful delivery. The channel becomes the preferred one for this signature.
- (void)recordSuccessForSignature:(NSString *)signature channel:(NSString *)channel;

/// Records a failed delivery. Clears the preference when the channel keeps failing.
- (void)recordFailureForSignature:(NSString *)signature channel:(NSString *)channel;

@end
