@file:OptIn(kotlin.time.ExperimentalTime::class)

package vigil.sdk

import java.io.File
import java.io.IOException
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import vigil.sdk.api.BatchRecord
import vigil.sdk.api.JVMFrame
import vigil.sdk.api.JVMSite
import vigil.sdk.api.LogSite
import vigil.sdk.api.LoggedError

class LogQueueTest {
    private val dir: File = Files.createTempDirectory("logqueue").toFile()

    private fun launch(version: String) = launchOf(version)

    private fun line(body: String) = lineOf(body)

    private fun LogQueue.readBack(batch: File) = checkNotNull(read(batch))

    /**
     * A problem outside the sample goes with its context while the batch fits the cap, and without
     * it past the cap: the problem is worth more than the lines before it, and a batch past the cap
     * is never sent.
     */
    @Test
    fun aContextThatWouldPassTheCapIsLeftOutAndTheProblemSent() {
        val logged = loggedAt(5)
        for ((lineChars, contextLines) in listOf(10 to 3, 2_000 to 0)) {
            val folder = Files.createTempDirectory("logqueue").toFile()
            val q = LogQueue(folder, 4_000)
            q.open(launch("219").copy(sampled = false), nowMs = 10, pid = 1)
            repeat(3) { q.append(line("x".repeat(lineChars))) }
            q.release(
                checkNotNull(q.hold(BatchRecord.loggedError(logged))) { "the problem was held" },
                count = 1,
            )
            assertEquals(1, q.batches().size)
            val batch = q.readBack(q.batches().single())
            assertEquals("lines of $lineChars characters", contextLines, batch.logs.size)
            assertEquals(listOf("card declined"), batch.loggedErrors.map { it.message })
            assertEquals("a problem sent is not too large", 0, q.takeTooLarge())
        }
    }

    /**
     * A held problem's count, written 1, is rewritten at its release: the batch was written with
     * room for the count's widest, so no count carries it past the cap, where it would be dropped
     * unsent. Each width of context is tried, so one lands within a count's digits of the cap.
     */
    @Test
    fun aCountedBatchStaysWithinTheCap() {
        val cap = 4_000L
        val past =
            (900..1_400).filter { lineChars ->
                val folder = Files.createTempDirectory("logqueue").toFile()
                val q = LogQueue(folder, cap)
                q.open(launch("219").copy(sampled = false), nowMs = 10, pid = 1)
                repeat(3) { q.append(line("x".repeat(lineChars))) }
                val held = checkNotNull(q.hold(BatchRecord.loggedError(loggedAt(5))))
                q.release(held, count = Long.MAX_VALUE)
                val sizes = q.batches().map { it.length() }
                folder.deleteRecursively()
                sizes.any { it > cap }
            }
        assertEquals(
            "the widths of context whose counted batch passed the cap",
            emptyList<Int>(),
            past,
        )
    }

    /**
     * A logged error held, counted and written as a batch, then killed before its held file went:
     * the next launch keeps the batch with its count.
     */
    @Test
    fun aCountedBatchOutlivesItsHeldFile() {
        val q = LogQueue(dir, Long.MAX_VALUE)
        q.open(launch("219").copy(sampled = false), nowMs = 10, pid = 1)
        val held =
            checkNotNull(q.hold(BatchRecord.loggedError(loggedAt(5)))) { "the problem was held" }
        val body = held.readBytes()
        q.release(held, count = 3)
        held.writeBytes(body)
        val next = LogQueue(dir, Long.MAX_VALUE)
        next.open(launch("219").copy(sampled = false), nowMs = 20, pid = 2)
        assertEquals(
            listOf(3L),
            next.batches().flatMap { next.readBack(it).loggedErrors }.map { it.count },
        )
        assertEquals(emptyList<String>(), dir.list().orEmpty().filter { it.endsWith(".held") })
    }

    /**
     * A process killed mid-write leaves a partial line: the next launch seals the lines before it
     * under the launch that wrote them, says how many it could not read, and starts its own.
     */
    @Test
    fun aKilledLaunchsLinesAreSealedUnderItsOwnReleaseByTheNext() {
        val first = LogQueue(dir, Long.MAX_VALUE)
        first.open(launch("219"), nowMs = 10, pid = 1)
        first.append(line("a"))
        first.append(line("b"))
        File(dir, "current.lines").appendBytes("{\"at".toByteArray())

        val second = LogQueue(dir, Long.MAX_VALUE)
        val left = second.open(launch("220"), nowMs = 20, pid = 1)
        assertEquals(LogQueue.SealResult(sealed = true, unreadableLines = 1), left)
        second.append(line("c"))
        second.seal()

        val batches = second.batches().map { second.readBack(it) }
        assertEquals(
            listOf(
                Triple("219", true, emptyList()),
                Triple("219", false, listOf(line("a"), line("b"))),
                Triple("220", true, emptyList()),
                Triple("220", false, listOf(line("c"))),
            ),
            batches.map { Triple(it.launch.version, it.launchStart, it.logs) },
        )
        val ids = batches.map { it.batchID }
        assertEquals("each batch has its own id: $ids", 4, ids.toSet().size)
    }

    /**
     * Lines whose launch cannot be read (an older SDK's file) are dropped and counted, and the
     * launch records as any other.
     */
    @Test
    fun linesOfALaunchThatCannotBeReadAreDroppedAndCounted() {
        File(dir, "current.launch").writeText("""{"install_id":"install-1","release":"1.2+34"}""")
        File(dir, "current.lines").writeText("""{"at":1,"severity":"info","message":"x"}""" + "\n")
        val q = LogQueue(dir, Long.MAX_VALUE)
        assertEquals(
            LogQueue.SealResult(sealed = false, unreadableLines = 1),
            q.open(launch("220"), nowMs = 20, pid = 1),
        )
        assertEquals(
            listOf("220" to true),
            q.batches().map { q.readBack(it).let { b -> b.launch.version to b.launchStart } },
        )
    }

    /** A batch vigil would refuse for its size is never sealed. */
    @Test
    fun aBatchPastTheCapIsNeverSealed() {
        val q = LogQueue(dir, 1024)
        q.open(launch("219"), nowMs = 10, pid = 1)
        q.append(line("a".repeat(1024)))
        assertEquals(LogQueue.SealResult(sealed = false, unreadableLines = 0), q.seal())
        assertEquals("the start's batch alone", 1, q.batches().size)
        assertEquals(
            "the batch too large to seal is counted, once",
            listOf(1, 0),
            List(2) { q.takeTooLarge() },
        )
    }

    /**
     * A batch exactly at the cap is sealed, as vigil takes one at its limit; a byte past it is not.
     */
    @Test
    fun aBatchAtTheCapIsSealedAndOneAByteShortOfRoomIsNot() {
        val measure = LogQueue(Files.createTempDirectory("measure").toFile(), Long.MAX_VALUE)
        measure.open(launch("219"), nowMs = 10, pid = 1)
        measure.append(line("x".repeat(500)))
        measure.seal()
        val size = measure.batches().maxOf { it.length() }
        for ((cap, sealed) in listOf(size to true, size - 1 to false)) {
            val q = LogQueue(Files.createTempDirectory("cap").toFile(), cap)
            q.open(launch("219"), nowMs = 10, pid = 1)
            q.append(line("x".repeat(500)))
            assertEquals("a cap of $cap bytes", sealed, q.seal().sealed)
        }
    }

    /** Batches sealed within one millisecond still come back in the order they were sealed. */
    @Test
    fun batchesComeBackInTheOrderTheyWereSealed() {
        val q = LogQueue(dir, Long.MAX_VALUE)
        q.open(launch("219"), nowMs = 10, pid = 1)
        val sealed = (1..300).map { "line $it" }
        for (body in sealed) {
            q.append(line(body))
            q.seal()
        }
        assertEquals(
            sealed,
            q.batches().drop(1).map { q.readBack(it).logs.single().message },
        )
    }

    @Test
    fun trimDeletesTheOldestBatchesPastTheCap() {
        val q = LogQueue(dir, Long.MAX_VALUE)
        q.open(launch("219"), nowMs = 10, pid = 1)
        q.batches().single().delete()
        q.append(line("old"))
        q.seal()
        Thread.sleep(2)
        q.append(line("new"))
        q.seal()
        val newest = q.batches().last()
        val capped = LogQueue(dir, newest.length())
        assertEquals(LogQueue.Dropped(lines = 1), capped.trim())
        assertEquals(
            listOf("new"),
            capped.batches().map { capped.readBack(it).logs.single().message },
        )
    }

    /**
     * A record is queued once whatever the device's clock said: one stamped years ahead by a clock
     * later corrected hides no record after it, and Android's history given again queues nothing.
     */
    @Test
    fun aRecordStampedInTheFutureHidesNoLaterRecord() {
        val q = LogQueue(dir, Long.MAX_VALUE)
        q.open(launch("219"), nowMs = 10, pid = 1)
        val now = 1_765_400_000_000L
        val future = exitOf(pid = 1, atMs = now + 3L * 365 * 24 * 3600 * 1000, reason = 4)
        assertEquals(1, q.appendExits(listOf(future)))
        val later = exitOf(pid = 2, atMs = now + 60_000, reason = 4)
        assertEquals(1, q.appendExits(listOf(future, later)))
        assertEquals(0, q.appendExits(listOf(future, later)))
        assertEquals(setOf(ExitKey.of(future), ExitKey.of(later)), q.queuedExits())
    }

    /**
     * A trim deletes the batches of lines first, oldest first, and only then a start's or an exit
     * record's, oldest first, counting each kind: a launch or a crash is worth more than a line.
     */
    @Test
    fun trimDeletesLinesBeforeStartsAndCrashesAndCountsEachKind() {
        val q = LogQueue(dir, Long.MAX_VALUE)
        q.open(launch("219"), nowMs = 10, pid = 1)
        Thread.sleep(2)
        q.appendExits(
            listOf(exitOf(pid = 1, atMs = 20, reason = 4, traceBase64 = "A".repeat(4000))),
        )
        Thread.sleep(2)
        q.append(line("x".repeat(4000)))
        q.seal()
        val exitBatch = q.batches().single { q.readBack(it).exits.isNotEmpty() }
        val startBatch = q.batches().single { q.readBack(it).launchStart }
        // room for the exit record's batch and the start's, not the line's
        val capped = LogQueue(dir, exitBatch.length() + startBatch.length())
        assertEquals(LogQueue.Dropped(lines = 1), capped.trim())
        // room for the exit record's alone: the older batch, the start's, goes
        val tighter = LogQueue(dir, exitBatch.length())
        assertEquals(LogQueue.Dropped(starts = 1), tighter.trim())
        assertEquals(listOf(exitBatch.name), tighter.batches().map { it.name })
    }

    /**
     * A file is replaced whole by a rename and never written into, so a process killed mid-write
     * leaves the old file: writing into this read-only file would fail.
     */
    @Test
    fun aWriteReplacesTheFileByRenameAndNeverWritesIntoIt() {
        val file = File(dir, "install_id")
        file.writeText("old")
        file.setWritable(false)
        writeAtomically(file, "new".toByteArray())
        assertEquals("new", file.readText())
        assertEquals("no temporary file is left", listOf("install_id"), dir.names())
    }

    /**
     * A process killed mid-write leaves the `.tmp` it was writing, which nothing reads: the next
     * launch deletes it, and leaves one a process may be writing now.
     */
    @Test
    fun aLaunchDeletesTheTemporaryFilesAKillLeftAndNoFreshOne() {
        val now = System.currentTimeMillis()
        val cut = File(dir, "0000000000001-0001-1-0-0-x.batch.tmp")
        cut.writeText("{")
        cut.setLastModified(now - 120_000)
        val underWay = File(dir, "crash-7.tmp")
        underWay.writeText("1")
        LogQueue(dir, Long.MAX_VALUE).open(launch("219"), nowMs = now, pid = 1)
        assertEquals(
            listOf("crash-7.tmp"),
            dir.names().filter { it.endsWith(".tmp") },
        )
    }

    @Test
    fun aWriteThatCannotReplaceTheFileIsAnIOException() {
        val taken = File(dir, "install_id")
        File(taken, "in-the-way").mkdirs()
        assertThrows(IOException::class.java) { writeAtomically(taken, "new".toByteArray()) }
    }

    private fun loggedAt(ms: Long) =
        LoggedError(
            at = kotlin.time.Instant.fromEpochMilliseconds(ms),
            severity = vigil.sdk.api.LogSeverity.error,
            message = "card declined",
            count = 1,
            site = LogSite.jvm(JVMSite(listOf(JVMFrame("shop.Pay", "pay", "Pay.kt", 3)))),
        )
}
