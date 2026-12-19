# ============================================================
#  Makefile (Theos) - CodeV ESP + ACE bypass  (single injected dylib)
#  Place next to Tweak_UI_ESP.mm, EspCore.h, DobbyShim.h, ace/
#
#  Needs (same folder or ./imgui/):
#    imgui.cpp imgui_draw.cpp imgui_tables.cpp imgui_widgets.cpp
#    imgui_impl_metal.mm + headers, logo.h (optional)
#  Needs for ACE hooks: dobby/libdobby.a + dobby headers (CI builds them)
# ============================================================

TARGET := iphone:clang:latest:14.0
# injected into an App Store game = arm64 only
ARCHS = arm64
DEBUG = 0
FINALPACKAGE = 1

LIBRARY_NAME = ESP_codev

IMGUI_DIRS := . imgui
IMGUI_SRC  := $(foreach d,$(IMGUI_DIRS),$(wildcard $(d)/imgui*.cpp) $(wildcard $(d)/imgui*.mm))
IMGUI_SRC  := $(filter-out %imgui_demo.cpp,$(IMGUI_SRC))

ACE_SRC := ace/common.m ace/env_hook.m ace/ace_hook.m ace/ui_hook.m ace/entry.m

ESP_codev_FILES = Tweak_UI_ESP.mm $(sort $(IMGUI_SRC)) $(ACE_SRC)
ESP_codev_CFLAGS = -fobjc-arc -fvisibility=hidden -Wno-deprecated-declarations \
	-DNDEBUG -Wno-unused-variable -Wno-unused-function -Wno-unused-value -Wno-error \
	$(foreach d,$(IMGUI_DIRS),-I$(d)) -Iace -Idobby/include
ESP_codev_CCFLAGS = -std=c++17
ESP_codev_FRAMEWORKS = UIKit MetalKit Metal QuartzCore CoreGraphics Foundation
ESP_codev_LDFLAGS = -Wl,-dead_strip

# Dobby inline hooking: ACE requires it; ESP uses it when present
ifneq ($(wildcard dobby/libdobby.a),)
ESP_codev_CFLAGS  += -DUSE_DOBBY=1
ESP_codev_LDFLAGS += $(CURDIR)/dobby/libdobby.a
endif

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/library.mk
