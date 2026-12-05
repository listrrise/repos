#import "FULockController.h"
#import "FUCameraController.h"
#import "FUFaceEngine.h"
#import "FUSettings.h"
#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>

// Интервал между попытками распознавания, сек.
static const NSTimeInterval kFURetryInterval = 0.5;
// Максимальное время непрерывных попыток за один показ экрана, сек.
static const NSTimeInterval kFUSessionTimeout = 30.0;

@interface FULockController () <FUCameraControllerDelegate>
@property (nonatomic, strong) NSTimer *watchdog;
@property (nonatomic, strong) NSDate *sessionStart;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, assign) BOOL unlocked;
@property (nonatomic, assign) BOOL shouldRetryOnSwipe;
@end

@implementation FULockController

+ (instancetype)shared {
    static FULockController *ctrl;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ctrl = [[FULockController alloc] init];
    });
    return ctrl;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        // Пользователь свайпнул по экрану блокировки — повторить попытку.
        [nc addObserver:self
               selector:@selector(onLockScreenAppeared)
                   name:@"SBLockScreenViewWillAppearNotification"
                 object:nil];
    }
    return self;
}

#pragma mark - Public

- (void)startRecognition {
    if (self.busy || self.unlocked) return;
    if (![FUSettings shared].hasEnrolledFace) return;

    self.busy = YES;
    self.sessionStart = [NSDate date];
    [FUCameraController shared].delegate = self;
    [[FUCameraController shared] start];

    // Страховка: останавливаем сессию по таймауту.
    self.watchdog = [NSTimer scheduledTimerWithTimeInterval:kFUSessionTimeout
                                                     target:self
                                                   selector:@selector(sessionTimedOut)
                                                   userInfo:nil
                                                    repeats:NO];
}

- (void)stopRecognition {
    self.busy = NO;
    self.sessionStart = nil;
    [self.watchdog invalidate];
    self.watchdog = nil;
    [FUCameraController shared].delegate = nil;
    [[FUCameraController shared] stop];
}

- (void)didLock {
    // Устройство заблокировалось заново: сбрасываем все флаги сессии,
    // чтобы при следующем показе локскрина распознавание началось с нуля.
    [self stopRecognition];
    self.unlocked = NO;
    self.busy = NO;
    self.shouldRetryOnSwipe = NO;
}

#pragma mark - Notifications

- (void)onLockScreenAppeared {
    // Экран блокировки показан (в т.ч. после свайпа при неудаче) —
    // пробуем распознать снова.
    if (self.unlocked) return;
    if (self.shouldRetryOnSwipe) {
        self.shouldRetryOnSwipe = NO;
    }
    [self startRecognition];
}

#pragma mark - FUCameraControllerDelegate

- (void)cameraController:(FUCameraController *)controller didCaptureImage:(UIImage *)image {
    if (self.busy == NO) return;

    // Обрабатываем не каждый кадр, а с паузой, чтобы не грузить CPU A7.
    static NSTimeInterval lastProcess = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - lastProcess < kFURetryInterval) return;
    lastProcess = now;

    FUFaceEngine *engine = [FUFaceEngine shared];
    FURecognitionResult result = [engine recognizeImage:image];

    if (result == FURecognitionResultMatch) {
        [self handleSuccess];
    } else if (result == FURecognitionResultNoFace) {
        // Лица в кадре нет — просто ждём следующий кадр.
    } else {
        // Лицо есть, но не совпало. Продолжаем попытки до таймаута —
        // при свайпе экран блокировки появится снова и попытка повторится.
    }
}

#pragma mark - Result

- (void) handleSuccess {
    self.unlocked = YES;
    self.shouldRetryOnSwipe = NO;
    [self stopRecognition];

    // Снимаем блокировку, но остаёмся на экране блокировки:
    // пользователь входит свайпом, как с обычным Face ID после подъёма.
    // Используем приватный API SpringBoard через NSClassFromString,
    // чтобы не линковаться напрямую. Аргументы — int, поэтому вызываем
    // через IMP-каст, а не через performSelector (там были бы объекты).
    Class managerClass = NSClassFromString(@"SBLockScreenManager");
    id manager = [managerClass performSelector:@selector(sharedInstance)];
    SEL finishSel = @selector(_finishUIUnlockFromSource:withOptions:);
    if (manager && [manager respondsToSelector:finishSel]) {
        typedef BOOL (*FUFinishIMP)(id, SEL, NSInteger, id);
        FUFinishIMP imp = (FUFinishIMP)[manager methodForSelector:finishSel];
        imp(manager, finishSel, 12 /* biometric-success source */, nil);
    }

    // Лёгкая вибро-отдача об успехе.
    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);

    // Уведомляем хуки Tweak.x, что можно обновить UI локскрина.
    [[NSNotificationCenter defaultCenter] postNotificationName:@"com.listrise.faceunlock.didUnlock"
                                                        object:nil];
}

- (void)sessionTimedOut {
    [self stopRecognition];
}

@end
