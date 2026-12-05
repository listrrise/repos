#import "FUCameraController.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreImage/CoreImage.h>

@interface FUCameraController () <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, strong) AVCaptureSession *session;
@property (nonatomic, strong) AVCaptureVideoDataOutput *output;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) CIContext *ciContext;
@property (nonatomic, assign) BOOL configured;
@property (nonatomic, strong, readwrite, nullable) AVCaptureVideoPreviewLayer *previewLayer;
@end

@implementation FUCameraController

+ (instancetype)shared {
    static FUCameraController *cam;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cam = [[FUCameraController alloc] init];
    });
    return cam;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.listrise.faceunlock.camera", DISPATCH_QUEUE_SERIAL);
        _ciContext = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer : @NO}];
    }
    return self;
}

- (BOOL)isRunning {
    return self.session.isRunning;
}

- (void)start {
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                                 completionHandler:^(BOOL granted) {
            if (granted) {
                dispatch_async(self.queue, ^{ [self startOnQueue]; });
            }
        }];
        return;
    }
    if (status != AVAuthorizationStatusAuthorized) {
        return;
    }
    dispatch_async(self.queue, ^{ [self startOnQueue]; });
}

- (void)startOnQueue {
    [self configureIfNeeded];
    if (self.session && !self.session.isRunning) {
        [self.session startRunning];
    }
}

- (void)stop {
    dispatch_async(self.queue, ^{
        if (self.session.isRunning) {
            [self.session stopRunning];
        }
    });
}

#pragma mark - Preview

- (void)attachPreviewToView:(UIView *)view {
    dispatch_async(self.queue, ^{
        [self configureIfNeeded];
        AVCaptureSession *session = self.session;
        if (!session) return;

        dispatch_async(dispatch_get_main_queue(), ^{
            [self.previewLayer removeFromSuperlayer];

            AVCaptureVideoPreviewLayer *layer = [AVCaptureVideoPreviewLayer layerWithSession:session];
            layer.videoGravity = AVLayerVideoGravityResizeAspectFill;
            layer.frame = view.bounds;
            [view.layer insertSublayer:layer atIndex:0];

            self.previewLayer = layer;
        });
    });
}

- (void)detachPreview {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.previewLayer removeFromSuperlayer];
        self.previewLayer = nil;
    });
}

- (void)configureIfNeeded {
    if (self.configured) return;

    AVCaptureSession *session = [[AVCaptureSession alloc] init];
    if ([session canSetSessionPreset:AVCaptureSessionPreset640x480]) {
        session.sessionPreset = AVCaptureSessionPreset640x480;
    }

    AVCaptureDevice *front = [AVCaptureDevice defaultDeviceWithDeviceType:AVCaptureDeviceTypeBuiltInWideAngleCamera
                                                               mediaType:AVMediaTypeVideo
                                                                position:AVCaptureDevicePositionFront];
    if (!front) return;

    NSError *error = nil;
    AVCaptureDeviceInput *input = [AVCaptureDeviceInput deviceInputWithDevice:front error:&error];
    if (!input || ![session canAddInput:input]) return;
    [session addInput:input];

    AVCaptureVideoDataOutput *output = [[AVCaptureVideoDataOutput alloc] init];
    output.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
    output.alwaysDiscardsLateVideoFrames = YES;
    [output setSampleBufferDelegate:self queue:self.queue];
    if (![session canAddOutput:output]) return;
    [session addOutput:output];

    self.session = session;
    self.output = output;
    self.configured = YES;
}

#pragma mark - AVCaptureVideoDataOutputSampleBufferDelegate

- (void)captureOutput:(AVCaptureOutput *)output
 didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
        fromConnection:(AVCaptureConnection *)connection {

    id<FUCameraControllerDelegate> delegate = self.delegate;
    if (!delegate) return;

    CVImageBufferRef buffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!buffer) return;

    CIImage *ciImage = [CIImage imageWithCVImageBuffer:buffer];
    CGImageRef cgImage = [self.ciContext createCGImage:ciImage fromRect:ciImage.extent];
    if (!cgImage) return;

    UIImage *image = [UIImage imageWithCGImage:cgImage];
    CGImageRelease(cgImage);

    [delegate cameraController:self didCaptureImage:image];
}

@end
