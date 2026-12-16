package app.crashcart.e2e;

import android.app.Activity;
import android.os.Bundle;
import crashcart.sdk.Crashcart;

// Launched by the test: `-e crashcart <url>` and `-e key <ingest key>` always,
// `-e crash jvm|native` to die. A launch without crash logs an error and sends
// Android's records of the launches that died.
public final class MainActivity extends Activity {
    static {
        System.loadLibrary("crasher");
    }

    private static native void crashNative();

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Crashcart.INSTANCE.start(getApplicationContext(), getIntent().getStringExtra("crashcart"), getIntent().getStringExtra("key"));
        String crash = getIntent().getStringExtra("crash");
        if ("jvm".equals(crash)) {
            CartLoader.load(null);
        } else if (crash == null) {
            CartSaver.save(null);
        } else if ("native".equals(crash)) {
            // The activity manager starts the process of a top activity that died unresumed
            // again, with this intent, when it hears of the death before debuggerd's report of
            // the crash: a launch and a crash the test did not make. It starts none for an
            // activity that is finishing, which it is once finish() returns.
            finish();
            crashNative();
        }
    }
}
