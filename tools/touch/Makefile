TARGET = iphone:clang:6.1:6.0
ARCHS = armv7

include $(THEOS)/makefiles/common.mk

TOOL_NAME = espntouch
espntouch_FILES = main.m
espntouch_FRAMEWORKS = Foundation
# -marm is not optional: a Thumb-2 tool puts even pointers in __mod_init_func,
# iOS 6 dyld calls them as ARM and the process dies with SIGILL before main().
# Same reason as the tweak's Makefile.
espntouch_CFLAGS = -marm

include $(THEOS)/makefiles/tool.mk
