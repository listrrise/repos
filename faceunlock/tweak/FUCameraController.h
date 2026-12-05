#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class FUCameraController;
@class AVCaptureVideoPreviewLayer;

@protocol FUCameraControllerDelegate <NSObject>
- (void)cameraController:(FUCameraController *)controller didCaptureImage:(UIImage *)image;
@end

/// Захват кадров с фронтальной камеры (640x480, видео-поток).
@interface FUCameraController : NSObject

+ (instancetype)shared;

@property (nonatomic, weak, nullable) id<FUCameraControllerDelegate> delegate;
@property (nonatomic, readonly, getter=isRunning) BOOL running;

- (void)start;
- (void)stop;

/// Показывает поток с камеры внутри view (используется на экране
/// добавления лица в настройках). Слой добавляется первым, чтобы
/// элементы интерфейса оставались сверху.
- (void)attachPreviewToView:(UIView *)view;
/// Убирает слой превью с экрана.
- (void)detachPreview;
/// Слой превью (nil, пока камера не запущена).
@property (nonatomic, readonly, nullable) AVCaptureVideoPreviewLayer *previewLayer;

@end

NS_ASSUME_NONNULL_END
