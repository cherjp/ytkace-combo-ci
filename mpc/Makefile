ifeq ($(ROOTLESS),1)
THEOS_PACKAGE_SCHEME = rootless
endif

TARGET := iphone:clang:16.5:15.1
ARCHS = arm64
DEBUG = 0
FINALPACKAGE = 1
PACKAGE_VERSION = 1.0.0

include $(THEOS)/makefiles/common.mk

DISCORD_SDK_DIR ?= $(THEOS)/vendor/discord

TWEAK_NAME = YTLiteMobileRPC
$(TWEAK_NAME)_FILES = src/MPCUpdateParser.m src/MPCActivity.m src/MPCPhoneServer.m src/MPCDiscordClient.mm src/YTLiteMobileRPCSettings.m src/MPCAdBlock.m src/YTLiteMobileRPC.x
$(TWEAK_NAME)_FRAMEWORKS = UIKit Foundation Security
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -fblocks -Wno-deprecated-declarations -Iinclude
$(TWEAK_NAME)_OBJCFLAGS = -fobjc-arc -fblocks -Wno-deprecated-declarations -Iinclude
$(TWEAK_NAME)_CCFLAGS = -fobjc-arc -fblocks -fno-modules -fno-cxx-modules -Iinclude -F$(DISCORD_SDK_DIR)
$(TWEAK_NAME)_CCFLAGS += -std=gnu++20
$(TWEAK_NAME)_LDFLAGS = -F$(DISCORD_SDK_DIR) -framework discord_partner_sdk -Wl,-rpath,@executable_path/Frameworks

include $(THEOS_MAKE_PATH)/tweak.mk
