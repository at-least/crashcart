# Android reports from the e2e app

Recorded from the e2e app (e2e/android) on the API 34 emulator while vigil was named crashcart, when the app's
package was `app.crashcart.e2e`: `anr.txt` (an ANR's text dump), `tombstone.pb` (a native crash's tombstone) and
`../symbolicate/libcrasher.so` (the library that crash was in, its JNI function `Java_app_crashcart_e2e_…`) name that
package, and the tests that read them expect it. They are recorded bytes and stay as they are.
