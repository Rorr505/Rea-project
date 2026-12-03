TARGET := iphone:clang:latest:14.0
ARCHS = arm64
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = UEDumper
UEDumper_FILES = Tweak.mm imgui/imgui.cpp imgui/imgui_draw.cpp imgui/imgui_tables.cpp imgui/imgui_widgets.cpp imgui/backends/imgui_impl_metal.mm
UEDumper_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-error -Iimgui -Iimgui/backends
UEDumper_CCFLAGS = -std=c++17
UEDumper_FRAMEWORKS = UIKit Foundation Metal MetalKit QuartzCore

include $(THEOS_MAKE_PATH)/library.mk
