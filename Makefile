# Cần Theos + iOS SDK. Đặt opencv2.framework (bản iOS) vào thư mục libs/
ARCHS = arm64
TARGET = iphone:clang:latest:14.0
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = AutoTFT
AutoTFT_FILES = Tweak.mm
AutoTFT_CFLAGS = -fobjc-arc -std=c++17 -fno-modules -fno-cxx-modules -Wno-incomplete-umbrella -F$(THEOS_PROJECT_DIR)/libs -Wno-deprecated-declarations -Wno-misleading-indentation -Wno-error
AutoTFT_CCFLAGS = -std=c++17
AutoTFT_LDFLAGS = -F$(THEOS_PROJECT_DIR)/libs -framework opencv2 -framework Accelerate -lc++
AutoTFT_FRAMEWORKS = UIKit Metal QuartzCore Vision CoreGraphics Foundation WebKit

include $(THEOS_MAKE_PATH)/library.mk
