TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

THEOS ?= $(HOME)/theos
include $(THEOS)/makefiles/common.mk

# Settings > ESPN Revival: nothing to configure, just the acknowledgement.
BUNDLE_NAME = ESPNRevivalPrefs
ESPNRevivalPrefs_FILES = ESPNRevivalListController.m
ESPNRevivalPrefs_INSTALL_PATH = /Library/PreferenceBundles
ESPNRevivalPrefs_FRAMEWORKS = UIKit
ESPNRevivalPrefs_PRIVATE_FRAMEWORKS = Preferences
ESPNRevivalPrefs_CFLAGS = -fobjc-arc -marm \
	-DESPN_VERSION=\"$(shell sed -n 's/^Version: //p' ../control)\"

include $(THEOS_MAKE_PATH)/bundle.mk

# Theos can leave the bundle unsigned; iOS 6 traps an unsigned executable.
after-all::
	ldid -S $(THEOS_OBJ_DIR)/ESPNRevivalPrefs.bundle/ESPNRevivalPrefs
	otool -l $(THEOS_OBJ_DIR)/ESPNRevivalPrefs.bundle/ESPNRevivalPrefs | grep -q LC_CODE_SIGNATURE
