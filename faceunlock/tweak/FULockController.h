#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Логика локскрина: распознавание лица при появлении экрана блокировки,
/// снятие блокировки с оставлением на локскрине, повтор попытки после свайпа.
@interface FULockController : NSObject

+ (instancetype)shared;

/// Запускает серию попыток распознавания (с камерой).
- (void)startRecognition;
/// Останавливает камеру и попытки.
- (void)stopRecognition;

/// Устройство заблокировалось заново — сбрасывает флаг «разблокировано»,
/// чтобы при следующем показе экрана блокировки распознавание снова работало.
- (void)didLock;

/// YES, если лицо распознано и блокировка снята (но экран остаётся на локскрине).
@property (nonatomic, readonly, getter=isUnlocked) BOOL unlocked;

@end

NS_ASSUME_NONNULL_END
