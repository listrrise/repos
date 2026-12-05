// FaceUnlock — Face ID через фронтальную камеру на iPhone 5s (iOS 12).
// Хуки SpringBoard: запуск распознавания при появлении экрана блокировки,
// сброс состояния при повторной блокировке, повтор попытки после свайпа.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "FULockController.h"

#pragma mark - Darwin notifications

// SpringBoard рассылает это уведомление, когда устройство заблокировалось.
static NSString *const kFULockComplete = @"com.apple.springboard.lockcomplete";

static void FUHandleDarwinNotification(CFNotificationCenterRef center,
                                       void *observer,
                                       CFStringRef name,
                                       const void *object,
                                       CFDictionaryRef userInfo) {
    NSString *n = (__bridge NSString *)name;
    if ([n isEqualToString:kFULockComplete]) {
        // Устройство заблокировалось — готовимся к новой сессии распознавания.
        [[FULockController shared] didLock];
    }
}

static void FURegisterDarwinObservers(void) {
    CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(center, NULL, FUHandleDarwinNotification,
                                    (__bridge CFStringRef)kFULockComplete, NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
}

#pragma mark - SpringBoard hooks

// Экран блокировки появился (первый показ или возврат после свайпа).
%hook SBLockScreenViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [[FULockController shared] startRecognition];
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    // Ушли с локскрина (разблокировали или открыли приложение) — гасим камеру.
    [[FULockController shared] stopRecognition];
}

%end

// Менеджер локскрина: фиксируем факт блокировки устройства.
%hook SBLockScreenManager

- (void)_lockScreenViewControllerDidDismiss {
    %orig;
    [[FULockController shared] stopRecognition];
}

%end

#pragma mark - Запуск

%ctor {
    FURegisterDarwinObservers();

    // Первый показ локскрина после загрузки SpringBoard.
    [[NSNotificationCenter defaultCenter] addObserverForName:@"SBLockScreenViewWillAppearNotification"
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        [[FULockController shared] startRecognition];
    }];
}
