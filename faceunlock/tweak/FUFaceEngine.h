#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Result of a single recognition pass.
typedef NS_ENUM(NSInteger, FURecognitionResult) {
    FURecognitionResultMatch = 0,
    FURecognitionResultNoMatch,
    FURecognitionResultNoFace,
};

/// Face enrollment + recognition engine.
///
/// Enrollment: collects several face crops from slightly different angles,
/// reduces them to one floating-point descriptor (perceptual hash style feature
/// vector) and stores it in NSUserDefaults under the app group / standard
/// suite so Preferences and SpringBoard share it.
@interface FUFaceEngine : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL hasEnrolledFace;

/// Human-readable confidence of the last recognition, 0..100.
@property (nonatomic, readonly) double lastConfidence;

/// Remove stored face data.
- (void)reset;

/// Add one enrollment sample. Returns accumulated sample count.
- (NSUInteger)addEnrollmentSampleFromImage:(UIImage *)image;

/// Minimum samples required before the profile is considered usable.
+ (NSUInteger)requiredSamples;

/// Recognize against the enrolled profile. Threshold is configurable via
/// [[NSUserDefaults standardUserDefaults] floatForKey:@"FUThreshold"].
- (FURecognitionResult)recognizeImage:(UIImage *)image;

@end

NS_ASSUME_NONNULL_END
