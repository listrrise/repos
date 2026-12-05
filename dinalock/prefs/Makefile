BUNDLE_NAME = DinaLockPrefs

DinaLockPrefs_FILES = DinaLockPrefs.mm
DinaLockPrefs_CFLAGS = -fobjc-arc
DinaLockPrefs_FRAMEWORKS = UIKit
# Preferences — приватный фреймворк, его нет в SDK раннера:
# линкуем с dynamic_lookup, символы резолвятся на девайсе в рантайме
DinaLockPrefs_LDFLAGS = -undefined dynamic_lookup
DinaLockPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/bundle.mk
