#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <notify.h>
#include <objc/runtime.h>
#include <objc/message.h>

// ======================================================================
//  dinalock — экран блокировки в духе iOS 16 для iOS 12:
//   • удержание на локскрине → галерея обоев с кнопкой «Настроить»
//   • настройка часов (стиль/размер/сдвиг)
//   • виджеты под часами (батарея, календарь)
// ======================================================================

// ============================ Настройки ==============================

static NSString *const kDLPrefsPath = @"/var/mobile/Library/Preferences/com.listrise.dinalock.plist";
static NSString *const kDLNotify    = @"com.listrise.dinalock/prefs.changed";

static BOOL      DLEnabled        = YES;
static BOOL      DLLongPress      = YES;
static BOOL      DLClockEnabled   = YES;
static NSInteger DLClockStyle     = 1;    // 0 тонкие, 1 жирные, 2 сериф, 3 моно
static CGFloat   DLClockSize      = 82.0;
static CGFloat   DLClockOffset    = 0.0;
static BOOL      DLWidgetsEnabled = YES;
static BOOL      DLWidgetBattery  = YES;
static BOOL      DLWidgetCalendar = YES;
static CGFloat   DLWidgetsOffset  = 6.0;

// Выбранные обои: либо индекс пресета, либо путь к фото.
static NSInteger  DLWallpaperPreset = -1;
static NSString  *DLWallpaperPath   = nil;

// Ссылка на вью локскрина, чтобы менять обои без обхода всего дерева.
static __weak UIView *gDLLockScreenView = nil;

static void DLRefreshAll(void);
static void DLApplyWallpaperToView(UIView *view);
static void DLRefreshWallpaper(void);
static UIView *DLLockScreenViewFromManager(void);
static void DLRequestSync(void);

static void DLLoadPrefs(void) {
	NSDictionary *p = [NSDictionary dictionaryWithContentsOfFile:kDLPrefsPath];
	if (!p) return;
	if (p[@"Enabled"])        DLEnabled        = [p[@"Enabled"] boolValue];
	if (p[@"LongPress"])      DLLongPress      = [p[@"LongPress"] boolValue];
	if (p[@"ClockEnabled"])   DLClockEnabled   = [p[@"ClockEnabled"] boolValue];
	if (p[@"ClockStyle"])     DLClockStyle     = [p[@"ClockStyle"] integerValue];
	if (p[@"ClockSize"])      DLClockSize      = [p[@"ClockSize"] floatValue];
	if (p[@"ClockOffset"])    DLClockOffset    = [p[@"ClockOffset"] floatValue];
	if (p[@"WidgetsEnabled"]) DLWidgetsEnabled = [p[@"WidgetsEnabled"] boolValue];
	if (p[@"WidgetBattery"])  DLWidgetBattery  = [p[@"WidgetBattery"] boolValue];
	if (p[@"WidgetCalendar"]) DLWidgetCalendar = [p[@"WidgetCalendar"] boolValue];
	if (p[@"WidgetsOffset"])  DLWidgetsOffset  = [p[@"WidgetsOffset"] floatValue];
	if (p[@"WallpaperPreset"]) DLWallpaperPreset = [p[@"WallpaperPreset"] integerValue];
	DLWallpaperPath = p[@"WallpaperPath"];
}

// Сохраняем настройку в тот же домен, который читает панель в Настройках
static void DLSavePref(NSString *key, id value) {
	NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:kDLPrefsPath];
	if (!d) d = [NSMutableDictionary dictionary];
	d[key] = value;
	[d writeToFile:kDLPrefsPath atomically:YES];
	CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
		(__bridge CFStringRef)kDLNotify, NULL, NULL, YES);
}

static void DLPrefsCallback(CFNotificationCenterRef center, void *observer,
		CFStringRef name, const void *object, CFDictionaryRef userInfo) {
	// Darwin-нотификация приходит на произвольном потоке, а глобальные
	// настройки читает main-поток — переносим загрузку целиком на main.
	dispatch_async(dispatch_get_main_queue(), ^{
		DLLoadPrefs();
		DLRefreshAll();
	});
}

// ============================ Хелперы ================================

static NSString *const kDLLogPath = @"/var/mobile/Library/Preferences/com.listrise.dinalock.log";

static void DLLog(NSString *fmt, ...) {
	va_list ap;
	va_start(ap, fmt);
	NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
	va_end(ap);
	NSLog(@"[dinalock] %@", msg);

	static NSDateFormatter *df = nil;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		df = [[NSDateFormatter alloc] init];
		df.dateFormat = @"HH:mm:ss.SSS";
	});
	NSString *line = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:[NSDate date]], msg];

	NSFileManager *fm = [NSFileManager defaultManager];
	if (![fm fileExistsAtPath:kDLLogPath]) {
		[fm createFileAtPath:kDLLogPath contents:nil attributes:nil];
	}
	NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:kDLLogPath];
	if (!fh) return;
	@try {
		[fh seekToEndOfFile];
		[fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
	}
	@catch (__unused NSException *e) {}
	[fh closeFile];
}

static const void *kDLGestureKey  = &kDLGestureKey;
static const void *kDLOrigFontKey = &kDLOrigFontKey;
static const void *kDLWidgetsKey  = &kDLWidgetsKey;
static const void *kDLWallpaperViewKey = &kDLWallpaperViewKey;
static const void *kDLOrigWallpaperKey = &kDLOrigWallpaperKey;

static UIColor *DLColor(unsigned int hex) {
	return [UIColor colorWithRed:((hex >> 16) & 0xFF) / 255.0
	                       green:((hex >> 8) & 0xFF) / 255.0
	                        blue:(hex & 0xFF) / 255.0
	                       alpha:1.0];
}

static UIColor *DLGray(CGFloat a) { return [UIColor colorWithWhite:1.0 alpha:a]; }

// Градиентные обои «как в iOS 16»: два цвета + мягкое свечение сверху
static UIImage *DLGradientImage(CGSize size, CGFloat scale, UIColor *a, UIColor *b) {
	if (size.width < 1 || size.height < 1) return nil;
	UIGraphicsBeginImageContextWithOptions(size, YES, scale);
	CGContextRef ctx = UIGraphicsGetCurrentContext();
	CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

	NSArray *colors = @[(id)a.CGColor, (id)b.CGColor];
	CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, NULL);
	CGContextDrawLinearGradient(ctx, g, CGPointZero, CGPointMake(size.width, size.height), 0);
	CGGradientRelease(g);

	NSArray *glow = @[(id)[UIColor colorWithWhite:1.0 alpha:0.20].CGColor,
	                  (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
	CGGradientRef gg = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)glow, NULL);
	CGPoint c = CGPointMake(size.width * 0.72, size.height * 0.18);
	CGContextDrawRadialGradient(ctx, gg, c, 0, c, size.width * 0.95, 0);
	CGGradientRelease(gg);

	CGColorSpaceRelease(cs);
	UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return img;
}

static UIImage *DLThumbnail(UIImage *img, CGSize maxSize) {
	if (!img) return nil;
	CGFloat s = MIN(maxSize.width / img.size.width, maxSize.height / img.size.height);
	if (s >= 1.0) return img;
	CGSize n = CGSizeMake(MAX(1.0, floor(img.size.width * s)), MAX(1.0, floor(img.size.height * s)));
	UIGraphicsBeginImageContextWithOptions(n, YES, 1.0);
	[img drawInRect:CGRectMake(0, 0, n.width, n.height)];
	UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return out;
}

// Заполняет size с сохранением пропорций (обрезая лишнее) — для обоев.
static UIImage *DLScaleImageToFill(UIImage *img, CGSize size, CGFloat scale) {
	if (!img || size.width < 1 || size.height < 1 || img.size.width < 1 || img.size.height < 1) return nil;
	UIGraphicsBeginImageContextWithOptions(size, YES, scale);
	CGFloat s = MAX(size.width / img.size.width, size.height / img.size.height);
	CGSize d = CGSizeMake(img.size.width * s, img.size.height * s);
	[img drawInRect:CGRectMake((size.width - d.width) / 2.0,
	                           (size.height - d.height) / 2.0,
	                           d.width, d.height)];
	UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return out;
}

static UILabel *DLLabel(NSString *text, CGFloat size, UIColor *color, UIFontWeight weight) {
	UILabel *l = [[UILabel alloc] init];
	l.text = text;
	l.font = [UIFont systemFontOfSize:size weight:weight];
	l.textColor = color;
	l.numberOfLines = 0;
	return l;
}

static void DLAlert(UIViewController *vc, NSString *title, NSString *msg) {
	UIAlertController *a = [UIAlertController alertControllerWithTitle:title
		message:msg preferredStyle:UIAlertControllerStyleAlert];
	[a addAction:[UIAlertAction actionWithTitle:@"Ок" style:UIAlertActionStyleDefault handler:nil]];
	[vc presentViewController:a animated:YES completion:nil];
}

// ============================== Часы =================================

static UIFont *DLClockFont(void) {
	CGFloat size = MAX(24.0, DLClockSize);
	NSString *name = nil;
	switch (DLClockStyle) {
		case 0: name = @"HelveticaNeue-UltraLight"; break;
		case 1: name = @"AvenirNext-DemiBold";      break;
		case 2: name = @"Georgia-Bold";             break;
		case 3: name = @"Menlo-Regular";            break;
		default: name = nil; break;
	}
	UIFont *f = name ? [UIFont fontWithName:name size:size] : nil;
	if (!f) f = [UIFont systemFontOfSize:size weight:UIFontWeightLight];
	return f;
}

static UILabel *DLLargestLabel(UIView *root, UILabel *best) {
	for (UIView *v in root.subviews) {
		if ([v isKindOfClass:[UILabel class]]) {
			UILabel *l = (UILabel *)v;
			if (!best || l.font.pointSize > best.font.pointSize) best = l;
		}
		best = DLLargestLabel(v, best);
	}
	return best;
}

static UILabel *DLTimeLabel(UIView *dateView) {
	UILabel *l = nil;
	@try { l = [dateView valueForKey:@"timeLabel"]; } @catch (NSException *e) { (void)e; }
	if (![l isKindOfClass:[UILabel class]]) l = nil;
	if (!l) l = DLLargestLabel(dateView, nil);
	return l;
}

static BOOL gDLClockBusy = NO;

static void DLApplyClockToDateView(UIView *dateView) {
	if (!dateView || gDLClockBusy) return;
	gDLClockBusy = YES;

	UILabel *time = DLTimeLabel(dateView);
	if (time) {
		UIFont *orig = objc_getAssociatedObject(time, kDLOrigFontKey);
		if (!orig) {
			orig = time.font;
			objc_setAssociatedObject(time, kDLOrigFontKey, orig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		}
		BOOL on = DLEnabled && DLClockEnabled;
		UIFont *want = on ? DLClockFont() : orig;
		if (want && (![time.font.fontName isEqualToString:want.fontName] ||
				fabs(time.font.pointSize - want.pointSize) > 0.05)) {
			time.font = want;
		}
		time.adjustsFontSizeToFitWidth = YES;
		time.minimumScaleFactor = 0.35;
		CGAffineTransform t = CGAffineTransformMakeTranslation(0, on ? DLClockOffset : 0.0);
		if (!CGAffineTransformEqualToTransform(time.transform, t)) time.transform = t;
	}

	gDLClockBusy = NO;
}

// ---- поиск часов без привязки к конкретному имени класса ----
// На разных прошивках контейнер часов называется по-разному, поэтому
// опираемся на имя класса (Date/Clock/Time) + наличие крупной метки.

static BOOL DLViewHasBigLabel(UIView *root) {
	UILabel *l = DLLargestLabel(root, nil);
	return l && l.font.pointSize >= 24.0;
}

static UIView *DLFindClockView(UIView *root, NSInteger depth) {
	if (!root || depth > 16) return nil;
	for (UIView *v in root.subviews) {
		NSString *cn = NSStringFromClass([v class]);
		BOOL nameOK =
			([cn rangeOfString:@"Date"  options:NSCaseInsensitiveSearch].location != NSNotFound) ||
			([cn rangeOfString:@"Clock" options:NSCaseInsensitiveSearch].location != NSNotFound) ||
			([cn rangeOfString:@"Time"  options:NSCaseInsensitiveSearch].location != NSNotFound);
		if (nameOK && DLViewHasBigLabel(v)) {
			UIView *deeper = DLFindClockView(v, depth + 1);
			return deeper ?: v;
		}
		UIView *found = DLFindClockView(v, depth + 1);
		if (found) return found;
	}
	return nil;
}

static void DLCollectBigLabels(UIView *root, UIView *ref, CGFloat maxY, UILabel **best) {
	for (UIView *v in root.subviews) {
		if ([v isKindOfClass:[UILabel class]]) {
			UILabel *l = (UILabel *)v;
			CGRect r = [l convertRect:l.bounds toView:ref];
			if (CGRectGetMidY(r) < maxY && l.font.pointSize > (*best).font.pointSize) *best = l;
		}
		DLCollectBigLabels(v, ref, maxY, best);
	}
}

// Если класс не опознан — берём самую крупную метку в верхней части экрана.
static UIView *DLClockViewForLock(UIView *lockView) {
	if (!lockView) return nil;
	UIView *v = DLFindClockView(lockView, 0);
	if (v) return v;

	UILabel *best = nil;
	CGFloat maxY = CGRectGetHeight(lockView.bounds) * 0.55;
	DLCollectBigLabels(lockView, lockView, maxY, &best);
	if (best && best.font.pointSize >= 28.0) return best.superview ?: best;
	return nil;
}

// ======================= Виджеты под часами ==========================

@interface DLWidgetCard : UIView
@property (nonatomic, strong) UILabel *iconLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *valueLabel;
- (instancetype)initWithIcon:(NSString *)icon title:(NSString *)title;
- (void)setValue:(NSString *)value;
@end

@implementation DLWidgetCard

- (instancetype)initWithIcon:(NSString *)icon title:(NSString *)title {
	self = [super initWithFrame:CGRectZero];
	if (self) {
		self.layer.cornerRadius = 16.0;
		self.clipsToBounds = YES;

		UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:
			[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
		blur.frame = self.bounds;
		blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[self addSubview:blur];

		_iconLabel = DLLabel(icon, 14.0, DLGray(0.9), UIFontWeightRegular);
		[self addSubview:_iconLabel];

		_titleLabel = DLLabel([title uppercaseString], 9.0, DLGray(0.55), UIFontWeightSemibold);
		[self addSubview:_titleLabel];

		_valueLabel = DLLabel(@"—", 16.0, [UIColor whiteColor], UIFontWeightSemibold);
		_valueLabel.numberOfLines = 2;
		_valueLabel.minimumScaleFactor = 0.7;
		_valueLabel.adjustsFontSizeToFitWidth = YES;
		[self addSubview:_valueLabel];
	}
	return self;
}

- (void)setValue:(NSString *)value {
	_valueLabel.text = value ?: @"—";
}

- (void)layoutSubviews {
	[super layoutSubviews];
	CGFloat w = self.bounds.size.width;
	_iconLabel.frame = CGRectMake(13.0, 12.0, 20.0, 18.0);
	_titleLabel.frame = CGRectMake(36.0, 14.0, w - 48.0, 14.0);
	_valueLabel.frame = CGRectMake(13.0, 36.0, w - 26.0, 30.0);
}

@end

@interface DLWidgetsView : UIView
- (void)refresh;
@end

@implementation DLWidgetsView {
	DLWidgetCard *_batteryCard;
	DLWidgetCard *_calendarCard;
}

- (instancetype)initWithFrame:(CGRect)frame {
	self = [super initWithFrame:frame];
	if (self) {
		self.userInteractionEnabled = NO;
		_batteryCard  = [[DLWidgetCard alloc] initWithIcon:@"🔋" title:@"Батарея"];
		_calendarCard = [[DLWidgetCard alloc] initWithIcon:@"📅" title:@"Календарь"];
		[self addSubview:_batteryCard];
		[self addSubview:_calendarCard];

		[UIDevice currentDevice].batteryMonitoringEnabled = YES;
		NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
		[nc addObserver:self selector:@selector(onNotify:)
			name:UIDeviceBatteryLevelDidChangeNotification object:nil];
		[nc addObserver:self selector:@selector(onNotify:)
			name:UIDeviceBatteryStateDidChangeNotification object:nil];
		[nc addObserver:self selector:@selector(onNotify:)
			name:UIApplicationSignificantTimeChangeNotification object:nil];
		[nc addObserver:self selector:@selector(onNotify:)
			name:NSCalendarDayChangedNotification object:nil];

		[self refresh];
	}
	return self;
}

- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)onNotify:(NSNotification *)note {
	[self refresh];
}

- (void)refreshBattery {
	float level = [UIDevice currentDevice].batteryLevel;
	UIDeviceBatteryState st = [UIDevice currentDevice].batteryState;
	NSString *v;
	if (level < 0) {
		v = @"—";
	} else {
		v = [NSString stringWithFormat:@"%.0f%%", level * 100.0];
	}
	if (st == UIDeviceBatteryStateCharging || st == UIDeviceBatteryStateFull) {
		v = [v stringByAppendingString:@" ⚡"];
	}
	[_batteryCard setValue:v];
}

- (void)refreshCalendar {
	_batteryCard.hidden = !(DLWidgetBattery);
	_calendarCard.hidden = !(DLWidgetCalendar);
	if (!DLWidgetCalendar) return;

	// Никакого EventKit: у SpringBoard нет доступа к календарю, а
	// обращение к EKEventStore может убить процесс через TCC.
	NSDateFormatter *df = [[NSDateFormatter alloc] init];
	df.locale = [NSLocale localeWithLocaleIdentifier:@"ru_RU"];
	df.dateFormat = @"EEEE, d MMMM";
	NSString *s = [df stringFromDate:[NSDate date]];
	if (s.length > 0) {
		s = [[[s substringToIndex:1] uppercaseString] stringByAppendingString:[s substringFromIndex:1]];
	}
	[_calendarCard setValue:s];
}

- (void)refresh {
	[self refreshBattery];
	[self refreshCalendar];
	[self setNeedsLayout];
}

- (void)layoutSubviews {
	[super layoutSubviews];
	CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
	CGFloat gap = 8.0;
	BOOL b = DLWidgetBattery, c = DLWidgetCalendar;
	_batteryCard.hidden = !b;
	_calendarCard.hidden = !c;

	if (b && c) {
		CGFloat cw = (w - gap) / 2.0;
		_batteryCard.frame  = CGRectMake(0, 0, cw, h);
		_calendarCard.frame = CGRectMake(cw + gap, 0, cw, h);
	} else if (b) {
		_batteryCard.frame = CGRectMake(0, 0, w, h);
	} else if (c) {
		_calendarCard.frame = CGRectMake(0, 0, w, h);
	}
}

@end

@interface DLWidgetsController : NSObject
+ (instancetype)shared;
- (void)layoutForLockView:(UIView *)lockView;
- (void)removeForLockView:(UIView *)lockView;
- (void)refreshAll;
@end

@implementation DLWidgetsController {
	NSHashTable *_lockViews;
}

+ (instancetype)shared {
	static DLWidgetsController *c;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ c = [[DLWidgetsController alloc] init]; });
	return c;
}

- (instancetype)init {
	self = [super init];
	if (self) _lockViews = [NSHashTable weakObjectsHashTable];
	return self;
}

// Виджеты кладём прямо во вью локскрина и позиционируем по реальному
// кадру часов — не зависим от того, как называется их контейнер.
- (void)layoutForLockView:(UIView *)lockView {
	if (!lockView) return;
	[_lockViews addObject:lockView];

	BOOL on = DLEnabled && DLWidgetsEnabled && (DLWidgetBattery || DLWidgetCalendar);
	DLWidgetsView *wv = objc_getAssociatedObject(lockView, kDLWidgetsKey);

	if (!on) {
		if (wv) {
			[wv removeFromSuperview];
			objc_setAssociatedObject(lockView, kDLWidgetsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		}
		return;
	}

	UIView *clock = DLClockViewForLock(lockView);
	if (!clock) {
		if (wv) wv.hidden = YES;
		return;
	}

	if (!wv) {
		wv = [[DLWidgetsView alloc] initWithFrame:CGRectZero];
		objc_setAssociatedObject(lockView, kDLWidgetsKey, wv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[lockView addSubview:wv];
	}

	// Если нашли только метку времени — берём её компактный контейнер,
	// чтобы виджеты встали ниже строки с датой, а не поверх неё.
	UIView *anchor = clock;
	if ([clock isKindOfClass:[UILabel class]] && clock.superview) {
		UIView *sup = clock.superview;
		if (CGRectGetHeight(sup.bounds) < CGRectGetHeight(lockView.bounds) * 0.5) anchor = sup;
	}
	CGRect cf = [anchor convertRect:anchor.bounds toView:lockView];
	CGFloat hostW = CGRectGetWidth(lockView.bounds);
	if (hostW < 1.0) hostW = [UIScreen mainScreen].bounds.size.width;
	CGFloat width = MIN(hostW - 44.0, 348.0);
	if (width < 120.0) width = MAX(120.0, hostW - 24.0);
	CGFloat y = CGRectGetMaxY(cf) + DLWidgetsOffset;
	CGRect f = CGRectMake((hostW - width) / 2.0, y, width, 72.0);
	if (!CGRectEqualToRect(wv.frame, f)) wv.frame = f;
	if (wv.hidden) wv.hidden = NO;
}

- (void)removeForLockView:(UIView *)lockView {
	if (!lockView) return;
	DLWidgetsView *wv = objc_getAssociatedObject(lockView, kDLWidgetsKey);
	if (wv) {
		[wv removeFromSuperview];
		objc_setAssociatedObject(lockView, kDLWidgetsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}
}

- (void)refreshAll {
	NSArray *views = [_lockViews allObjects];
	if (views.count == 0) {
		UIView *lv = gDLLockScreenView ?: DLLockScreenViewFromManager();
		if (lv) views = @[lv];
	}
	if (views.count == 0) return;

	for (UIView *v in views) {
		if (!v.window) continue;
		UIView *clock = DLClockViewForLock(v);
		if (clock) DLApplyClockToDateView(clock);
		[self layoutForLockView:v];
		DLWidgetsView *wv = objc_getAssociatedObject(v, kDLWidgetsKey);
		[wv refresh];
	}
}

@end

static void DLRefreshAll(void) {
	[[DLWidgetsController shared] refreshAll];
	DLRefreshWallpaper();
}

// ============================ Обои ===================================

// Пресеты — обычные градиенты, рисуются на месте (без файлов и сети).
static NSArray<NSDictionary *> *DLPresets(void) {
	return @[
		@{@"name": @"Ночь",    @"a": DLColor(0x0B1026), @"b": DLColor(0x2B5876)},
		@{@"name": @"Закат",   @"a": DLColor(0xFF512F), @"b": DLColor(0xDD2476)},
		@{@"name": @"Океан",   @"a": DLColor(0x2193B0), @"b": DLColor(0x6DD5ED)},
		@{@"name": @"Лаванда", @"a": DLColor(0x654EA3), @"b": DLColor(0xEAAFC8)},
		@{@"name": @"Мята",    @"a": DLColor(0x11998E), @"b": DLColor(0x38EF7D)},
		@{@"name": @"Графит",  @"a": DLColor(0x232526), @"b": DLColor(0x414345)},
		@{@"name": @"Роза",    @"a": DLColor(0xEE9CA7), @"b": DLColor(0xFFDDE1)},
		@{@"name": @"Изумруд", @"a": DLColor(0x003973), @"b": DLColor(0xE5E5BE)},
		@{@"name": @"Песок",   @"a": DLColor(0xF7971E), @"b": DLColor(0xFFD200)},
		@{@"name": @"Космос",  @"a": DLColor(0x000000), @"b": DLColor(0x434343)},
	];
}

// ---------- выбранные обои (своя картинка поверх системных) ----------

static UIImage    *gDLWallpaperCache = nil;
static NSString   *gDLWallpaperCacheKey = nil;
static CGSize      gDLWallpaperCacheSize = {0, 0};
static CGFloat     gDLWallpaperCacheScale = 0.0;

static NSString *DLWallpaperSelectionKey(void) {
	if (DLWallpaperPath.length) return [@"p:" stringByAppendingString:DLWallpaperPath];
	if (DLWallpaperPreset >= 0) return [NSString stringWithFormat:@"g:%ld", (long)DLWallpaperPreset];
	return nil;
}

static void DLInvalidateWallpaperCache(void) {
	gDLWallpaperCache = nil;
	gDLWallpaperCacheKey = nil;
	gDLWallpaperCacheSize = CGSizeZero;
	gDLWallpaperCacheScale = 0.0;
}

static UIImage *DLCurrentWallpaperImage(CGSize size, CGFloat scale) {
	NSString *key = DLWallpaperSelectionKey();
	if (!key) return nil;
	if (gDLWallpaperCache && [gDLWallpaperCacheKey isEqualToString:key] &&
	    CGSizeEqualToSize(gDLWallpaperCacheSize, size) &&
	    fabs(gDLWallpaperCacheScale - scale) < 0.01) {
		return gDLWallpaperCache;
	}

	UIImage *img = nil;
	if (DLWallpaperPath.length) {
		UIImage *full = [UIImage imageWithContentsOfFile:DLWallpaperPath];
		img = DLScaleImageToFill(full, size, scale);
	} else {
		NSArray *presets = DLPresets();
		if (DLWallpaperPreset >= 0 && DLWallpaperPreset < (NSInteger)presets.count) {
			NSDictionary *d = presets[DLWallpaperPreset];
			img = DLGradientImage(size, scale, d[@"a"], d[@"b"]);
		}
	}

	gDLWallpaperCache = img;
	gDLWallpaperCacheKey = key;
	gDLWallpaperCacheSize = size;
	gDLWallpaperCacheScale = scale;
	return img;
}

// Ставим картинку в самый низ вью локскрина: над её фоном, но под
// часами, уведомлениями и остальным содержимым. Системные вью обоев
// не трогаем — на iOS 12 их картинка часто лежит в невидимом/нулевом
// контейнере, из-за чего подмена не давала видимого результата.
static void DLApplyWallpaperToView(UIView *view) {
	if (!view) return;
	UIView *host = view;
	UIImageView *iv = objc_getAssociatedObject(host, kDLWallpaperViewKey);

	BOOL want = DLEnabled && (DLWallpaperSelectionKey() != nil);
	CGSize size = host.bounds.size;
	if (size.width < 1 || size.height < 1) size = [UIScreen mainScreen].bounds.size;
	UIImage *img = want ? DLCurrentWallpaperImage(size, [UIScreen mainScreen].scale) : nil;

	if (!img) {
		if (iv) {
			[iv removeFromSuperview];
			objc_setAssociatedObject(host, kDLWallpaperViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		}
		return;
	}

	if (!iv) {
		iv = [[UIImageView alloc] initWithFrame:host.bounds];
		iv.contentMode = UIViewContentModeScaleAspectFill;
		iv.clipsToBounds = YES;
		iv.userInteractionEnabled = NO;
		iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		objc_setAssociatedObject(host, kDLWallpaperViewKey, iv, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	}

	if (iv.superview != host) {
		[host insertSubview:iv atIndex:0];
	} else if ([host.subviews firstObject] != iv) {
		[host sendSubviewToBack:iv];
	}
	if (iv.image != img) iv.image = img;
	if (!CGRectEqualToRect(iv.frame, host.bounds)) iv.frame = host.bounds;
}

static void DLRefreshWallpaper(void) {
	// Только по уже известной вью локскрина: лишний дёргань приватного
	// менеджера из фона (например, при смене настроек) не нужен.
	DLApplyWallpaperToView(gDLLockScreenView);
}

// Только запоминаем вью. Менять иерархию прямо из layoutSubviews нельзя —
// это и было самой вероятной причиной падения SpringBoard в safe mode.
static void DLNoteLockScreenView(UIView *v) {
	if (v) gDLLockScreenView = v;
}

// ---- доступ к SpringBoard без привязки к приватным заголовкам ----

static id DLSBLockScreenManager(void) {
	static Class cls = Nil;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ cls = NSClassFromString(@"SBLockScreenManager"); });
	if (!cls || ![cls respondsToSelector:@selector(sharedInstance)]) return nil;
	return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
}

// Вью локскрина через менеджер: работает, даже если наши хуки на
// SBLockScreenViewController не сработали (другое имя класса и т.п.).
static UIView *DLLockScreenViewFromManager(void) {
	id m = DLSBLockScreenManager();
	if (!m) return nil;

	id vc = nil;
	SEL sel = NSSelectorFromString(@"lockScreenViewController");
	if ([m respondsToSelector:sel]) {
		vc = ((id (*)(id, SEL))objc_msgSend)(m, sel);
	}
	if (!vc) {
		@try { vc = [m valueForKey:@"lockScreenViewController"]; }
		@catch (__unused NSException *e) { vc = nil; }
	}
	if (![vc isKindOfClass:[UIViewController class]]) return nil;
	return ((UIViewController *)vc).view;
}

// Второй путь: ищем контроллер локскрина в дереве окон. Нужен, если в
// SBLockScreenManager нет ожидаемого селектора (нестандартная сборка).
static UIView *DLSearchVCTree(UIViewController *vc, NSInteger depth) {
	if (!vc || depth > 8) return nil;
	NSString *cn = NSStringFromClass([vc class]);
	if ([cn rangeOfString:@"LockScreen" options:NSCaseInsensitiveSearch].location != NSNotFound) {
		return vc.isViewLoaded ? vc.view : nil;
	}
	for (UIViewController *c in vc.childViewControllers) {
		UIView *v = DLSearchVCTree(c, depth + 1);
		if (v) return v;
	}
	return DLSearchVCTree(vc.presentedViewController, depth + 1);
}

static UIView *DLFindLockScreenView(void) {
	UIView *v = DLLockScreenViewFromManager();
	if (v && v.window && !v.hidden && v.alpha > 0.01) return v;

	for (UIWindow *w in [UIApplication sharedApplication].windows) {
		UIView *found = DLSearchVCTree(w.rootViewController, 0);
		if (found && found.window == w && !found.hidden && found.alpha > 0.01) return found;
	}
	return v;
}

// Реально ли сейчас показан локскрин (а не домашний экран).
static BOOL DLLockScreenIsShowing(void) {
	id m = DLSBLockScreenManager();
	BOOL answered = NO;
	BOOL locked = NO;
	if (m) {
		if ([m respondsToSelector:@selector(isUILocked)]) {
			answered = YES;
			locked = ((BOOL (*)(id, SEL))objc_msgSend)(m, @selector(isUILocked));
		} else if ([m respondsToSelector:@selector(isLocked)]) {
			answered = YES;
			locked = ((BOOL (*)(id, SEL))objc_msgSend)(m, @selector(isLocked));
		} else if ([m respondsToSelector:@selector(isLockScreenVisible)]) {
			answered = YES;
			locked = ((BOOL (*)(id, SEL))objc_msgSend)(m, @selector(isLockScreenVisible));
		}
	}
	// Если менеджер отвечает — доверяем ему. Скан дерева окон только как
	// запасной путь: на разблокированном экране вью локскрина может ещё
	// висеть в иерархии, и по ней легко открыть галерею с домашнего экрана.
	if (answered) return locked;

	UIView *v = DLFindLockScreenView();
	return v != nil && v.window != nil && !v.hidden && v.alpha > 0.01;
}

// ===================== Окно-оверлей поверх локскрина =================

@interface DLOverlay : NSObject
+ (instancetype)shared;
- (void)open;
- (void)close;
- (BOOL)isOpen;
@end

@interface DLWallpaperGalleryController : UIViewController <UICollectionViewDataSource, UICollectionViewDelegate>
@end

@interface DLCustomizeController : UIViewController
@end

@interface DLOverlayWindow : UIWindow
@end

@implementation DLOverlayWindow
// Не перехватываем клавиатуру/статус-бар у системных окон
- (BOOL)_canBecomeKeyWindow { return NO; }
@end

@implementation DLOverlay {
	UIWindow *_window;
	DLWallpaperGalleryController *_gallery;
}

+ (instancetype)shared {
	static DLOverlay *o;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ o = [[DLOverlay alloc] init]; });
	return o;
}

- (BOOL)isOpen { return _window != nil; }

- (void)open {
	if (_window) return;
	if (!DLEnabled) return;

	_gallery = [[DLWallpaperGalleryController alloc] init];
	UIWindow *w = [[DLOverlayWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
	w.rootViewController = _gallery;
	w.windowLevel = UIWindowLevelAlert + 10;
	w.backgroundColor = [UIColor blackColor];
	w.hidden = NO;
	_window = w;

	// Появление «как в iOS 16»: лёгкий зум + затухание.
	// Окно не делаем key — иначе локскрин может потерять фокус.
	_gallery.view.alpha = 0.0;
	_gallery.view.transform = CGAffineTransformMakeScale(0.96, 0.96);
	[UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseOut
		animations:^{
			self->_gallery.view.alpha = 1.0;
			self->_gallery.view.transform = CGAffineTransformIdentity;
		} completion:nil];
}

- (void)close {
	UIWindow *w = _window;
	if (!w) return;
	// Окно снимаем только после анимации: иначе повторный удар по
	// локскрину создаёт второе окно поверх ещё не исчезнувшего.
	_gallery = nil;

	[UIView animateWithDuration:0.18 animations:^{
		w.alpha = 0.0;
	} completion:^(BOOL finished) {
		w.hidden = YES;
		w.rootViewController = nil;
		w.alpha = 1.0;
		if (self->_window == w) self->_window = nil;
	}];
}

@end

// ========================== Ячейка галереи ===========================

@interface DLWallpaperCell : UICollectionViewCell
@property (nonatomic, strong) UIImageView *thumb;
@property (nonatomic, strong) UILabel *caption;
- (void)setPicked:(BOOL)picked;
@end

@implementation DLWallpaperCell

- (instancetype)initWithFrame:(CGRect)frame {
	self = [super initWithFrame:frame];
	if (self) {
		_thumb = [[UIImageView alloc] init];
		_thumb.contentMode = UIViewContentModeScaleAspectFill;
		_thumb.clipsToBounds = YES;
		_thumb.layer.cornerRadius = 14.0;
		_thumb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
		[self.contentView addSubview:_thumb];

		_caption = DLLabel(@"", 11.0, DLGray(0.65), UIFontWeightMedium);
		_caption.textAlignment = NSTextAlignmentCenter;
		_caption.numberOfLines = 1;
		[self.contentView addSubview:_caption];
	}
	return self;
}

- (void)layoutSubviews {
	[super layoutSubviews];
	CGFloat w = self.contentView.bounds.size.width;
	CGFloat h = self.contentView.bounds.size.height;
	_thumb.frame = CGRectMake(0, 0, w, MAX(1.0, h - 20.0));
	_caption.frame = CGRectMake(0, h - 16.0, w, 14.0);
}

- (void)setPicked:(BOOL)picked {
	self.thumb.layer.borderWidth = picked ? 3.0 : 0.0;
	self.thumb.layer.borderColor = [UIColor whiteColor].CGColor;
}

- (void)prepareForReuse {
	[super prepareForReuse];
	self.thumb.image = nil;
	self.caption.text = @"";
	[self setPicked:NO];
}

@end

// ========================= Галерея обоев =============================

@implementation DLWallpaperGalleryController {
	NSMutableArray<NSMutableDictionary *> *_items;
	NSCache *_cache;
	UICollectionView *_cv;
	UICollectionViewFlowLayout *_flow;
	UIView *_header;
	UILabel *_title;
	UIButton *_closeBtn;
	UIView *_bottom;
	UIButton *_customizeBtn;
	UIButton *_applyBtn;
	UIImageView *_bgView;
	UIView *_dim;
	NSInteger _selected;
	BOOL _loadingPhotos;
}

- (instancetype)init {
	self = [super init];
	if (self) {
		_items = [NSMutableArray array];
		_cache = [[NSCache alloc] init];
		_cache.countLimit = 80;
		for (NSDictionary *d in DLPresets()) {
			[_items addObject:[@{@"name": d[@"name"], @"a": d[@"a"], @"b": d[@"b"]} mutableCopy]];
		}
		_selected = 0;
		if (DLWallpaperPreset >= 0 && DLWallpaperPreset < (NSInteger)_items.count) {
			_selected = DLWallpaperPreset;
		}
	}
	return self;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = [UIColor blackColor];

	// Фон «как в iOS 16»: текущие обои под тёмной вуалью.
	UIImage *bg = DLCurrentWallpaperImage(self.view.bounds.size, [UIScreen mainScreen].scale);
	if (bg) {
		_bgView = [[UIImageView alloc] initWithImage:bg];
		_bgView.contentMode = UIViewContentModeScaleAspectFill;
		_bgView.clipsToBounds = YES;
		_bgView.userInteractionEnabled = NO;
		_bgView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
		[self.view addSubview:_bgView];
	}
	_dim = [[UIView alloc] init];
	_dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.62];
	_dim.userInteractionEnabled = NO;
	_dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	[self.view addSubview:_dim];

	_header = [[UIView alloc] init];
	[self.view addSubview:_header];

	_title = DLLabel(@"Обои", 22.0, [UIColor whiteColor], UIFontWeightBold);
	[_header addSubview:_title];

	_closeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
	[_closeBtn setTitle:@"✕" forState:UIControlStateNormal];
	_closeBtn.titleLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightSemibold];
	[_closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
	_closeBtn.backgroundColor = DLGray(0.14);
	_closeBtn.layer.cornerRadius = 18.0;
	[_closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
	[_header addSubview:_closeBtn];

	_flow = [[UICollectionViewFlowLayout alloc] init];
	_flow.minimumLineSpacing = 12.0;
	_flow.minimumInteritemSpacing = 12.0;
	_flow.sectionInset = UIEdgeInsetsMake(8, 20, 24, 20);

	_cv = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:_flow];
	_cv.backgroundColor = [UIColor clearColor];
	_cv.showsVerticalScrollIndicator = NO;
	_cv.dataSource = self;
	_cv.delegate = self;
	[_cv registerClass:[DLWallpaperCell class] forCellWithReuseIdentifier:@"wp"];
	[self.view addSubview:_cv];

	_bottom = [[UIView alloc] init];
	[self.view addSubview:_bottom];

	_customizeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
	[_customizeBtn setTitle:@"Настроить" forState:UIControlStateNormal];
	[_customizeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
	_customizeBtn.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
	_customizeBtn.backgroundColor = DLGray(0.16);
	_customizeBtn.layer.cornerRadius = 24.0;
	[_customizeBtn addTarget:self action:@selector(customizeTapped) forControlEvents:UIControlEventTouchUpInside];
	[_bottom addSubview:_customizeBtn];

	_applyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
	[_applyBtn setTitle:@"Установить" forState:UIControlStateNormal];
	[_applyBtn setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
	_applyBtn.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
	_applyBtn.backgroundColor = [UIColor whiteColor];
	_applyBtn.layer.cornerRadius = 24.0;
	[_applyBtn addTarget:self action:@selector(applyTapped) forControlEvents:UIControlEventTouchUpInside];
	[_bottom addSubview:_applyBtn];

	[self loadPhotos];
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	CGFloat W = self.view.bounds.size.width;
	CGFloat H = self.view.bounds.size.height;
	_bgView.frame = self.view.bounds;
	_dim.frame = self.view.bounds;
	UIEdgeInsets safe = UIEdgeInsetsZero;
	if (@available(iOS 11.0, *)) safe = self.view.safeAreaInsets;

	CGFloat headerH = safe.top + 56.0;
	_header.frame = CGRectMake(0, 0, W, headerH);
	_title.frame = CGRectMake(20.0, safe.top + 10.0, W - 90.0, 34.0);
	_closeBtn.frame = CGRectMake(W - 20.0 - 36.0, safe.top + 11.0, 36.0, 36.0);

	CGFloat btnH = 48.0;
	CGFloat bottomH = btnH + 24.0 + safe.bottom;
	_bottom.frame = CGRectMake(0, H - bottomH, W, bottomH);

	CGFloat leftW = floor((W - 40.0 - 10.0) * 0.42);
	_customizeBtn.frame = CGRectMake(20.0, 12.0, leftW, btnH);
	_applyBtn.frame = CGRectMake(20.0 + leftW + 10.0, 12.0, W - 40.0 - leftW - 10.0, btnH);

	CGFloat top = CGRectGetMaxY(_header.frame);
	_cv.frame = CGRectMake(0, top, W, CGRectGetMinY(_bottom.frame) - top);
	CGFloat itemW = floor((W - 40.0 - 12.0) / 2.0);
	CGSize itemSize = CGSizeMake(itemW, floor(itemW * 1.62) + 20.0);
	if (!CGSizeEqualToSize(_flow.itemSize, itemSize)) {
		_flow.itemSize = itemSize;
		[_flow invalidateLayout];
	}
}

// ---------- данные ----------

- (void)loadPhotos {
	if (_loadingPhotos) return;
	_loadingPhotos = YES;

	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
		NSFileManager *fm = [NSFileManager defaultManager];
		NSString *root = @"/var/mobile/Media/DCIM";
		NSDirectoryEnumerator *en = [fm enumeratorAtPath:root];
		for (NSString *rel in en) {
			NSString *ext = [[rel pathExtension] lowercaseString];
			if (!([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] ||
				  [ext isEqualToString:@"png"]  || [ext isEqualToString:@"heic"])) continue;
			NSString *full = [root stringByAppendingPathComponent:rel];
			NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
			NSDate *m = attrs[NSFileModificationDate];
			[found addObject:@{@"path": full, @"date": m ?: [NSDate distantPast]}];
			if (found.count > 500) break;
		}
		[found sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
			return [b[@"date"] compare:a[@"date"]];
		}];
		NSArray *top = found.count > 40 ? [found subarrayWithRange:NSMakeRange(0, 40)] : found;

		dispatch_async(dispatch_get_main_queue(), ^{
			NSUInteger base = self->_items.count;
			for (NSDictionary *d in top) {
				NSString *name = [[d[@"path"] lastPathComponent] stringByDeletingPathExtension];
				[self->_items addObject:[@{@"name": name ?: @"Фото", @"path": d[@"path"]} mutableCopy]];
			}
			if (DLWallpaperPath.length) {
				for (NSUInteger i = 0; i < self->_items.count; i++) {
					if ([self->_items[i][@"path"] isEqualToString:DLWallpaperPath]) {
						self->_selected = (NSInteger)i;
						break;
					}
				}
			}
			if (self->_items.count > base) {
				[self->_cv reloadData];
			}
		});
	});
}

- (void)reloadItem:(NSMutableDictionary *)item {
	NSUInteger idx = [self->_items indexOfObjectIdenticalTo:item];
	if (idx == NSNotFound) return;
	[self->_cv reloadItemsAtIndexPaths:@[[NSIndexPath indexPathForItem:idx inSection:0]]];
}

- (UIImage *)thumbForItem:(NSMutableDictionary *)item {
	UIImage *thumb = item[@"thumb"];
	if (thumb) return thumb;

	if (item[@"a"] && item[@"b"]) {
		thumb = DLGradientImage(CGSizeMake(220, 360), 1.0, item[@"a"], item[@"b"]);
		if (thumb) item[@"thumb"] = thumb;
		return thumb;
	}

	NSString *path = item[@"path"];
	if (!path) return nil;
	thumb = [_cache objectForKey:path];
	if (thumb) return thumb;
	if (item[@"loading"]) return nil;

	item[@"loading"] = @YES;
	__weak typeof(self) weakSelf = self;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
		UIImage *full = [UIImage imageWithContentsOfFile:path];
		UIImage *t = DLThumbnail(full, CGSizeMake(320, 540));
		dispatch_async(dispatch_get_main_queue(), ^{
			__strong typeof(weakSelf) strongSelf = weakSelf;
			if (!strongSelf) return;
			[item removeObjectForKey:@"loading"];
			if (t) {
				[strongSelf->_cache setObject:t forKey:path];
				item[@"thumb"] = t;
			}
			[strongSelf reloadItem:item];
		});
	});
	return nil;
}

// ---------- коллекция ----------

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)section {
	return _items.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip {
	DLWallpaperCell *cell = [cv dequeueReusableCellWithReuseIdentifier:@"wp" forIndexPath:ip];
	NSMutableDictionary *item = _items[ip.item];
	cell.caption.text = item[@"name"] ?: @"";
	UIImage *img = [self thumbForItem:item];
	cell.thumb.image = img;
	[cell setPicked:(ip.item == _selected)];
	return cell;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip {
	NSInteger old = _selected;
	_selected = ip.item;
	NSMutableArray *paths = [NSMutableArray array];
	if (old != ip.item && old >= 0 && old < (NSInteger)_items.count) {
		[paths addObject:[NSIndexPath indexPathForItem:old inSection:0]];
	}
	[paths addObject:ip];
	[cv reloadItemsAtIndexPaths:paths];
}

// ---------- действия ----------

- (void)closeTapped {
	[[DLOverlay shared] close];
}

- (void)applyTapped {
	if (_selected < 0 || _selected >= (NSInteger)_items.count) return;
	NSDictionary *item = _items[_selected];

	if (item[@"path"]) {
		DLWallpaperPath = item[@"path"];
		DLWallpaperPreset = -1;
		DLInvalidateWallpaperCache();
		DLSavePref(@"WallpaperPath", DLWallpaperPath);
		DLSavePref(@"WallpaperPreset", @(-1));
	} else if (item[@"a"] && item[@"b"]) {
		DLWallpaperPath = nil;
		DLWallpaperPreset = _selected;
		DLInvalidateWallpaperCache();
		DLSavePref(@"WallpaperPath", @"");
		DLSavePref(@"WallpaperPreset", @(DLWallpaperPreset));
	} else {
		DLAlert(self, @"Не получилось", @"Картинка не загрузилась. Попробуй выбрать другую.");
		return;
	}

	// Применяем сразу и закрываем галерею — без респринга и без приватных API.
	DLRefreshWallpaper();
	[[DLOverlay shared] close];
}

- (void)customizeTapped {
	DLCustomizeController *vc = [[DLCustomizeController alloc] init];
	vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
	[self presentViewController:vc animated:YES completion:nil];
}

@end

// ===================== Панель настройки часов ========================

@implementation DLCustomizeController {
	UIScrollView *_scroll;
	UIView *_content;
	UILabel *_preview;
	UISegmentedControl *_styleSeg;
	UISwitch *_clockSwitch, *_widgetsSwitch, *_batterySwitch, *_calendarSwitch;
	UISlider *_sizeSlider, *_offsetSlider, *_wOffsetSlider;
	UILabel *_sizeValue, *_offsetValue, *_wOffsetValue;
}

- (void)viewDidLoad {
	[super viewDidLoad];
	self.view.backgroundColor = DLColor(0x0B0B10);

	UIView *header = [[UIView alloc] init];
	header.frame = CGRectMake(0, 0, [UIScreen mainScreen].bounds.size.width, 78.0);
	[self.view addSubview:header];

	UILabel *title = DLLabel(@"Настроить", 20.0, [UIColor whiteColor], UIFontWeightBold);
	title.frame = CGRectMake(20.0, 34.0, 220.0, 30.0);
	[header addSubview:title];

	UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
	[done setTitle:@"Готово" forState:UIControlStateNormal];
	[done setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
	done.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
	done.backgroundColor = DLGray(0.16);
	done.layer.cornerRadius = 17.0;
	done.frame = CGRectMake([UIScreen mainScreen].bounds.size.width - 20.0 - 96.0, 32.0, 96.0, 34.0);
	[done addTarget:self action:@selector(doneTapped) forControlEvents:UIControlEventTouchUpInside];
	[header addSubview:done];

	_scroll = [[UIScrollView alloc] init];
	_scroll.alwaysBounceVertical = YES;
	_scroll.showsVerticalScrollIndicator = NO;
	[self.view addSubview:_scroll];

	_content = [[UIView alloc] init];
	[_scroll addSubview:_content];

	[self buildContent];
}

- (void)viewDidLayoutSubviews {
	[super viewDidLayoutSubviews];
	_scroll.frame = CGRectMake(0, 78.0, self.view.bounds.size.width,
		self.view.bounds.size.height - 78.0);
}

- (void)buildContent {
	CGFloat W = [UIScreen mainScreen].bounds.size.width;
	CGFloat CW = W - 40.0;
	CGFloat y = 12.0;

	_content.frame = CGRectMake(0, 0, W, 100.0);

	// ---------- превью ----------
	UILabel *prevSection = DLLabel(@"ПРЕВЬЮ", 11.0, DLGray(0.45), UIFontWeightSemibold);
	prevSection.frame = CGRectMake(20.0, y, CW, 14.0);
	[_content addSubview:prevSection];
	y += 24.0;

	UIView *previewBox = [[UIView alloc] initWithFrame:CGRectMake(20.0, y, CW, 96.0)];
	previewBox.backgroundColor = DLGray(0.06);
	previewBox.layer.cornerRadius = 18.0;
	previewBox.clipsToBounds = YES;
	[_content addSubview:previewBox];

	NSDateFormatter *tf = [[NSDateFormatter alloc] init];
	tf.dateFormat = @"HH:mm";
	_preview = DLLabel([tf stringFromDate:[NSDate date]], 44.0, [UIColor whiteColor], UIFontWeightBold);
	_preview.font = DLClockFont();
	_preview.textAlignment = NSTextAlignmentCenter;
	_preview.frame = previewBox.bounds;
	_preview.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
	[previewBox addSubview:_preview];
	y += 108.0;

	// ---------- часы ----------
	UILabel *clockSection = DLLabel(@"ЧАСЫ", 11.0, DLGray(0.45), UIFontWeightSemibold);
	clockSection.frame = CGRectMake(20.0, y, CW, 14.0);
	[_content addSubview:clockSection];
	y += 26.0;

	_clockSwitch = [[UISwitch alloc] init];
	_clockSwitch.on = DLClockEnabled;
	[_clockSwitch addTarget:self action:@selector(clockToggled) forControlEvents:UIControlEventValueChanged];
	[self addSwitchRow:@"Свой вид часов" control:_clockSwitch y:&y CW:CW];

	_styleSeg = [[UISegmentedControl alloc] initWithItems:@[@"Тонкие", @"Жирные", @"Сериф", @"Моно"]];
	_styleSeg.selectedSegmentIndex = MIN(MAX(DLClockStyle, 0), 3);
	_styleSeg.tintColor = [UIColor whiteColor];
	_styleSeg.frame = CGRectMake(20.0, y, CW, 34.0);
	[_styleSeg addTarget:self action:@selector(styleChanged) forControlEvents:UIControlEventValueChanged];
	[_content addSubview:_styleSeg];
	y += 46.0;

	_sizeSlider = [[UISlider alloc] init];
	_sizeSlider.minimumValue = 48.0;
	_sizeSlider.maximumValue = 130.0;
	_sizeSlider.value = DLClockSize;
	[_sizeSlider addTarget:self action:@selector(sizeChanged) forControlEvents:UIControlEventValueChanged];
	[_sizeSlider addTarget:self action:@selector(sizeCommitted)
		forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
	_sizeValue = DLLabel([NSString stringWithFormat:@"%.0f", DLClockSize], 14.0, DLGray(0.6), UIFontWeightMedium);
	[self addSliderBlock:@"Размер" slider:_sizeSlider value:_sizeValue y:&y CW:CW];

	_offsetSlider = [[UISlider alloc] init];
	_offsetSlider.minimumValue = -40.0;
	_offsetSlider.maximumValue = 40.0;
	_offsetSlider.value = DLClockOffset;
	[_offsetSlider addTarget:self action:@selector(offsetChanged) forControlEvents:UIControlEventValueChanged];
	[_offsetSlider addTarget:self action:@selector(offsetCommitted)
		forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
	_offsetValue = DLLabel([NSString stringWithFormat:@"%.0f", DLClockOffset], 14.0, DLGray(0.6), UIFontWeightMedium);
	[self addSliderBlock:@"Сдвиг по вертикали" slider:_offsetSlider value:_offsetValue y:&y CW:CW];

	// ---------- виджеты ----------
	y += 8.0;
	UILabel *widgetsSection = DLLabel(@"ВИДЖЕТЫ", 11.0, DLGray(0.45), UIFontWeightSemibold);
	widgetsSection.frame = CGRectMake(20.0, y, CW, 14.0);
	[_content addSubview:widgetsSection];
	y += 26.0;

	_widgetsSwitch = [[UISwitch alloc] init];
	_widgetsSwitch.on = DLWidgetsEnabled;
	[_widgetsSwitch addTarget:self action:@selector(widgetsToggled) forControlEvents:UIControlEventValueChanged];
	[self addSwitchRow:@"Показывать виджеты" control:_widgetsSwitch y:&y CW:CW];

	_batterySwitch = [[UISwitch alloc] init];
	_batterySwitch.on = DLWidgetBattery;
	[_batterySwitch addTarget:self action:@selector(batteryToggled) forControlEvents:UIControlEventValueChanged];
	[self addSwitchRow:@"Батарея" control:_batterySwitch y:&y CW:CW];

	_calendarSwitch = [[UISwitch alloc] init];
	_calendarSwitch.on = DLWidgetCalendar;
	[_calendarSwitch addTarget:self action:@selector(calendarToggled) forControlEvents:UIControlEventValueChanged];
	[self addSwitchRow:@"Календарь" control:_calendarSwitch y:&y CW:CW];

	_wOffsetSlider = [[UISlider alloc] init];
	_wOffsetSlider.minimumValue = 0.0;
	_wOffsetSlider.maximumValue = 120.0;
	_wOffsetSlider.value = DLWidgetsOffset;
	[_wOffsetSlider addTarget:self action:@selector(wOffsetChanged) forControlEvents:UIControlEventValueChanged];
	[_wOffsetSlider addTarget:self action:@selector(wOffsetCommitted)
		forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
	_wOffsetValue = DLLabel([NSString stringWithFormat:@"%.0f", DLWidgetsOffset], 14.0, DLGray(0.6), UIFontWeightMedium);
	[self addSliderBlock:@"Отступ от часов" slider:_wOffsetSlider value:_wOffsetValue y:&y CW:CW];

	UILabel *foot = DLLabel(@"Изменения применяются сразу. Если часы выглядят крупнее, чем нужно, — уменьши размер или сдвинь их вверх.",
		12.0, DLGray(0.4), UIFontWeightRegular);
	CGSize fs = [foot sizeThatFits:CGSizeMake(CW, CGFLOAT_MAX)];
	foot.frame = CGRectMake(20.0, y, CW, fs.height);
	[_content addSubview:foot];
	y += fs.height + 30.0;

	_content.frame = CGRectMake(0, 0, W, y);
	_scroll.contentSize = CGSizeMake(W, y);
}

- (void)addSwitchRow:(NSString *)title control:(UIView *)control y:(CGFloat *)y CW:(CGFloat)CW {
	UILabel *l = DLLabel(title, 15.0, [UIColor whiteColor], UIFontWeightRegular);
	l.frame = CGRectMake(20.0, *y, CW - 70.0, 44.0);
	[_content addSubview:l];

	[control sizeToFit];
	CGRect b = control.bounds;
	control.frame = CGRectMake(20.0 + CW - b.size.width, *y + (44.0 - b.size.height) / 2.0,
		b.size.width, b.size.height);
	[_content addSubview:control];
	*y += 46.0;
}

- (void)addSliderBlock:(NSString *)title slider:(UISlider *)slider value:(UILabel *)value
	y:(CGFloat *)y CW:(CGFloat)CW {
	UILabel *l = DLLabel(title, 15.0, [UIColor whiteColor], UIFontWeightRegular);
	l.frame = CGRectMake(20.0, *y, CW - 80.0, 20.0);
	[_content addSubview:l];

	value.textAlignment = NSTextAlignmentRight;
	value.frame = CGRectMake(20.0 + CW - 70.0, *y, 70.0, 20.0);
	[_content addSubview:value];

	slider.frame = CGRectMake(20.0, *y + 22.0, CW, 30.0);
	[_content addSubview:slider];
	*y += 64.0;
}

// ---------- действия ----------

- (void)refreshPreview {
	_preview.font = DLClockFont();
	_preview.alpha = DLClockEnabled ? 1.0 : 0.35;
}

- (void)live {
	// Только часы/виджеты: обои не перегенерируем на каждое движение слайдера.
	[[DLWidgetsController shared] refreshAll];
}

- (void)clockToggled {
	DLClockEnabled = _clockSwitch.isOn;
	DLSavePref(@"ClockEnabled", @(DLClockEnabled));
	[self refreshPreview];
	[self live];
}

- (void)styleChanged {
	DLClockStyle = _styleSeg.selectedSegmentIndex;
	DLSavePref(@"ClockStyle", @(DLClockStyle));
	[self refreshPreview];
	[self live];
}

- (void)sizeChanged {
	DLClockSize = _sizeSlider.value;
	_sizeValue.text = [NSString stringWithFormat:@"%.0f", DLClockSize];
	[self refreshPreview];
	[self live];
}

- (void)sizeCommitted {
	DLSavePref(@"ClockSize", @(DLClockSize));
}

- (void)offsetChanged {
	DLClockOffset = _offsetSlider.value;
	_offsetValue.text = [NSString stringWithFormat:@"%.0f", DLClockOffset];
	[self live];
}

- (void)offsetCommitted {
	DLSavePref(@"ClockOffset", @(DLClockOffset));
}

- (void)widgetsToggled {
	DLWidgetsEnabled = _widgetsSwitch.isOn;
	DLSavePref(@"WidgetsEnabled", @(DLWidgetsEnabled));
	[self live];
}

- (void)batteryToggled {
	DLWidgetBattery = _batterySwitch.isOn;
	DLSavePref(@"WidgetBattery", @(DLWidgetBattery));
	[self live];
}

- (void)calendarToggled {
	DLWidgetCalendar = _calendarSwitch.isOn;
	DLSavePref(@"WidgetCalendar", @(DLWidgetCalendar));
	[self live];
}

- (void)wOffsetChanged {
	DLWidgetsOffset = _wOffsetSlider.value;
	_wOffsetValue.text = [NSString stringWithFormat:@"%.0f", DLWidgetsOffset];
	[self live];
}

- (void)wOffsetCommitted {
	DLSavePref(@"WidgetsOffset", @(DLWidgetsOffset));
}

- (void)doneTapped {
	[self dismissViewControllerAnimated:YES completion:nil];
}

@end

// ========================= Жест на локскрине =========================

@interface DLGesture : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)attach:(UIView *)view;
@end

@implementation DLGesture

+ (instancetype)shared {
	static DLGesture *g;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ g = [[DLGesture alloc] init]; });
	return g;
}

- (void)attach:(UIView *)view {
	if (!view) return;
	if (objc_getAssociatedObject(view, kDLGestureKey)) return;
	objc_setAssociatedObject(view, kDLGestureKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

	UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
		initWithTarget:self action:@selector(onLongPress:)];
	lp.minimumPressDuration = 0.45;
	lp.allowableMovement = 40.0;
	lp.cancelsTouchesInView = NO;
	lp.delaysTouchesEnded = NO;
	lp.delegate = self;
	[view addGestureRecognizer:lp];
	DLLog(@"gesture attached to %@ %p", NSStringFromClass([view class]), view);

	// запасной вариант: свайп двумя пальцами вниз
	UISwipeGestureRecognizer *sw = [[UISwipeGestureRecognizer alloc]
		initWithTarget:self action:@selector(onSwipe:)];
	sw.direction = UISwipeGestureRecognizerDirectionDown;
	sw.numberOfTouchesRequired = 2;
	sw.delegate = self;
	[view addGestureRecognizer:sw];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g
		shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
	return YES;
}

- (void)onLongPress:(UILongPressGestureRecognizer *)g {
	if (g.state != UIGestureRecognizerStateBegan) return;
	// Не открываем галерею при удержании на кнопках и уведомлениях.
	UIView *host = g.view;
	CGPoint p = [g locationInView:host];
	UIView *hit = [host hitTest:p withEvent:nil];
	for (UIView *v = hit; v && v != host; v = v.superview) {
		NSString *cn = NSStringFromClass([v class]);
		if ([v isKindOfClass:[UIControl class]] ||
		    [v isKindOfClass:[UITableViewCell class]] ||
		    [v isKindOfClass:[UICollectionViewCell class]] ||
		    [cn rangeOfString:@"Notification"].location != NSNotFound) {
			DLLog(@"long press ignored on %@", cn);
			return;
		}
	}
	DLLog(@"long press began on %@", NSStringFromClass([host class]));
	[self trigger];
}

- (void)onSwipe:(UISwipeGestureRecognizer *)g {
	[self trigger];
}

- (BOOL)lockScreenVisible {
	if (!DLLockScreenIsShowing()) return NO;
	UIView *lv = gDLLockScreenView;
	if (!lv) {
		lv = DLFindLockScreenView();
		if (lv) gDLLockScreenView = lv;
	}
	if (!lv || !lv.window) return NO;
	if (lv.hidden || lv.alpha < 0.01) return NO;
	return YES;
}

- (void)trigger {
	if (!DLEnabled || !DLLongPress) {
		DLLog(@"trigger: disabled (enabled=%d longpress=%d)", DLEnabled, DLLongPress);
		return;
	}
	if ([[DLOverlay shared] isOpen]) return;
	// Экран блокировки должен быть реально на экране.
	if (![self lockScreenVisible]) {
		DLLog(@"trigger: lock screen not visible (locked=%d)", DLLockScreenIsShowing());
		return;
	}
	DLLog(@"trigger: opening gallery");

	UIImpactFeedbackGenerator *h =
		[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
	[h impactOccurred];

	// Страховка: тянем локскрин из менеджера, даже если хуки не сработали.
	if (!gDLLockScreenView) DLNoteLockScreenView(DLLockScreenViewFromManager());
	[[DLOverlay shared] open];
}

@end

// ==================== Сторож состояния локскрина =====================
// Хуки на приватные классы могут не сработать на нестандартной сборке
// iOS 12, поэтому раз в секунду проверяем локскрин сами. Вся работа —
// строго на main-потоке и не во время layout-прохода.

static BOOL gDLWatcherReady = NO;
static BOOL gDLSyncScheduled = NO;
static NSTimeInterval gDLLastLockProbe = 0.0;

@interface DLLockWatcher : NSObject
+ (instancetype)shared;
- (void)start;
- (void)sync;
@end

@implementation DLLockWatcher

+ (instancetype)shared {
	static DLLockWatcher *w;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ w = [[DLLockWatcher alloc] init]; });
	return w;
}

- (void)start {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gDLWatcherReady = YES;
		DLLog(@"watcher started");
		NSTimer *t = [NSTimer timerWithTimeInterval:1.0 target:self
			selector:@selector(onTick:) userInfo:nil repeats:YES];
		[[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
	});
}

- (void)onTick:(NSTimer *)t { [self sync]; }

- (void)sync {
	if (!gDLWatcherReady || !DLEnabled) return;
	if (gDLSyncScheduled) return; // защита от реентерабельного вызова
	gDLSyncScheduled = YES;

	@try {
		// Жест вешаем на все окна SpringBoard: даже если вью локскрина не
		// нашлась, удержание на экране блокировки всё равно сработает.
		for (UIWindow *w in [UIApplication sharedApplication].windows) {
			[[DLGesture shared] attach:w];
		}

		BOOL locked = DLLockScreenIsShowing();
		if (!locked) {
			gDLSyncScheduled = NO;
			[[DLOverlay shared] close];
			return;
		}

		UIView *lv = gDLLockScreenView;
		if (!lv || !lv.window) {
			// Приватный менеджер трогаем не чаще раза в 3 секунды.
			NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
			if (now - gDLLastLockProbe >= 3.0) {
				gDLLastLockProbe = now;
				lv = DLFindLockScreenView();
			}
		}
		if (!lv || !lv.window || lv.hidden || lv.alpha < 0.01) {
			gDLSyncScheduled = NO;
			return;
		}

		if (gDLLockScreenView != lv) {
			DLLog(@"lock screen view: %@ %p", NSStringFromClass([lv class]), lv);
		}
		gDLLockScreenView = lv;
		[[DLGesture shared] attach:lv];
		[[DLGesture shared] attach:lv.window];

		DLApplyWallpaperToView(lv);
		UIView *clock = DLClockViewForLock(lv);
		if (clock) DLApplyClockToDateView(clock);
		[[DLWidgetsController shared] layoutForLockView:lv];
	}
	@catch (NSException *e) {
		NSLog(@"[dinalock] sync failed: %@", e);
	}
	@finally {
		gDLSyncScheduled = NO;
	}
}

@end

// Отложенный запуск sync: из layoutSubviews/нотификаций только просим,
// а всю работу делаем на следующем проходе runloop'а.
static void DLRequestSync(void) {
	if (gDLSyncScheduled) return;
	gDLSyncScheduled = YES;
	dispatch_async(dispatch_get_main_queue(), ^{
		gDLSyncScheduled = NO;
		[[DLLockWatcher shared] sync];
	});
}

static void DLStateCallback(CFNotificationCenterRef center, void *observer,
		CFStringRef name, const void *object, CFDictionaryRef userInfo) {
	if (!gDLWatcherReady) return;
	dispatch_async(dispatch_get_main_queue(), ^{
		[[DLLockWatcher shared] sync];
	});
}

// ============================== Хуки =================================

%hook SBFLockScreenDateView

- (void)didMoveToWindow {
	%orig;
	UIView *v = (UIView *)self;
	if (!v.window) return;
	DLApplyClockToDateView(v);
	[[DLGesture shared] attach:v.window];
	DLRequestSync();
}

- (void)layoutSubviews {
	%orig;
	DLApplyClockToDateView((UIView *)self);
}

%end
%hook SBFLockScreenDateViewController

- (void)viewDidLayoutSubviews {
	%orig;
	UIView *root = ((UIViewController *)self).view;
	Class dvc = NSClassFromString(@"SBFLockScreenDateView");
	BOOL applied = NO;
	for (UIView *v in root.subviews) {
		if (dvc && [v isKindOfClass:dvc]) {
			DLApplyClockToDateView(v);
			applied = YES;
		}
	}
	if (!applied) {
		UIView *clock = DLFindClockView(root, 0);
		if (clock) DLApplyClockToDateView(clock);
	}
	DLRequestSync();
}

%end

%hook SBLockScreenViewController

- (void)viewWillAppear:(BOOL)animated {
	%orig;
	UIView *v = ((UIViewController *)self).view;
	DLNoteLockScreenView(v);
	[[DLGesture shared] attach:v];
	DLRequestSync();
}

- (void)viewDidAppear:(BOOL)animated {
	%orig;
	UIView *v = ((UIViewController *)self).view;
	DLNoteLockScreenView(v);
	[[DLGesture shared] attach:v];
	DLRequestSync();
}

- (void)viewDidLayoutSubviews {
	%orig;
	DLNoteLockScreenView(((UIViewController *)self).view);
	DLRequestSync();
}

- (void)viewDidDisappear:(BOOL)animated {
	%orig;
	if (gDLLockScreenView == ((UIViewController *)self).view) gDLLockScreenView = nil;
	[[DLOverlay shared] close];
}

%end

%hook SBLockScreenViewControllerBase

- (void)viewWillAppear:(BOOL)animated {
	%orig;
	UIView *v = ((UIViewController *)self).view;
	DLNoteLockScreenView(v);
	[[DLGesture shared] attach:v];
	DLRequestSync();
}

- (void)viewDidAppear:(BOOL)animated {
	%orig;
	UIView *v = ((UIViewController *)self).view;
	DLNoteLockScreenView(v);
	[[DLGesture shared] attach:v];
	DLRequestSync();
}

- (void)viewDidLayoutSubviews {
	%orig;
	DLNoteLockScreenView(((UIViewController *)self).view);
	DLRequestSync();
}

- (void)viewDidDisappear:(BOOL)animated {
	%orig;
	if (gDLLockScreenView == ((UIViewController *)self).view) gDLLockScreenView = nil;
}

%end

%ctor {
	[[NSFileManager defaultManager] removeItemAtPath:kDLLogPath error:nil];
	DLLoadPrefs();
	DLLog(@"loaded, enabled=%d longpress=%d", DLEnabled, DLLongPress);
	CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
		(CFNotificationCallback)DLPrefsCallback, (__bridge CFStringRef)kDLNotify, NULL,
		CFNotificationSuspensionBehaviorDeliverImmediately);

	// Мгновенно реагируем на блокировку/разблокировку, а не ждём таймер.
	CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
		(CFNotificationCallback)DLStateCallback,
		CFSTR("com.apple.springboard.lockstate"), NULL,
		CFNotificationSuspensionBehaviorDeliverImmediately);

	// Даём SpringBoard полностью подняться: раннее дёрганье приватного
	// менеджера во время загрузки — ещё один путь в safe mode.
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
		dispatch_get_main_queue(), ^{
			[[DLLockWatcher shared] start];
			[[DLLockWatcher shared] sync];
		});
}
