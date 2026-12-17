package vigil.sdk

import java.io.File
import java.nio.file.Files
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import vigil.sdk.Vigil.Severity
import vigil.sdk.api.SendRecords

/** Launches over one directory, each of which may end before its recorder's first tick. */
class LaunchTest {
    private val dir: File = Files.createTempDirectory("vigil").toFile()
    private val sent = mutableListOf<SendRecords.Input>()

    @Volatile private var answer: Sent = storedAtOne

    @Volatile private var nowMs = 1_765_400_000_000L
    private val executors = mutableListOf<ScheduledExecutorService>()

    private fun launch(): Recorder {
        val executor = Executors.newSingleThreadScheduledExecutor()
        executors += executor
        return Recorder(
            dir,
            launchOf("219"),
            senderOf { batch ->
                synchronized(sent) { sent += batch }
                answer
            },
            { nowMs },
            { nowMs },
            executor,
            1,
            null,
            null,
        )
    }

    @After
    fun endTheLaunches() {
        executors.forEach { it.shutdownNow() }
    }

    private fun queuedBytes() =
        dir.listFiles { f -> f.name.endsWith(".batch") }.orEmpty().sumOf { it.length() }

    /**
     * A launch that dies before its first tick (an app crashing at start) still sends its start and
     * the records it read, and a run of such launches while vigil cannot take them keeps the disk
     * within the cap: the recorder sends, and trims, at start and once records are queued.
     */
    @Test
    fun launchesThatDieBeforeATickSendTheirCrashesAndKeepTheCap() {
        val trace = "A".repeat(MAX_TRACE_BYTES * 4 / 3)
        for (pid in 1L..2L) {
            val r = launch()
            r.start()
            r.reportExits { listOf(exitOf(pid, nowMs - 1_000, reason = 4, traceBase64 = trace)) }
            r.drain(10_000)
            nowMs += 5_000
        }
        assertEquals(2, sent.count { it.launchStart })
        assertEquals(listOf(1L, 2L), sent.flatMap { it.exits }.map { it.pid })

        answer = Sent.Later("offline")
        for (pid in 3L..10L) {
            val r = launch()
            r.start()
            r.reportExits { listOf(exitOf(pid, nowMs - 1_000, reason = 4, traceBase64 = trace)) }
            r.drain(10_000)
            nowMs += 5_000
            assertTrue(
                "${queuedBytes()} bytes after launch $pid",
                queuedBytes() <= BATCH_LIMIT_BYTES,
            )
        }
    }

    /**
     * The crash handler passes the crash on to the handler before it (the system's, which ends the
     * process) whatever its own work throws: a throwable whose toString throws, as an
     * OutOfMemoryError while the stack is written would.
     */
    @Test
    fun aCrashHandlerThatThrowsStillPassesTheCrashOn() {
        val r = launch()
        r.start()
        val crash =
            object : RuntimeException("x") {
                override fun toString(): String = error("toString throws")
            }
        var passedOn: Throwable? = null
        val handler =
            CrashHandler({ _, e -> passedOn = e }) { _, e ->
                r.keepCrash(4711, e)
                r.log(Severity.FATAL, "crash", e, null)
            }
        val thrown = runCatching { handler.uncaughtException(Thread.currentThread(), crash) }
        assertTrue("the crash reached the handler before", passedOn === crash)
        assertTrue("the work's throw went on, for the JVM to ignore", thrown.isFailure)
    }

    /**
     * Another process of the app records nothing of its own: its crash's stack is kept in the main
     * process's directory under its pid, and the main process's next launch sends it with Android's
     * record of that process, one start and one queue a launch.
     */
    @Test
    fun anotherProcesssCrashIsSentByTheMainProcessWithItsStack() {
        val main = launch()
        main.start()
        main.drain(5_000)
        var passedOn: Throwable? = null
        val other =
            Vigil.otherProcessHandler(dir, true, { 5001 }, { nowMs }) { _, e -> passedOn = e }
        val crash = IllegalStateException("the remote service broke")
        other.uncaughtException(Thread.currentThread(), crash)
        assertTrue("the crash reached the handler before", passedOn === crash)
        assertEquals(listOf("crash-5001"), dir.names().filter { it.startsWith("crash-") })

        val next = launch()
        next.start()
        next.reportExits { listOf(exitOf(5001, nowMs + 100, reason = 4)) }
        next.drain(5_000)
        val record = sent.flatMap { it.exits }.single()
        assertTrue(
            "the kept stack: ${record.javaStackTrace}",
            record.javaStackTrace.orEmpty().contains("the remote service broke"),
        )
        assertEquals(2, sent.count { it.launchStart })
    }
}
