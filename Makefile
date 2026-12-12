ARCHS := arm64  # arm64e
TARGET := iphone:clang:16.5:14.0
APP_NAME := 灵动岛
INSTALL_TARGET_PROCESSES := $(APP_NAME)
ENT_PLIST := $(PWD)/supports/entitlements.plist

include $(THEOS)/makefiles/common.mk

# Theos uses the application target for the Swift module and generated header.
APPLICATION_NAME := IslandKit

IslandKit_USE_MODULES := 0

IslandKit_FILES += $(wildcard sources/*.mm sources/*.m)
IslandKit_FILES += $(wildcard sources/KIF/*.mm sources/KIF/*.m)
IslandKit_FILES += $(wildcard sources/*.swift)
IslandKit_FILES += $(wildcard sources/SPLarkController/*.swift)
IslandKit_FILES += $(wildcard sources/SnapshotSafeView/*.swift)

ifeq ($(THEOS_PACKAGE_SCHEME),roothide)
IslandKit_FILES += libroot/dyn.c
IslandKit_LIBRARIES += roothide
endif

# App Intents will be built from Xcode.
# IslandKit_FILES += $(wildcard sources/Intents/*.swift)

IslandKit_CFLAGS += -fobjc-arc
IslandKit_CFLAGS += -Iheaders
IslandKit_CFLAGS += -Isources
IslandKit_CFLAGS += -Isources/KIF
IslandKit_CFLAGS += -include supports/hudapp-prefix.pch
MainApplication.mm_CCFLAGS += -std=c++14

IslandKit_SWIFT_BRIDGING_HEADER += supports/hudapp-bridging-header.h

IslandKit_LDFLAGS += -Flibraries

IslandKit_FRAMEWORKS += CoreGraphics CoreServices QuartzCore IOKit UIKit ImageIO Intents UserNotifications
IslandKit_PRIVATE_FRAMEWORKS += BackBoardServices GraphicsServices SpringBoardServices MediaRemote
IslandKit_CODESIGN_FLAGS += -Ssupports/entitlements.plist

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
	$(ECHO_NOTHING)plutil -replace CFBundleExecutable -string "$(APP_NAME)" "$(STAGED_APP)/Info.plist"$(ECHO_END)
	$(ECHO_NOTHING)plutil -remove CFBundleIconName "$(STAGED_APP)/Info.plist" 2>/dev/null || true$(ECHO_END)
	$(ECHO_NOTHING)plutil -replace ProgramArguments -json '["$(THEOS_PACKAGE_INSTALL_PREFIX)/Applications/$(APP_NAME).app/$(APP_NAME)", "-hud"]' "$(STAGE_ROOT)/Library/LaunchDaemons/ch.xxtou.hudservices.plist"$(ECHO_END)
	$(ECHO_NOTHING)if test -f "$(STAGE_ROOT)/usr/local/bin/memory_pressure"; then mv "$(STAGE_ROOT)/usr/local/bin/memory_pressure" "$(STAGED_APP)/"; fi$(ECHO_END)
	$(ECHO_NOTHING)rmdir "$(STAGE_ROOT)/usr/local/bin" "$(STAGE_ROOT)/usr/local" "$(STAGE_ROOT)/usr" 2>/dev/null || true$(ECHO_END)
	$(ECHO_NOTHING)ldid -S"$(ENT_PLIST)" "$(STAGED_APP)"$(ECHO_END)

after-package::
	$(ECHO_NOTHING)python3 devkit/tipa.py "$(STAGED_APP)" packages$(ECHO_END)
