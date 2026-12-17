#include <jni.h>

// The test expects vigil to name this function and line from the
// uploaded symbol file
__attribute__((noinline)) static void write_through_null(volatile int *p) {
    *p = 42;
}

JNIEXPORT void JNICALL Java_app_vigil_e2e_MainActivity_crashNative(JNIEnv *env, jclass cls) {
    write_through_null(0);
}
