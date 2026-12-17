TARGET := iphone:clang:latest:14.0
ARCHS = arm64 arm64e
DEBUG = 0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = RustMobile

RustMobile_FILES = Tweak_UI_ESP.mm \
	acefix.m \
	gotpatch.c \
	imgui/imgui.cpp \
	imgui/imgui_draw.cpp \
	imgui/imgui_tables.cpp \
	imgui/imgui_widgets.cpp \
	imgui/backends/imgui_impl_metal.mm

RustMobile_CFLAGS = -fobjc-arc -I. -Iimgui -Iimgui/backends \
	-Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-function \
	-Wno-unknown-warning-option -Wno-uninitialized-const-pointer

RustMobile_CCFLAGS = -std=c++17

RustMobile_FRAMEWORKS = UIKit Foundation Metal MetalKit QuartzCore DeviceCheck

include $(THEOS_MAKE_PATH)/library.mk
