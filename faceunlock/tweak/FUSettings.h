#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Уведомление Darwin о смене настроек (лицо, порог).
extern NSString *const FUSettingsChangedNotification;

/// Общее хранилище настроек твика. Пишет plist в
/// /var/mobile/Library/Preferences, поэтому данные одинаковы для
/// SpringBoard и Preferences.
@interface FUSettings : NSObject

+ (instancetype)shared;

/// Перечитать plist с диска (вызывается при изменении из другого процесса).
- (void)reload;

@property (nonatomic, readonly) BOOL hasEnrolledFace;
@property (nonatomic, readonly) NSUInteger sampleCount;
/// Порог распознавания, 0..100. По умолчанию 62.
@property (nonatomic) float threshold;

- (nullable NSArray<NSNumber *> *)descriptor;
- (void)saveDescriptor:(NSArray<NSNumber *> *)descriptor sampleCount:(NSUInteger)count;
- (void)reset;

@end

NS_ASSUME_NONNULL_END
