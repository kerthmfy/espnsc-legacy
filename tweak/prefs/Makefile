TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

THEOS ?= $(HOME)/theos
include $(THEOS)/makefiles/common.mk

# Settings > RE-SPN: nothing to configure, just the acknowledgement.
BUNDLE_NAME = RESPNPrefs
RESPNPrefs_FILES = RESPNListController.m
RESPNPrefs_INSTALL_PATH = /Library/PreferenceBundles
RESPNPrefs_FRAMEWORKS = UIKit
RESPNPrefs_PRIVATE_FRAMEWORKS = Preferences
RESPNPrefs_CFLAGS = -fobjc-arc -marm \
	-DESPN_VERSION=\"$(shell sed -n 's/^Version: //p' ../control)\"

include $(THEOS_MAKE_PATH)/bundle.mk

# Theos can leave the bundle unsigned; iOS 6 traps an unsigned executable.
after-all::
	ldid -S $(THEOS_OBJ_DIR)/RESPNPrefs.bundle/RESPNPrefs
	otool -l $(THEOS_OBJ_DIR)/RESPNPrefs.bundle/RESPNPrefs | grep -q LC_CODE_SIGNATURE
