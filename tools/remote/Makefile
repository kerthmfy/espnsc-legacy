TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ESPNRemote
ESPNRemote_FILES = Remote.xm
# -marm is mandatory on iOS 6: a Thumb-2 build puts even pointers in
# __mod_init_func, dyld calls them as ARM and the app dies with SIGILL.
ESPNRemote_CFLAGS = -fobjc-arc -marm
ESPNRemote_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics

include $(THEOS)/makefiles/tweak.mk
