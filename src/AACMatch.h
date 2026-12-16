#import <UIKit/UIKit.h>

@interface AACMatch : NSObject
@property (nonatomic, strong) UIView *view;
@property (nonatomic, assign) CGFloat score;
@property (nonatomic, copy) NSString *reason;
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) NSMutableDictionary *rule; // nil when matched only by generic signals
@end
