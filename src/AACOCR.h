#import <UIKit/UIKit.h>

/// Vision-based text recognition using the system framework (iOS 13+, no extra dylib).
/// Returns nil on failure (with *outError set). Each element:
///   @{ @"text": NSString, @"confidence": @(float),
///      @"x": @(x), @"y": @(y), @"w": @(w), @"h": @(h) }
/// where x/y/w/h are normalized to the image with origin at the TOP-left (UIKit convention).
/// Safe to call from a background queue.
NSArray<NSDictionary *> *AACRecognizeTextInImage(UIImage *image, NSString **outError);
