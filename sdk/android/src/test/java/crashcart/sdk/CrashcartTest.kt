package crashcart.sdk

import crashcart.sdk.api.JVMFrame
import crashcart.sdk.api.SendBatch
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.PrintStream
import java.nio.file.Files
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class CrashcartTest {
    private val dir: File = Files.createTempDirectory("crashcart").toFile()

    @Test
    fun theInstallIdIsKeptAcrossLaunches() {
        val first = Crashcart.storedInstallId(File(dir, "crashcart"))
        val second = Crashcart.storedInstallId(File(dir, "crashcart"))
        assertEquals(first.id, second.id)
        assertEquals(listOf(false, false), listOf(first.replaced, second.replaced))
        assertEquals(listOf("install_id"), File(dir, "crashcart").names())
    }

    /**
     * A write the process did not finish left an empty file before the id was renamed into place.
     */
    @Test
    fun anEmptyInstallIdFileIsWrittenAgain() {
        File(dir, "install_id").writeText("")
        val install = Crashcart.storedInstallId(dir).id
        assertEquals(36, install.length)
        assertEquals(install, File(dir, "install_id").readText())
    }

    /** crashcart refuses a batch whose launch names no lowercase UUID. */
    @Test
    fun anInstallIdFileHoldingNoUuidIsWrittenAgain() {
        for (kept in
            listOf("not-a-uuid", "2E3F4A5B-6C7D-4E8F-9A0B-1C2D3E4F5A6B", "x".repeat(1 shl 20))) {
            File(dir, "install_id").writeText(kept)
            val stored = Crashcart.storedInstallId(dir)
            val install = stored.id
            assertEquals(true, stored.replaced)
            assertEquals(install, UUID.fromString(install).toString())
            assertEquals(install, File(dir, "install_id").readText())
        }
    }

    /**
     * An `install_id` that cannot be read at all, a directory in its place, is replaced by a new
     * install, said in a warn line, rather than stopping every later launch's recording.
     */
    @Test
    fun anUnreadableInstallIdIsANewInstallAndSaysSo() {
        File(dir, "install_id/inside").mkdirs()
        val sent = mutableListOf<SendBatch.Input>()
        val executor = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
        val r =
            Crashcart.open(
                dir,
                { launchOf("219", installID = it) },
                { batch ->
                    synchronized(sent) { sent += batch }
                    Sent.Stored
                },
                { 1_000L },
                executor,
            )
        r.tickNow()
        executor.shutdownNow()
        assertEquals(r.installId, File(dir, "install_id").readText())
        assertEquals(
            listOf("crashcart.install status=unreadable_id action=new_install"),
            sent.flatMap { it.logs }.map { it.message },
        )
    }

    @Test
    fun theInstallIdBeforeStartFails() {
        val e = assertThrows(IllegalStateException::class.java) { Crashcart.installId }
        assertEquals("Crashcart.installId before Crashcart.start", e.message)
    }

    /** An app does not fail over its logging: a line before start is dropped, and said once. */
    @Test
    fun aLogBeforeStartIsDroppedAndSaidOnce() {
        val said = ByteArrayOutputStream()
        val err = System.err
        System.setErr(PrintStream(said, true))
        try {
            Crashcart.log(Crashcart.Severity.INFO, "op=app action=start")
            Crashcart.log(Crashcart.Severity.INFO, "op=app action=start")
        } finally {
            System.setErr(err)
        }
        assertEquals("crashcart dropped a line logged before Crashcart.start\n", said.toString())
    }

    /**
     * The site is the stack past the SDK's frames, which a renamed class is known by too: an app's
     * logger is a frame of it, its caller the next, at most eight, and an unknown line is none.
     */
    @Test
    fun anErrorsSiteIsTheCallersStackPastTheSDK() {
        val sdk = StackTraceElement(Crashcart::class.java.name, "log", "Crashcart.kt", 190)
        val logger = StackTraceElement("shop.Log", "e", "Log.kt", 9)
        val caller = StackTraceElement("shop.Checkout", "pay", null, -1)
        val below = (1..10).map { StackTraceElement("shop.Main", "run$it", "Main.kt", it) }
        val site = Crashcart.callerSite(arrayOf(sdk, logger, caller) + below)
        assertEquals(8, site.frames.size)
        assertEquals(JVMFrame("shop.Log", "e", "Log.kt", 9), site.frames[0])
        assertEquals(JVMFrame("shop.Checkout", "pay", null, null), site.frames[1])
    }

    @Test
    fun eachSeverityIsItsWireValue() {
        assertEquals(
            listOf("info", "warn", "error", "fatal"),
            Crashcart.Severity.entries.map { it.wire.rawValue },
        )
    }
}
