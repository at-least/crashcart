package vigil.sdk

import android.app.ActivityManager
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.os.Build
import android.os.Process
import android.os.SystemClock
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.atomic.AtomicBoolean
import vigil.sdk.api.AndroidBuild
import vigil.sdk.api.Environment
import vigil.sdk.api.JVMFrame
import vigil.sdk.api.JVMSite
import vigil.sdk.api.Launch
import vigil.sdk.api.LogSeverity
import vigil.sdk.api.Platform

/**
 * vigil's SDK. An app calls [start] once, first thing in `Application.onCreate`, then [log] and
 * [operation].
 *
 * vigil's SDK names the install itself (a random UUID kept until the app is deleted, never an
 * account), and reads the release as `versionName` and `versionCode`, the version and build the
 * app's release step registers; a debuggable build's environment is `debug`, any other
 * `production`.
 */
public object Vigil {
    public enum class Severity(internal val wire: LogSeverity) {
        INFO(LogSeverity.info),
        WARN(LogSeverity.warn),
        ERROR(LogSeverity.error),
        FATAL(LogSeverity.fatal),
    }

    @Volatile private var recorder: Recorder? = null

    /** This process is another of the app's than its main one: it records no lines. */
    @Volatile private var otherProcess: String? = null

    /**
     * The id `vigil logs --install` reads this install's lines by; a crash's event is of the same
     * install.
     */
    public val installId: String
        get() =
            recorder?.installId
                ?: checkNotNull(otherInstallId) { "Vigil.installId before Vigil.start" }

    /** The install's id in another process than the main one, which keeps no recorder. */
    @Volatile private var otherInstallId: String? = null

    /**
     * Starts recording this launch for the vigil server at [url] (`https://vigil.example.com`),
     * sent under [key], the project's ingest key.
     *
     * A disk that cannot be written does not fail the app: it is one line on System.err, [log]
     * drops its lines for the launch, and [installId] lasts for the launch. A second [start]
     * throws, as [installId] before [start] does.
     *
     * Only the app's main process records. In another (a `:remote` service, WorkManager's or
     * LeakCanary's process, whose `Application.onCreate` runs this too) [start] plants the release
     * and keeps an uncaught exception's stack for Android's record of that process, which the main
     * process sends; its [log] lines are dropped, said once. Two processes on one queue would
     * delete each other's files and count two sessions a launch.
     */
    public fun start(context: Context, url: String, key: String) {
        check(recorder == null && otherProcess == null) { "Vigil.start was called twice" }
        val pkg = context.packageManager.getPackageInfo(context.packageName, 0)
        val debuggable = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        val release =
            PlantedRelease(
                version = versionOf(pkg.versionName),
                build = versionCode(pkg).toString(),
            )
        val launch = { installID: String, sampling: Sampling ->
            Launch(
                installID = installID,
                version = release.version,
                build = release.build,
                environment = if (debuggable) Environment.debug else Environment.production,
                osVersion = cut(Build.VERSION.RELEASE.orEmpty(), MAX_FIELD_CHARS),
                deviceModel = cut(Build.MODEL.orEmpty(), MAX_FIELD_CHARS),
                platform = Platform.android(AndroidBuild(r8MapID = r8MapId())),
                sampled = sampling.sampled,
                rate = sampling.rate,
                threshold = sampling.threshold,
            )
        }
        val dir = File(context.noBackupFilesDir, "vigil")
        val exitRecords = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        val am = context.getSystemService(ActivityManager::class.java)
        val process = processName()
        if (process != null && process != context.packageName) {
            startOtherProcess(process, dir, exitRecords, am, release)
            return
        }
        val r =
            open(
                dir,
                launch,
                HttpSender(url, key),
                System::currentTimeMillis,
                // since boot, deep sleep included: an operation the user waited on through it took
                // that long
                SystemClock::elapsedRealtime,
                // a daemon thread that lives as long as the process: nothing shuts it down, and it
                // keeps no process alive
                Executors.newSingleThreadScheduledExecutor { run ->
                    Thread(run, "vigil").apply { isDaemon = true }
                },
                Process.myPid().toLong(),
            )
        recorder = r
        if (exitRecords) {
            // before anything else of the launch: a process that dies right after start is the
            // one whose release matters most
            plantRelease(am, release)
            r.reportExits { queued -> readExits(am, queued) }
        }
        Thread.setDefaultUncaughtExceptionHandler(
            CrashHandler(Thread.getDefaultUncaughtExceptionHandler()) { thread, e ->
                // without exit records (before Android 11) nothing would read the kept stack
                if (exitRecords) r.keepCrash(Process.myPid().toLong(), e)
                r.log(
                    Severity.FATAL,
                    "vigil.crash thread=${thread.name}",
                    e,
                    crashSiteOf(e, exitRecords),
                )
                r.drain(CRASH_DRAIN_MS)
            },
        )
    }

    /** [start] in another process than the app's main one, as [start] says. */
    private fun startOtherProcess(
        process: String,
        dir: File,
        exitRecords: Boolean,
        am: ActivityManager,
        release: PlantedRelease,
    ) {
        otherInstallId =
            try {
                otherProcessInstallId(dir)
                    ?: UUID.randomUUID().toString().also {
                        System.err.println(
                            "vigil read no install id in process $process, and left it to the " +
                                "main process to replace: this process names itself $it",
                        )
                    }
            } catch (e: IOException) {
                UUID.randomUUID().toString().also {
                    System.err.println(
                        "vigil could not write the install's id in process $process ($e): this " +
                            "process names itself $it",
                    )
                }
            }
        otherProcess = process
        if (exitRecords) plantRelease(am, release)
        Thread.setDefaultUncaughtExceptionHandler(
            otherProcessHandler(
                dir,
                exitRecords,
                { Process.myPid().toLong() },
                System::currentTimeMillis,
                Thread.getDefaultUncaughtExceptionHandler(),
            ),
        )
    }

    /**
     * Another process's handler: it keeps the crash's stack in the main process's directory, under
     * its own pid, written whole, so the main process's next launch joins it to the record.
     */
    internal fun otherProcessHandler(
        dir: File,
        exitRecords: Boolean,
        pid: () -> Long,
        now: () -> Long,
        previous: Thread.UncaughtExceptionHandler?,
    ): CrashHandler =
        CrashHandler(previous) { _, e -> if (exitRecords) keepCrash(dir, pid(), now(), e) }

    /** This process's name, from the kernel: `Application.getProcessName` is API 28's. */
    private fun processName(): String? =
        try {
            File("/proc/self/cmdline").readText().substringBefore('\u0000').ifEmpty { null }
        } catch (e: IOException) {
            System.err.println("vigil could not read its process's name, taken as main: $e")
            null
        }

    /**
     * Records [message] at [severity], to be sent in a batch. Before [start] the line is dropped,
     * and the first such line is said once on System.err: a line logged too early does not fail the
     * app.
     *
     * A line at or above the service's threshold (`ERROR` until vigil has answered, and as `vigil
     * service set` changes it, from the first launch after vigil's next answer reaches the install,
     * within a day) is also an error vigil groups by where it was logged, the caller's stack, and
     * judges as it does a crash: the first one a launch logs at a site is sent as a report of its
     * own. Only these take the stack, which costs a Throwable.
     */
    // a Java app calls it without attributes too
    @JvmOverloads
    public fun log(
        severity: Severity,
        message: String,
        attributes: Map<String, String> = emptyMap(),
    ) {
        val r = recording("a line logged") ?: return
        r.log(severity, message, null, siteOf(severity, r.threshold), attributes)
    }

    /**
     * Begins the operation [name] (a purchase, a sign-in, a sync: the app's own words, at most 128
     * bytes; its first 32 attributes by key, a key at most 128 bytes, a value 1,024, each cut past
     * it) and answers it. The app puts its [Operation.traceparent] and [Operation.tracestate] on
     * each request the operation makes, so the server's side is the same trace, and calls
     * [Operation.end] once it ends. A line logged while it runs, and no later one begun, carries
     * its trace and span. One the launch never ends is sent by the next launch as `failed("not
     * ended")`. One named "", or begun while 100 others run, is not recorded, said in a `warn`
     * line.
     *
     * Before [start], and in a process other than the main one, the operation is dropped, said once
     * on System.err as a line is, and its headers name a trace no launch records.
     */
    @JvmOverloads
    public fun operation(name: String, attributes: Map<String, String> = emptyMap()): Operation {
        val r = recording("an operation begun") ?: return Operation.unrecorded()
        return r.begin(name, attributes)
    }

    /** The recorder, or null after saying once on System.err that [what] was dropped. */
    private fun recording(what: String): Recorder? {
        val r = recorder
        val other = otherProcess
        if (other != null) {
            if (!droppedBeforeStart.getAndSet(true)) {
                System.err.println(
                    "vigil dropped $what in process $other: lines and operations are recorded " +
                        "in the main process alone",
                )
            }
            return null
        }
        if (r == null) {
            if (!droppedBeforeStart.getAndSet(true)) {
                System.err.println("vigil dropped $what before Vigil.start")
            }
            return null
        }
        return r
    }

    /** How an operation ended: [Ok], or [Failed] with why, which the brief shows. */
    public sealed interface Outcome {
        public data object Ok : Outcome

        public data class Failed(public val reason: String) : Outcome
    }

    /**
     * An operation [operation] began. [traceparent] is the W3C header, `00-<trace id>-<span
     * id>-<flags>`, its flags `01` where the launch is sampled; [tracestate] is vigil's entry,
     * `vigil=s:android;r:<rate>`, so a server follows the launch's sampling, or null where the
     * launch samples by no settings, whose rate is no rate vigil set (a server then samples the
     * trace by its own).
     */
    public class Operation
    internal constructor(
        public val traceparent: String,
        public val tracestate: String?,
        private val ended: (Outcome) -> Unit,
    ) {
        /**
         * Records the operation with [outcome] and its duration; a second call records nothing, as
         * the recorder keeps the operation until its first.
         */
        @JvmOverloads
        public fun end(outcome: Outcome = Outcome.Ok) {
            ended(outcome)
        }

        internal companion object {
            /** An operation no launch records: its trace is unsampled, as nothing will send it. */
            fun unrecorded(): Operation {
                val ids = SpanIds.random()
                return Operation(ids.traceparent(sampled = false), null) {}
            }
        }
    }

    /**
     * Where an uncaught [e] is a logged error: at its own frames, where Android keeps no exit
     * record (before Android 11), so a launch outside the sample sends it too; else nowhere, as the
     * next launch sends the exit record with the kept stack.
     */
    internal fun crashSiteOf(e: Throwable, exitRecords: Boolean): JVMSite? =
        // vigil refuses a site with no frame: a throwable made without its stack has none
        if (exitRecords || e.stackTrace.isEmpty()) null else callerSite(e.stackTrace)

    /** Where a line at or above [threshold] was logged, read from here; none under it. */
    internal fun siteOf(severity: Severity, threshold: LogSeverity): JVMSite? =
        if (severity.wire.rank() >= threshold.rank()) callerSite(Throwable().stackTrace) else null

    private val droppedBeforeStart = AtomicBoolean(false)

    /**
     * Where the app logged an error: [stack], taken in [log], past this SDK's frames, innermost
     * first, at most [MAX_SITE_FRAMES] as the API takes. The SDK's frames are known by this class's
     * name at run time, which R8 may have renamed; the frames are sent as they ran, and vigil
     * retraces them with the release's mapping. A wrapper of the app's own is a frame of the site,
     * so the frames go past it to its caller.
     */
    internal fun callerSite(stack: Array<StackTraceElement>): JVMSite {
        val sdk = Vigil::class.java.name
        return JVMSite(
            frames =
                stack
                    .dropWhile { it.className == sdk }
                    .take(MAX_SITE_FRAMES)
                    .map {
                        JVMFrame(
                            className = it.className,
                            method = it.methodName,
                            file = it.fileName,
                            line = it.lineNumber.takeIf { line -> line >= 0 }?.toLong(),
                        )
                    },
        )
    }

    private const val MAX_SITE_FRAMES = 8

    /**
     * [start]'s disk work, apart from it so that a test runs it without a Context. [launch] is
     * given the install's id and its sampling by the kept settings, both read here; [pid] is this
     * process's.
     */
    internal fun open(
        dir: File,
        launch: (installID: String, sampling: Sampling) -> Launch,
        sender: Sender,
        now: () -> Long,
        elapsedMs: () -> Long,
        executor: ScheduledExecutorService,
        pid: Long,
    ): Recorder {
        var diskFailure: IOException? = null
        val stored =
            try {
                storedInstallId(dir)
            } catch (e: IOException) {
                diskFailure = e
                StoredInstallId(UUID.randomUUID().toString(), replaced = false)
            }
        // a new id asks for its own settings: the id before it's go, so a launch after one that
        // got no answer takes none of them either; one that cannot go is said, and this launch
        // still takes none
        if (stored.replaced) {
            try {
                KeptSettings.forget(dir)
            } catch (e: IOException) {
                System.err.println(
                    "vigil could not delete the settings of the install id before: $e",
                )
            }
        }
        // no settings kept, or none read, is an install vigil has not answered yet
        val kept = if (diskFailure == null && !stored.replaced) KeptSettings.read(dir) else null
        val sampling = Sampling.of(stored.id, kept, now())
        val r =
            Recorder(
                dir,
                launch(stored.id, sampling),
                sender,
                now,
                elapsedMs,
                executor,
                pid,
                kept,
                sampling.budgets,
            )
        if (diskFailure == null) r.start() else r.stop(diskFailure)
        if (stored.replaced) {
            r.log(
                Severity.WARN,
                "vigil.install status=unreadable_id action=new_install",
                null,
                null,
            )
        }
        return r
    }

    /** The install's id as `install_id` holds it, or null where it holds none: nothing written. */
    internal fun readInstallId(dir: File): String? {
        val file = File(dir, "install_id")
        val kept =
            try {
                if (file.isFile && file.length() <= UUID_CHARS) file.readText() else ""
            } catch (expected: IOException) {
                ""
            }
        return kept.takeIf { isInstallId(it) }
    }

    /** The install's id, and whether a file that held none was replaced by it. */
    internal data class StoredInstallId(val id: String, val replaced: Boolean)

    /**
     * The install's id, kept in `install_id`; a file that holds no lowercase UUID (empty, as was
     * met, cut, or a directory in its place) is replaced by a new id, as vigil refuses a batch
     * whose launch names none: stopping instead would stop every later launch. Only a disk that
     * cannot be written throws.
     */
    internal fun storedInstallId(dir: File): StoredInstallId {
        // an id kept is read whole without the lock (it is renamed into place): the lock is taken
        // only to write one, so a disk that takes no write still reads it
        readInstallId(dir)?.let {
            return StoredInstallId(it, replaced = false)
        }
        return holdingInstallIdLock(dir) {
            val file = File(dir, "install_id")
            readInstallId(dir)?.let {
                return@holdingInstallIdLock StoredInstallId(it, replaced = false)
            }
            val replaced = file.exists()
            if (replaced) file.deleteRecursively()
            StoredInstallId(writtenInstallId(file), replaced)
        }
    }

    /**
     * The install's id in another process than the main one: the id kept, or one written where none
     * is, as the main process would. An `install_id` that holds none is left to the main process,
     * which replaces it and forgets the settings kept for the id before: null.
     */
    internal fun otherProcessInstallId(dir: File): String? {
        readInstallId(dir)?.let {
            return it
        }
        return holdingInstallIdLock(dir) {
            val file = File(dir, "install_id")
            readInstallId(dir) ?: if (file.exists()) null else writtenInstallId(file)
        }
    }

    private fun writtenInstallId(file: File): String =
        UUID.randomUUID().toString().also { writeAtomically(file, it.toByteArray()) }

    /**
     * Runs [body] holding `install_id.lock`: the main process and another of the app's start
     * together, and two that each wrote an id would race on `install_id.tmp`, or keep two ids.
     */
    private fun <T> holdingInstallIdLock(dir: File, body: () -> T): T {
        dir.mkdirs()
        RandomAccessFile(File(dir, "install_id.lock"), "rw").use { file ->
            val lock = file.channel.lock()
            try {
                return body()
            } finally {
                lock.release()
            }
        }
    }

    /**
     * The release's version, the app's `versionName`: one that is none, or empty, throws at
     * [start], as vigil refuses a launch that names an empty release, every batch of it.
     */
    internal fun versionOf(versionName: String?): String {
        check(!versionName.isNullOrEmpty()) {
            "Vigil.start: the app names no versionName, and vigil refuses a launch with an empty " +
                "version; set versionName in the app's build.gradle defaultConfig"
        }
        return cut(versionName, MAX_FIELD_CHARS)
    }

    /** PackageInfoCompat.getLongVersionCode without androidx: versionCodeMajor is from API 28 */
    @Suppress("DEPRECATION")
    private fun versionCode(pkg: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) pkg.longVersionCode else pkg.versionCode.toLong()

    private const val MAX_FIELD_CHARS = 256

    private const val UUID_CHARS = 36

    private fun isInstallId(text: String): Boolean =
        try {
            UUID.fromString(text).toString() == text
        } catch (expected: IllegalArgumentException) {
            false
        }
}

/**
 * The crash is a line, and its stack kept for the exit record, written before the process ends; the
 * handler before this one (the system's, which ends the process) runs after it whatever this one's
 * work throws: a crashed thread left without it neither ends the process nor leaves a record of the
 * crash. What the work threw goes on past it, where the JVM ignores it.
 */
internal class CrashHandler(
    private val previous: Thread.UncaughtExceptionHandler?,
    private val work: (Thread, Throwable) -> Unit,
) : Thread.UncaughtExceptionHandler {
    override fun uncaughtException(thread: Thread, e: Throwable) {
        try {
            work(thread, e)
        } finally {
            previous?.uncaughtException(thread, e)
        }
    }
}

private const val CRASH_DRAIN_MS = 500L
