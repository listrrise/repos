#import "FUEnrollmentViewController.h"
#import "FUFaceEngine.h"
#import "FUCameraController.h"
#import <AVFoundation/AVFoundation.h>

// Минимальный интервал между снимками: успевает смениться угол наклона.
static const NSTimeInterval kFUSampleInterval = 0.7;

@interface FUEnrollmentViewController () <FUCameraControllerDelegate>
@property (nonatomic, strong) UIView *previewContainer;
@property (nonatomic, strong) UIView *maskView;
@property (nonatomic, strong) CAShapeLayer *maskLayer;
@property (nonatomic, strong) UILabel *instructionLabel;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong) UIButton *doneButton;
@property (nonatomic, assign) NSTimeInterval lastSampleTime;
@property (nonatomic, assign) BOOL startedEnrollment;
@property (nonatomic, assign) BOOL finished;
@end

@implementation FUEnrollmentViewController

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = [UIColor blackColor];
    self.title = @"Добавление лица";

    _previewContainer = [[UIView alloc] initWithFrame:CGRectZero];
    _previewContainer.clipsToBounds = YES;
    _previewContainer.userInteractionEnabled = NO;
    [self.view addSubview:_previewContainer];

    _maskView = [[UIView alloc] initWithFrame:CGRectZero];
    _maskView.userInteractionEnabled = NO;
    _maskLayer = [CAShapeLayer layer];
    _maskLayer.fillColor = [UIColor colorWithWhite:0.0 alpha:0.6].CGColor;
    _maskLayer.fillRule = kCAFillRuleEvenOdd;
    [_maskView.layer addSublayer:_maskLayer];
    [self.view addSubview:_maskView];

    _instructionLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _instructionLabel.text = @"Наведите лицо в овал";
    _instructionLabel.textColor = [UIColor whiteColor];
    _instructionLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    _instructionLabel.textAlignment = NSTextAlignmentCenter;
    _instructionLabel.numberOfLines = 2;
    [self.view addSubview:_instructionLabel];

    _progressLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _progressLabel.text = @"Медленно поворачивайте голову";
    _progressLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.8];
    _progressLabel.font = [UIFont systemFontOfSize:14];
    _progressLabel.textAlignment = NSTextAlignmentCenter;
    _progressLabel.numberOfLines = 2;
    [self.view addSubview:_progressLabel];

    _cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_cancelButton setTitle:@"Отмена" forState:UIControlStateNormal];
    _cancelButton.titleLabel.font = [UIFont systemFontOfSize:17];
    [_cancelButton addTarget:self
                      action:@selector(cancelTapped)
            forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_cancelButton];

    _doneButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_doneButton setTitle:@"Сохранить" forState:UIControlStateNormal];
    _doneButton.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [_doneButton setTitleColor:[UIColor colorWithRed:0.25 green:0.85 blue:0.45 alpha:1.0]
                      forState:UIControlStateNormal];
    [_doneButton setTitleColor:[UIColor grayColor] forState:UIControlStateDisabled];
    _doneButton.enabled = NO;
    [_doneButton addTarget:self
                    action:@selector(doneTapped)
          forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_doneButton];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGRect bounds = self.view.bounds;
    _previewContainer.frame = bounds;
    _maskView.frame = bounds;

    CGFloat topInset = 20.0;
    if (@available(iOS 11.0, *)) {
        topInset = self.view.safeAreaInsets.top + 16.0;
    }

    CGFloat ovalWidth = MIN(bounds.size.width - 80.0, 250.0);
    CGFloat ovalHeight = ovalWidth * 1.35;
    CGRect oval = CGRectMake((bounds.size.width - ovalWidth) / 2.0,
                             bounds.size.height * 0.42 - ovalHeight / 2.0,
                             ovalWidth,
                             ovalHeight);

    UIBezierPath *path = [UIBezierPath bezierPathWithRect:bounds];
    [path appendPath:[UIBezierPath bezierPathWithOvalInRect:oval]];
    _maskLayer.frame = bounds;
    _maskLayer.path = path.CGPath;

    _instructionLabel.frame = CGRectMake(24.0, topInset,
                                         bounds.size.width - 48.0, 48.0);
    _progressLabel.frame = CGRectMake(24.0, CGRectGetMaxY(oval) + 16.0,
                                      bounds.size.width - 48.0, 44.0);

    CGFloat bottomInset = 20.0;
    if (@available(iOS 11.0, *)) {
        bottomInset = self.view.safeAreaInsets.bottom + 12.0;
    }
    CGFloat barY = bounds.size.height - bottomInset - 44.0;
    _cancelButton.frame = CGRectMake(16.0, barY, 120.0, 44.0);
    _doneButton.frame = CGRectMake(bounds.size.width - 16.0 - 140.0, barY,
                                   140.0, 44.0);

    // Слой превью создаётся асинхронно после запуска камеры.
    [FUCameraController shared].previewLayer.frame = bounds;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];

    AVAuthorizationStatus status =
        [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo];
    if (status == AVAuthorizationStatusDenied ||
        status == AVAuthorizationStatusRestricted) {
        [self showCameraDeniedAlert];
        return;
    }

    [FUCameraController shared].delegate = self;
    [[FUCameraController shared] start];
    [[FUCameraController shared] attachPreviewToView:_previewContainer];
    self.lastSampleTime = 0;
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];

    [FUCameraController shared].delegate = nil;
    [[FUCameraController shared] detachPreview];
    [[FUCameraController shared] stop];
}

#pragma mark - FUCameraControllerDelegate

- (void)cameraController:(FUCameraController *)controller didCaptureImage:(UIImage *)image {
    if (self.finished) return;

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - self.lastSampleTime < kFUSampleInterval) return;
    self.lastSampleTime = now;

    // Первый удачный кадр — начинаем профиль заново, чтобы старые снимки
    // не смешивались с новыми.
    if (!self.startedEnrollment) {
        [[FUFaceEngine shared] reset];
        self.startedEnrollment = YES;
    }

    NSUInteger count = [[FUFaceEngine shared] addEnrollmentSampleFromImage:image];
    if (count == 0) {
        _progressLabel.text = @"Лицо не найдено — держите телефон напротив лица";
        return;
    }

    NSUInteger needed = [FUFaceEngine requiredSamples];
    _progressLabel.text = [NSString stringWithFormat:@"Снимков: %lu из %lu",
                                                       (unsigned long)count,
                                                       (unsigned long)needed];

    if (count >= needed) {
        self.finished = YES;
        _doneButton.enabled = YES;
        _instructionLabel.text = @"Лицо добавлено";
        _progressLabel.text = @"Нажмите «Сохранить»";
    }
}

#pragma mark - Actions

- (void)doneTapped {
    // Профиль уже сохранён последним снимком.
    [self close];
}

- (void)cancelTapped {
    if (self.startedEnrollment) {
        // Не оставляем недособранный профиль.
        [[FUFaceEngine shared] reset];
    }
    [self close];
}

- (void)close {
    if (self.navigationController) {
        [self.navigationController popViewControllerAnimated:YES];
    } else {
        [self dismissViewControllerAnimated:YES completion:nil];
    }
}

- (void)showCameraDeniedAlert {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Нет доступа к камере"
                                            message:@"Разрешите доступ к камере для Preferences "
                                                     "в настройках приватности и попробуйте снова."
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        [self close];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
