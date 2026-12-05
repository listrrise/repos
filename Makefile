export TARGET := iphone:clang:latest:12.0
export ARCHS = arm64 arm64e

INSTALL_TARGET_PROCESSES = SpringBoard

SUBPROJECTS += tweak
SUBPROJECTS += prefs

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/aggregate.mk

# dinalock — отдельный пакет со своим control, поэтому он не в SUBPROJECTS:
# собираем его вместе с основным и кладём готовые .deb рядом.
# THEOS_PROJECT_DIR снимаем, чтобы дочерняя сборка не писала в staging
# основного пакета (иначе .deb dinapenis захватит чужие файлы).
# all запускаем явно: package сам по себе только стейджит уже собранное.
before-package::
	@env -u THEOS_PROJECT_DIR $(MAKE) -C dinalock all
	@env -u THEOS_PROJECT_DIR $(MAKE) -C dinalock package
	@mkdir -p $(THEOS_PACKAGE_DIR)
	@cp -f dinalock/packages/*.deb $(THEOS_PACKAGE_DIR)/ 2>/dev/null || true
