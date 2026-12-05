#import "FUSettingsListController.h"
#import "FUSettings.h"
#import "FUFaceEngine.h"
#import "FUEnrollmentViewController.h"
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>

@implementation FUSettingsListController {
    NSArray *_builtSpecifiers;
}

#pragma mark - Specifiers

- (NSArray *)specifiers {
    if (!_builtSpecifiers) {
        _builtSpecifiers = [self buildSpecifiers];
    }
    return _builtSpecifiers;
}

- (NSArray *)buildSpecifiers {
    NSMutableArray *specs = [NSMutableArray array];

    // --- Статус ---
    PSSpecifier *statusGroup = [PSSpecifier groupSpecifierWithName:@"Статус"];
    [statusGroup setProperty:@"Пока лицо не добавлено, разблокировка по лицу не работает."
                     forKey:@"footerText"];
    [specs addObject:statusGroup];

    PSSpecifier *status = [PSSpecifier preferenceSpecifierNamed:@"Лицо"
                                                         target:self
                                                            set:NULL
                                                            get:@selector(statusValue:)
                                                         detail:nil
                                                           cell:PSTitleValueCell
                                                           edit:nil];
    [specs addObject:status];

    // --- Добавление лица ---
    PSSpecifier *enrollGroup = [PSSpecifier groupSpecifierWithName:@"Добавление лица"];
    [enrollGroup setProperty:@"Смотрите в камеру и медленно поворачивайте голову. "
                              "Нужно несколько снимков под разными углами."
                     forKey:@"footerText"];
    [specs addObject:enrollGroup];

    PSSpecifier *enroll = [PSSpecifier preferenceSpecifierNamed:@"Добавить лицо"
                                                         target:self
                                                            set:NULL
                                                            get:NULL
                                                         detail:[FUEnrollmentViewController class]
                                                           cell:PSLinkCell
                                                           edit:nil];
    [specs addObject:enroll];

    // --- Распознавание ---
    PSSpecifier *thresholdGroup = [PSSpecifier groupSpecifierWithName:@"Распознавание"];
    [thresholdGroup setProperty:@"Чем выше порог, тем строже проверка. "
                              "Если лицо не распознаётся — уменьшите значение."
                     forKey:@"footerText"];
    [specs addObject:thresholdGroup];

    PSSpecifier *slider = [PSSpecifier preferenceSpecifierNamed:@"Порог совпадения"
                                                         target:self
                                                            set:@selector(setPreferenceValue:specifier:)
                                                            get:@selector(readPreferenceValue:)
                                                         detail:nil
                                                           cell:PSSliderCell
                                                           edit:nil];
    [slider setProperty:@40 forKey:@"min"];
    [slider setProperty:@90 forKey:@"max"];
    [specs addObject:slider];

    // --- Удаление ---
    PSSpecifier *resetGroup = [PSSpecifier groupSpecifierWithName:@"Сброс"];
    [specs addObject:resetGroup];

    PSSpecifier *reset = [PSSpecifier preferenceSpecifierNamed:@"Удалить лицо"
                                                        target:self
                                                           set:NULL
                                                           get:NULL
                                                        detail:nil
                                                          cell:PSButtonCell
                                                          edit:nil];
    reset->action = @selector(confirmReset:);
    reset.buttonAction = @selector(confirmReset:);
    [specs addObject:reset];

    return specs;
}

- (void)refresh {
    [[FUSettings shared] reload];
    _builtSpecifiers = nil;
    [self reloadSpecifiers];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refresh];
}

#pragma mark - Values

- (id)statusValue:(PSSpecifier *)specifier {
    FUSettings *settings = [FUSettings shared];
    if (!settings.hasEnrolledFace) {
        return @"Не добавлено";
    }
    NSUInteger needed = [FUFaceEngine requiredSamples];
    NSUInteger have = settings.sampleCount;
    return [NSString stringWithFormat:@"Добавлено (снимков: %lu из %lu)",
                                      (unsigned long)have, (unsigned long)needed];
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    return @([FUSettings shared].threshold);
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    [FUSettings shared].threshold = [value floatValue];
}

#pragma mark - Actions

- (void)confirmReset:(PSSpecifier *)specifier {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:@"Удалить лицо?"
                                            message:@"Сохранённые данные лица будут стёрты. "
                                                     "Разблокировка по лицу перестанет работать."
                                     preferredStyle:UIAlertControllerStyleAlert];

    [alert addAction:[UIAlertAction actionWithTitle:@"Отмена"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Удалить"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        [[FUFaceEngine shared] reset];
        [weakSelf refresh];
    }]];

    [self presentViewController:alert animated:YES completion:nil];
}

@end
