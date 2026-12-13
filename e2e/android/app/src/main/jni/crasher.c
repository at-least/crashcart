#include <jni.h>

// The test expects crashcart to name this function and line from the
// uploaded symbol file
__attribute__((noinline)) static void write_through_null(volatile int *p) {
    *p = 42;
}

JNIEXPORT void JNICALL Java_app_crashcart_e2e_MainActivity_crashNative(JNIEnv *env, jclass cls) {
    write_through_null(0);
}
