#import "FUFaceEngine.h"
#import "FUSettings.h"
#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>

// Feature vector length. Enough to be discriminative on a 64x64 crop without
// burning CPU on the A7.
static const NSUInteger kFUVectorLength = 128;
static const NSUInteger kFURequiredSamples = 3;

// Данные лица хранятся через FUSettings (общий plist для SpringBoard и
// Preferences), поэтому ключи здесь не нужны.

@implementation FUFaceEngine {
    NSArray<NSNumber *> *_descriptor;
    double _lastConfidence;
}

static void FUEngineSettingsChanged(CFNotificationCenterRef center,
                                    void *observer,
                                    CFStringRef name,
                                    const void *object,
                                    CFDictionaryRef userInfo) {
    // Лицо добавили или удалили в настройках — перечитываем дескриптор.
    [(__bridge FUFaceEngine *)observer load];
}

+ (instancetype)shared {
    static FUFaceEngine *engine;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        engine = [[FUFaceEngine alloc] init];
    });
    return engine;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [self load];
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        (__bridge const void *)self,
                                        FUEngineSettingsChanged,
                                        CFSTR("com.listrise.faceunlock.settings-changed"),
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }
    return self;
}

#pragma mark - Persistence

- (void)load {
    _descriptor = [[FUSettings shared] descriptor];
    if (_descriptor && _descriptor.count != kFUVectorLength) {
        _descriptor = nil;
    }
}

- (BOOL)hasEnrolledFace {
    return _descriptor != nil;
}

- (double)lastConfidence {
    return _lastConfidence;
}

+ (NSUInteger)requiredSamples {
    return kFURequiredSamples;
}

- (void)reset {
    [[FUSettings shared] reset];
    _descriptor = nil;
}

#pragma mark - Enrollment

- (NSUInteger)addEnrollmentSampleFromImage:(UIImage *)image {
    NSArray<NSNumber *> *sample = [self descriptorForImage:image];
    if (!sample) {
        return 0;
    }

    FUSettings *settings = [FUSettings shared];
    NSUInteger count = settings.sampleCount;

    NSArray<NSNumber *> *accumulated = settings.descriptor;
    NSMutableArray<NSNumber *> *next;
    if (accumulated.count == kFUVectorLength) {
        next = [accumulated mutableCopy];
        // Running average keeps the profile stable across samples.
        for (NSUInteger i = 0; i < kFUVectorLength; i++) {
            double avg = (accumulated[i].doubleValue * count + sample[i].doubleValue) / (double)(count + 1);
            next[i] = @(avg);
        }
    } else {
        next = [sample mutableCopy];
        count = 0;
    }

    count += 1;
    [settings saveDescriptor:[next copy] sampleCount:count];

    _descriptor = [next copy];
    return count;
}

#pragma mark - Recognition

- (FURecognitionResult)recognizeImage:(UIImage *)image {
    if (!_descriptor) {
        return FURecognitionResultNoFace;
    }

    NSArray<NSNumber *> *probe = [self descriptorForImage:image];
    if (!probe) {
        return FURecognitionResultNoFace;
    }

    double distance = [self distanceBetween:probe and:_descriptor];
    // Cosine-like distance mapped to a 0..100 confidence.
    double confidence = MAX(0.0, MIN(100.0, (1.0 - distance) * 100.0));
    _lastConfidence = confidence;

    float threshold = [FUSettings shared].threshold;

    return (confidence >= threshold) ? FURecognitionResultMatch
                                     : FURecognitionResultNoMatch;
}

#pragma mark - Descriptor extraction

/// Convert the image into a normalized feature vector.
/// Returns nil when no face is detected.
- (nullable NSArray<NSNumber *> *)descriptorForImage:(UIImage *)image {
    CGRect faceRect = [self faceRectInImage:image];
    if (CGRectIsEmpty(faceRect)) {
        return nil;
    }

    CGImageRef cgImage = image.CGImage;
    if (!cgImage) {
        return nil;
    }

    CGRect bounds = CGRectMake(0, 0, CGImageGetWidth(cgImage), CGImageGetHeight(cgImage));
    CGRect crop = CGRectIntersection(faceRect, bounds);
    if (CGRectIsEmpty(crop)) {
        crop = bounds;
    }

    CGImageRef cropped = CGImageCreateWithImageInRect(cgImage, crop);
    if (!cropped) {
        return nil;
    }

    NSArray<NSNumber *> *vector = [self vectorFromCGImage:cropped];
    CGImageRelease(cropped);
    return vector;
}

- (CGRect)faceRectInImage:(UIImage *)image {
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) {
        return CGRectNull;
    }

    VNDetectFaceRectanglesRequest *request = [[VNDetectFaceRectanglesRequest alloc] init];
    VNImageRequestHandler *handler =
        [[VNImageRequestHandler alloc] initWithCGImage:cgImage options:@{}];

    NSError *error = nil;
    if (![handler performRequests:@[request] error:&error]) {
        return CGRectNull;
    }

    VNFaceObservation *best = nil;
    CGFloat bestArea = 0;
    for (VNFaceObservation *obs in request.results) {
        CGFloat area = obs.boundingBox.size.width * obs.boundingBox.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = obs;
        }
    }
    if (!best) {
        return CGRectNull;
    }

    // Vision normalizes coordinates to (0..1) with origin at bottom-left.
    CGRect normalized = best.boundingBox;
    CGRect pixel = CGRectMake(normalized.origin.x * CGImageGetWidth(cgImage),
                              normalized.origin.y * CGImageGetHeight(cgImage),
                              normalized.size.width * CGImageGetWidth(cgImage),
                              normalized.size.height * CGImageGetHeight(cgImage));
    return pixel;
}

/// Build a fixed-length feature vector from the face crop using a grid of
/// average luminances plus horizontal/vertical gradient energy. Cheap, stable,
/// and good enough for single-user unlock on 640x480 camera frames.
- (NSArray<NSNumber *> *)vectorFromCGImage:(CGImageRef)cgImage {
    enum { kGrid = 8 }; // 8x8 = 64 luminance cells

    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    size_t width = kGrid * 4;
    size_t height = kGrid * 4;
    uint8_t *pixels = calloc(width * height, sizeof(uint8_t));
    if (!pixels) {
        CGColorSpaceRelease(gray);
        return nil;
    }

    CGContextRef ctx = CGBitmapContextCreate(pixels, width, height, 8, width, gray,
                                             (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    if (!ctx) {
        free(pixels);
        return nil;
    }

    CGContextDrawImage(ctx, CGRectMake(0, 0, width, height), cgImage);
    CGContextRelease(ctx);

    // Luminance cells (64 values).
    NSMutableArray<NSNumber *> *vector = [NSMutableArray arrayWithCapacity:kFUVectorLength];
    double cellAvg[kGrid * kGrid] = {0};
    for (size_t cy = 0; cy < kGrid; cy++) {
        for (size_t cx = 0; cx < kGrid; cx++) {
            double sum = 0;
            for (size_t y = cy * 4; y < cy * 4 + 4; y++) {
                for (size_t x = cx * 4; x < cx * 4 + 4; x++) {
                    sum += pixels[y * width + x];
                }
            }
            cellAvg[cy * kGrid + cx] = sum / 16.0;
        }
    }

    // Normalize against global mean/std so lighting changes matter less.
    double mean = 0;
    for (size_t i = 0; i < kGrid * kGrid; i++) mean += cellAvg[i];
    mean /= (double)(kGrid * kGrid);
    double variance = 0;
    for (size_t i = 0; i < kGrid * kGrid; i++) {
        double d = cellAvg[i] - mean;
        variance += d * d;
    }
    double stddev = sqrt(variance / (double)(kGrid * kGrid));
    if (stddev < 1.0) stddev = 1.0;

    for (size_t i = 0; i < kGrid * kGrid; i++) {
        [vector addObject:@((cellAvg[i] - mean) / stddev)];
    }

    // Gradient features (64 values): horizontal and vertical differences.
    for (size_t cy = 0; cy < kGrid; cy++) {
        for (size_t cx = 0; cx < kGrid; cx++) {
            double gx = 0;
            double gy = 0;
            if (cx + 1 < kGrid) gx = cellAvg[cy * kGrid + (cx + 1)] - cellAvg[cy * kGrid + cx];
            if (cy + 1 < kGrid) gy = cellAvg[(cy + 1) * kGrid + cx] - cellAvg[cy * kGrid + cx];
            [vector addObject:@(gx / stddev)];
            [vector addObject:@(gy / stddev)];
        }
    }

    free(pixels);
    return vector;
}

#pragma mark - Distance

- (double)distanceBetween:(NSArray<NSNumber *> *)a and:(NSArray<NSNumber *> *)b {
    if (a.count != b.count || a.count == 0) {
        return 1.0;
    }

    double dot = 0, na = 0, nb = 0;
    for (NSUInteger i = 0; i < a.count; i++) {
        double va = a[i].doubleValue;
        double vb = b[i].doubleValue;
        dot += va * vb;
        na += va * va;
        nb += vb * vb;
    }
    if (na <= 0 || nb <= 0) {
        return 1.0;
    }

    double cosine = dot / (sqrt(na) * sqrt(nb));
    cosine = MAX(-1.0, MIN(1.0, cosine));
    return 1.0 - cosine; // 0 = identical, up to 2 = opposite
}

@end
