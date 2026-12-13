ARCHS := arm64  # arm64e
TARGET := iphone:clang:16.5:14.0
APP_NAME := 灵动岛
INSTALL_TARGET_PROCESSES := $(APP_NAME)
ENT_PLIST := $(PWD)/supports/entitlements.plist

include $(THEOS)/makefiles/common.mk

# Theos uses the application target for the Swift module and generated header.
APPLICATION_NAME := YcLDD

YcLDD_USE_MODULES := 0

YcLDD_FILES += $(wildcard sources/*.mm sources/*.m)
YcLDD_FILES += $(wildcard sources/KIF/*.mm sources/KIF/*.m)
YcLDD_FILES += $(wildcard sources/*.swift)
YcLDD_FILES += $(wildcard sources/SPLarkController/*.swift)
YcLDD_FILES += $(wildcard sources/SnapshotSafeView/*.swift)

ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
YcLDD_FILES += libroot/dyn.c
YcLDD_LIBRARIES += roothide
endif

# App Intents will be built from Xcode.
# YcLDD_FILES += $(wildcard sources/Intents/*.swift)

YcLDD_CFLAGS += -fobjc-arc
YcLDD_CFLAGS += -Iheaders
YcLDD_CFLAGS += -Isources
YcLDD_CFLAGS += -Isources/KIF
YcLDD_CFLAGS += -include supports/hudapp-prefix.pch
MainApplication.mm_CCFLAGS += -std=c++14

YcLDD_SWIFT_BRIDGING_HEADER += supports/hudapp-bridging-header.h

YcLDD_LDFLAGS += -Flibraries

YcLDD_FRAMEWORKS += CoreGraphics CoreServices QuartzCore IOKit UIKit ImageIO Intents UserNotifications
YcLDD_PRIVATE_FRAMEWORKS += BackBoardServices GraphicsServices SpringBoardServices MediaRemote
YcLDD_CODESIGN_FLAGS += -Ssupports/entitlements.plist

include $(THEOS_MAKE_PATH)/application.mk

SUBPROJECTS += prefs
ifneq ($(FINALPACKAGE),1)
SUBPROJECTS += memory_pressure
endif

include $(THEOS_MAKE_PATH)/aggregate.mk

# Resolve the prefix at recipe time. Some schemes relocate the stage during packaging.
STAGE_ROOT = $(if $(wildcard $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Applications),$(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX),$(THEOS_STAGING_DIR))
STAGED_APP = $(STAGE_ROOT)/Applications/$(APP_NAME).app

before-package::
	$(ECHO_NOTHING)test ! -e "$(STAGED_APP)" && mv "$(STAGE_ROOT)/Applications/$(APPLICATION_NAME).app" "$(STAGED_APP)"$(ECHO_END)
	$(ECHO_NOTHING)mv "$(STAGED_APP)/$(APPLICATION_NAME)" "$(STAGED_APP)/$(APP_NAME)"$(ECHO_END)
	$(ECHO_NOTHING)python3 devkit/tipa.py --stage "$(STAGE_ROOT)" "$(THEOS_PACKAGE_INSTALL_PREFIX)"$(ECHO_END)
	$(ECHO_NOTHING)if test -f "$(STAGE_ROOT)/usr/local/bin/memory_pressure"; then mv "$(STAGE_ROOT)/usr/local/bin/memory_pressure" "$(STAGED_APP)/"; fi$(ECHO_END)
	$(ECHO_NOTHING)rmdir "$(STAGE_ROOT)/usr/local/bin" "$(STAGE_ROOT)/usr/local" "$(STAGE_ROOT)/usr" 2>/dev/null || true$(ECHO_END)
	$(ECHO_NOTHING)ldid -S"$(ENT_PLIST)" "$(STAGED_APP)"$(ECHO_END)

after-package::
	$(ECHO_NOTHING)python3 devkit/tipa.py "$(STAGED_APP)" packages$(ECHO_END)
