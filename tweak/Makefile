TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

THEOS ?= $(HOME)/theos
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ESPNRevival
ESPNRevival_FILES = Tweak.xm
ESPNRevival_FRAMEWORKS = Foundation UIKit CoreGraphics
# -marm is REQUIRED, not an optimisation choice.
#
# With the modern Xcode toolchain, a plain armv7 dylib is compiled Thumb-2 but
# ld writes EVEN pointers into __DATA,__mod_init_func. iOS 6's dyld calls those
# pointers as ARM code, decodes the Thumb stream as garbage and the process dies
# with SIGILL ("Illegal instruction: 4") before main() -- which looks exactly
# like "the tweak never loaded" / "Substrate is broken".
# Never drop this flag.
ESPNRevival_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -marm

include $(THEOS_MAKE_PATH)/tweak.mk

# Settings > ESPN Revival: the acknowledgement page, nothing to set.
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

# Theos can leave the dylib unsigned; iOS 6 traps an unsigned injected dylib.
after-all::
	ldid -S $(THEOS_OBJ_DIR)/ESPNRevival.dylib
	otool -l $(THEOS_OBJ_DIR)/ESPNRevival.dylib | grep -q LC_CODE_SIGNATURE
