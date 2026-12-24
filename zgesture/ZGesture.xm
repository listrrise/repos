#import <Foundation/Foundation.h>
#import <BaseBoard/BSPlatform.h>

static BSHomeButtonType physicalHomeButtonType;

static BSHomeButtonType ZGHardwareButtonType(BSHomeButtonType type) {
	return type == BSHomeButtonTypeBorderless ? physicalHomeButtonType : type;
}

%group ZGesture

%hook BSPlatform

- (BSHomeButtonType)homeButtonType {
	// SpringBoard selects its native gestures and home indicator from this type.
	return BSHomeButtonTypeBorderless;
}

%end

// Keep the real button type in the hardware handlers while enabling gestures.
%hook SBHomeHardwareButton

- (instancetype)initWithScreenshotGestureRecognizer:(id)screenshot
									 homeButtonType:(BSHomeButtonType)type {
	return %orig(screenshot, ZGHardwareButtonType(type));
}

- (instancetype)initWithScreenshotGestureRecognizer:(id)screenshot
									 homeButtonType:(BSHomeButtonType)type
									  buttonActions:(id)actions
					 gestureRecognizerConfiguration:(id)configuration {
	return %orig(screenshot, ZGHardwareButtonType(type), actions, configuration);
}

%end

%hook SBLockHardwareButton

- (instancetype)initWithScreenshotGestureRecognizer:(id)screenshot
						  shutdownGestureRecognizer:(id)shutdown
							 proximitySensorManager:(id)proximity
								 homeHardwareButton:(id)home
							   volumeHardwareButton:(id)volume
									 homeButtonType:(BSHomeButtonType)type {
	return %orig(screenshot, shutdown, proximity, home, volume, ZGHardwareButtonType(type));
}

- (instancetype)initWithScreenshotGestureRecognizer:(id)screenshot
						  shutdownGestureRecognizer:(id)shutdown
							 proximitySensorManager:(id)proximity
								 homeHardwareButton:(id)home
							   volumeHardwareButton:(id)volume
									  buttonActions:(id)actions
									 homeButtonType:(BSHomeButtonType)type
									 createGestures:(BOOL)createGestures {
	return %orig(screenshot, shutdown, proximity, home, volume, actions,
		ZGHardwareButtonType(type), createGestures);
}

%end

%hook SBVolumeHardwareButton

- (instancetype)initWithScreenshotGestureRecognizer:(id)screenshot
						  shutdownGestureRecognizer:(id)shutdown
									 homeButtonType:(BSHomeButtonType)type {
	return %orig(screenshot, shutdown, ZGHardwareButtonType(type));
}

%end

%hook SBLockHardwareButtonActions

- (instancetype)initWithHomeButtonType:(BSHomeButtonType)type
				proximitySensorManager:(id)proximity {
	return %orig(ZGHardwareButtonType(type), proximity);
}

%end

%hook SBHomeHardwareButtonActions

// This selector is spelled "initWit" in SpringBoard on iOS 12.
- (instancetype)initWitHomeButtonType:(BSHomeButtonType)type {
	return %orig(ZGHardwareButtonType(type));
}

%end

%end

%ctor {
	@autoreleasepool {
		if ([NSProcessInfo processInfo].operatingSystemVersion.majorVersion != 12) {
			return;
		}

		BSPlatform *platform = [%c(BSPlatform) sharedInstance];
		if (!platform || platform.deviceClass != BSDeviceClassIPhone) {
			return;
		}

		physicalHomeButtonType = platform.homeButtonType;
		if (physicalHomeButtonType != BSHomeButtonTypeBorderless) {
			%init(ZGesture);
		}
	}
}
