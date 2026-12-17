package vigil.sdk

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.PrintStream
import java.nio.file.Files
import java.util.UUID
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import vigil.sdk.api.JVMFrame
import vigil.sdk.api.SendRecords

class VigilTest {
    private val dir: File = Files.createTempDirectory("vigil").toFile()

    /** vigil refuses a launch that names an empty release: an app with no versionName throws. */
    @Test
    fun anEmptyVersionNameThrowsAtStart() {
        assertEquals("2026.11.14", Vigil.versionOf("2026.11.14"))
        for (none in listOf(null, "")) {
            assertThrows(IllegalStateException::class.java) { Vigil.versionOf(none) }
        }
    }

    @Test
    fun theInstallIdIsKeptAcrossLaunches() {
        val first = Vigil.storedInstallId(File(dir, "vigil"))
        val second = Vigil.storedInstallId(File(dir, "vigil"))
        assertEquals(first.id, second.id)
        assertEquals(listOf(false, false), listOf(first.replaced, second.replaced))
        // the lock the main process and another take turns by; no write left half done
        assertEquals(listOf("install_id", "install_id.lock"), File(dir, "vigil").names().sorted())
    }

    /**
     * Another process than the main one that meets an `install_id` holding no id leaves it to the
     * main process, which replaces it, says so and forgets the settings of the id before; where
     * there is none, it writes the id the main process then reads.
     */
    @Test
    fun anotherProcessReplacesNoInstallId() {
        File(dir, "install_id").writeText("not-a-uuid")
        assertNull(Vigil.otherProcessInstallId(dir))
        assertEquals("not-a-uuid", File(dir, "install_id").readText())
        assertEquals(true, Vigil.storedInstallId(dir).replaced)

        // an id is written holding the lock, which another process waits on: held here, the write
        // meets it (in one JVM, as an overlap)
        val locked = File(dir, "locked").apply { mkdirs() }
        java.io.RandomAccessFile(File(locked, "install_id.lock"), "rw").use { file ->
            file.channel.lock().use {
                assertThrows(java.nio.channels.OverlappingFileLockException::class.java) {
                    Vigil.storedInstallId(locked)
                }
            }
        }

        val fresh = File(dir, "fresh")
        val written = Vigil.otherProcessInstallId(fresh)
        assertEquals(
            Vigil.StoredInstallId(checkNotNull(written), false),
            Vigil.storedInstallId(fresh),
        )
    }

    /**
     * A write the process did not finish left an empty file before the id was renamed into place.
     */
    @Test
    fun anEmptyInstallIdFileIsWrittenAgain() {
        File(dir, "install_id").writeText("")
        val install = Vigil.storedInstallId(dir).id
        assertEquals(36, install.length)
        assertEquals(install, File(dir, "install_id").readText())
    }

    /** vigil refuses a batch whose launch names no lowercase UUID. */
    @Test
    fun anInstallIdFileHoldingNoUuidIsWrittenAgain() {
        for (kept in
            listOf("not-a-uuid", "2E3F4A5B-6C7D-4E8F-9A0B-1C2D3E4F5A6B", "x".repeat(1 shl 20))) {
            File(dir, "install_id").writeText(kept)
            val stored = Vigil.storedInstallId(dir)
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
        val sent = mutableListOf<SendRecords.Input>()
        val executor = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
        val r =
            Vigil.open(
                dir,
                { id, _ -> launchOf("219", installID = id) },
                senderOf { batch ->
                    synchronized(sent) { sent += batch }
                    storedAtOne
                },
                { 1_000L },
                { 1_000L },
                executor,
                1,
            )
        r.tickNow()
        executor.shutdownNow()
        assertEquals(r.installId, File(dir, "install_id").readText())
        assertEquals(
            listOf("vigil.install status=unreadable_id action=new_install"),
            sent.flatMap { it.logs }.map { it.message },
        )
    }

    @Test
    fun theInstallIdBeforeStartFails() {
        val e = assertThrows(IllegalStateException::class.java) { Vigil.installId }
        assertEquals("Vigil.installId before Vigil.start", e.message)
    }

    /** An app does not fail over its logging: a line before start is dropped, and said once. */
    @Test
    fun aLogBeforeStartIsDroppedAndSaidOnce() {
        val said = ByteArrayOutputStream()
        val err = System.err
        System.setErr(PrintStream(said, true))
        try {
            Vigil.log(Vigil.Severity.INFO, "op=app action=start")
            Vigil.log(Vigil.Severity.INFO, "op=app action=start")
        } finally {
            System.setErr(err)
        }
        assertEquals("vigil dropped a line logged before Vigil.start\n", said.toString())
    }

    /**
     * The site is the stack past the SDK's frames, which a renamed class is known by too: an app's
     * logger is a frame of it, its caller the next, at most eight, and an unknown line is none.
     */
    @Test
    fun anErrorsSiteIsTheCallersStackPastTheSDK() {
        val sdk = StackTraceElement(Vigil::class.java.name, "log", "Vigil.kt", 190)
        val logger = StackTraceElement("shop.Log", "e", "Log.kt", 9)
        val caller = StackTraceElement("shop.Checkout", "pay", null, -1)
        val below = (1..10).map { StackTraceElement("shop.Main", "run$it", "Main.kt", it) }
        val site = Vigil.callerSite(arrayOf(sdk, logger, caller) + below)
        assertEquals(8, site.frames.size)
        assertEquals(JVMFrame("shop.Log", "e", "Log.kt", 9), site.frames[0])
        assertEquals(JVMFrame("shop.Checkout", "pay", null, null), site.frames[1])
    }

    @Test
    fun eachSeverityIsItsWireValue() {
        assertEquals(
            listOf("info", "warn", "error", "fatal"),
            Vigil.Severity.entries.map { it.wire.rawValue },
        )
    }
}
