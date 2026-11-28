TARGET := iphone:clang:latest:14.0
ARCHS = arm64
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = UEDumper
UEDumper_FILES = Tweak.mm
UEDumper_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-error
UEDumper_CCFLAGS = -std=c++17
UEDumper_FRAMEWORKS = UIKit Foundation

include $(THEOS_MAKE_PATH)/library.mk
