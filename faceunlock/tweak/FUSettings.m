#import "FUSettings.h"
#import <CoreFoundation/CoreFoundation.h>

NSString *const FUSettingsChangedNotification = @"com.listrise.faceunlock.settings-changed";

static NSString *const kFUStorePath     = @"/var/mobile/Library/Preferences/com.listrise.faceunlock.plist";
static NSString *const kDescriptorKey   = @"FUFaceDescriptor";
static NSString *const kSamplesKey      = @"FUFaceSampleCount";
static NSString *const kThresholdKey    = @"FUThreshold";

static void FUSettingsChangedCallback(CFNotificationCenterRef center,
                                      void *observer,
                                      CFStringRef name,
                                      const void *object,
                                      CFDictionaryRef userInfo) {
    // Настройки изменились в другом процессе (Preferences <-> SpringBoard) —
    // перечитываем plist с диска.
    [(__bridge FUSettings *)observer reload];
}

@implementation FUSettings {
    NSMutableDictionary *_store;
}

+ (instancetype)shared {
    static FUSettings *settings;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        settings = [[FUSettings alloc] init];
    });
    return settings;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [self reload];
        // Слушаем изменения из другого процесса.
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        (__bridge const void *)self,
                                        FUSettingsChangedCallback,
                                        CFSTR("com.listrise.faceunlock.settings-changed"),
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    }
    return self;
}

- (void)reload {
    NSMutableDictionary *store = [NSMutableDictionary dictionaryWithContentsOfFile:kFUStorePath];
    _store = store ?: [NSMutableDictionary dictionary];
}

- (void)persist {
    [_store writeToFile:kFUStorePath atomically:YES];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.listrise.faceunlock.settings-changed"),
                                         NULL, NULL, true);
}

- (BOOL)hasEnrolledFace {
    return [self descriptor] != nil;
}

- (NSArray<NSNumber *> *)descriptor {
    NSArray *d = _store[kDescriptorKey];
    if ([d isKindOfClass:[NSArray class]] && d.count > 0) {
        return d;
    }
    return nil;
}

- (NSUInteger)sampleCount {
    return (NSUInteger)[_store[kSamplesKey] integerValue];
}

- (void)saveDescriptor:(NSArray<NSNumber *> *)descriptor sampleCount:(NSUInteger)count {
    _store[kDescriptorKey] = [descriptor copy];
    _store[kSamplesKey] = @(count);
    [self persist];
}

- (void)reset {
    [_store removeObjectForKey:kDescriptorKey];
    [_store removeObjectForKey:kSamplesKey];
    [self persist];
}

- (float)threshold {
    NSNumber *n = _store[kThresholdKey];
    float t = n ? n.floatValue : 62.0f;
    return t;
}

- (void)setThreshold:(float)threshold {
    _store[kThresholdKey] = @(threshold);
    [self persist];
}

@end
