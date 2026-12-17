#import "AACOCR.h"
#import <Vision/Vision.h>
#import <CoreGraphics/CoreGraphics.h>

NSArray<NSDictionary *> *AACRecognizeTextInImage(UIImage *image, NSString **outError) {
    if (![image isKindOfClass:[UIImage class]] || !image.CGImage) {
        if (outError) {
            *outError = @"no image";
        }
        return nil;
    }
    @autoreleasepool {
        VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] init];
        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        request.usesLanguageCorrection = YES;
        request.minimumTextHeight = 0.006f;
        @try {
            request.recognitionLanguages = @[ @"zh-Hans", @"en-US" ];
        } @catch (NSException *exception) {
            // Very old system: fall back to the default language set.
        }
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image.CGImage options:@{}];
        NSError *error = nil;
        BOOL ok = NO;
        @try {
            ok = [handler performRequests:@[ request ] error:&error];
        } @catch (NSException *exception) {
            if (outError) {
                *outError = exception.reason ?: @"Vision threw";
            }
            return nil;
        }
        if (!ok) {
            if (outError) {
                *outError = error.localizedDescription ?: @"Vision failed";
            }
            return nil;
        }
        NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
        for (VNRecognizedTextObservation *observation in request.results) {
            NSArray<VNRecognizedText *> *tops = [observation topCandidates:1];
            VNRecognizedText *candidate = tops.firstObject;
            if (!candidate || candidate.string.length == 0) {
                continue;
            }
            CGRect box = observation.boundingBox;
            CGFloat w = box.size.width;
            CGFloat h = box.size.height;
            if (w <= 0.0 || h <= 0.0) {
                continue;
            }
            CGFloat x = box.origin.x;
            // Vision uses bottom-left origin; flip to top-left to match UIKit screen coordinates.
            CGFloat y = 1.0 - box.origin.y - h;
            [results addObject:@{
                @"text": candidate.string,
                @"confidence": @(candidate.confidence),
                @"x": @(x),
                @"y": @(y),
                @"w": @(w),
                @"h": @(h)
            }];
        }
        return [results copy];
    }
}
