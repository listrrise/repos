TARGET := iphone:clang:latest:12.0
# iPhones with a Home button that run iOS 12 use arm64.
ARCHS := arm64
INSTALL_TARGET_PROCESSES := SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := zgesture
zgesture_FILES := ZGesture.xm
zgesture_CFLAGS := -fobjc-arc
zgesture_FRAMEWORKS := Foundation

include $(THEOS_MAKE_PATH)/tweak.mk

after-stage::
	chmod a+r "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/zgesture.plist"
