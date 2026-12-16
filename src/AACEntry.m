#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dispatch/dispatch.h>
#import "AACManager.h"

__attribute__((constructor)) static void AACEntry(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            [[AACManager shared] start];
        }
    });
}
