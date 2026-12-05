BUNDLE_NAME = FaceUnlockPrefs

FaceUnlockPrefs_FILES = FUSettingsListController.m FUEnrollmentViewController.m \
                        ../tweak/FUCameraController.m ../tweak/FUFaceEngine.m ../tweak/FUSettings.m
FaceUnlockPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -I../tweak
FaceUnlockPrefs_FRAMEWORKS = UIKit AVFoundation Vision CoreImage QuartzCore
# Preferences — приватный фреймворк, которого может не быть в SDK раннера:
# линкуем с dynamic_lookup, символы резолвятся на девайсе.
FaceUnlockPrefs_LDFLAGS = -undefined dynamic_lookup
FaceUnlockPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/bundle.mk
