TARGET := iphone:clang:latest:14.0
ARCHS = arm64 arm64e
DEBUG = 0
FINALPACKAGE = 1

# ไม่ต้องใช้ MobileSubstrate (ใช้ inject เอง) -> ทำเป็น dylib ธรรมดา
LIBRARY_NAME = ESP_codev

# หาไฟล์ ImGui ทั้งในโฟลเดอร์นี้และ ./imgui/
IMGUI_DIRS := . imgui
IMGUI_SRC  := $(foreach d,$(IMGUI_DIRS),$(wildcard $(d)/imgui*.cpp) $(wildcard $(d)/imgui*.mm))
IMGUI_SRC  := $(filter-out %imgui_demo.cpp,$(IMGUI_SRC))

ESP_codev_FILES = Tweak_UI_ESP.mm $(sort $(IMGUI_SRC))
ESP_codev_CFLAGS = -fobjc-arc -fvisibility=hidden -Wno-deprecated-declarations \
	-Wno-unused-variable -Wno-unused-function -Wno-unused-value -Wno-error \
	$(foreach d,$(IMGUI_DIRS),-I$(d))
ESP_codev_CCFLAGS = -std=c++17
ESP_codev_FRAMEWORKS = UIKit MetalKit Metal QuartzCore CoreGraphics Foundation
ESP_codev_LDFLAGS = -Wl,-dead_strip

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/library.mk
