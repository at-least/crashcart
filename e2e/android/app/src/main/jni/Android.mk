LOCAL_PATH := $(call my-dir)
include $(CLEAR_VARS)
LOCAL_MODULE := crasher
LOCAL_SRC_FILES := crasher.c
LOCAL_CFLAGS := -g -O0
include $(BUILD_SHARED_LIBRARY)
