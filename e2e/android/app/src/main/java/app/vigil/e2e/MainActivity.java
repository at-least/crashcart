package app.vigil.e2e;

import android.app.Activity;
import android.os.Bundle;
import vigil.sdk.Vigil;

// Launched by the test: `-e vigil <url>` and `-e key <ingest key>` always,
// `-e crash jvm|native` to die. A launch without crash logs an error inside an
// operation and sends Android's records of the launches that died.
public final class MainActivity extends Activity {
    static {
        System.loadLibrary("crasher");
    }

    private static native void crashNative();

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Vigil.INSTANCE.start(getApplicationContext(), getIntent().getStringExtra("vigil"), getIntent().getStringExtra("key"));
        String crash = getIntent().getStringExtra("crash");
        if ("jvm".equals(crash)) {
            CartLoader.load(null);
        } else if (crash == null) {
            Vigil.Operation saving = Vigil.INSTANCE.operation("e2e.save");
            CartSaver.save(null);
            saving.end();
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
