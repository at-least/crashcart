@file:OptIn(kotlin.time.ExperimentalTime::class)

package vigil.sdk

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.Locale
import java.util.UUID
import kotlinx.serialization.KSerializer
import kotlinx.serialization.serializer
import vigil.sdk.api.AndroidExit
import vigil.sdk.api.BatchRecord
import vigil.sdk.api.Launch
import vigil.sdk.api.LogLine
import vigil.sdk.api.OneRPCJson
import vigil.sdk.api.Operation as OperationRecord
import vigil.sdk.api.SendRecords

/**
 * The most bytes a batch holds, sent and inflated: vigil's ingest refuses a longer body, and the
 * SDK keeps none.
 */
internal const val BATCH_LIMIT_BYTES = 5L shl 20

/**
 * The SDK's lines on disk until vigil has them, so a crash or an OS kill loses none: the running
 * launch's lines are appended to `current.lines`, one JSON line each (each write reaches the OS
 * before [append] returns, which outlives the process), and [seal] turns them into a `.batch` file,
 * the API's [SendRecords.Input] as [OneRPCJson] writes it, which never changes again. A batch's
 * `batchID` is fixed when it is sealed, so every retry of it is the same batch to vigil.
 *
 * Only a sampled launch's lines are sealed as a batch of their own. Every launch's lines also go,
 * as they leave `current.lines`, to `ring.lines`, the last [CONTEXT_LINES] the device kept, this
 * launch's and the one's before: a launch outside the sample sends them with each of its problems
 * alone, as the problem's context, which counts nothing.
 *
 * A sampled launch's operations, once ended, are appended to `current.operations` and sealed with
 * its lines. An operation begun is kept in `operations.running` until it ends: one a killed process
 * left there is recorded by the next launch as `failed("not ended")`.
 *
 * The launch is kept in `current.launch` and its process's id in `current.pid`, so lines a killed
 * process left are sealed by the next under the launch that wrote them, and the exit record of that
 * process is sent with them as its context.
 *
 * Not thread-safe: [Recorder] calls it from its executor's one thread.
 */
internal class LogQueue(private val dir: File, private val maxBatchBytes: Long) {
    private val current = File(dir, "current.lines")
    private val currentLaunch = File(dir, "current.launch")
    private val exitsQueued = File(dir, "exits_queued")
    private val ring = File(dir, "ring.lines")
    private val currentPid = File(dir, "current.pid")
    private val currentOperations = File(dir, "current.operations")
    private val running = File(dir, "operations.running")

    /**
     * The process before this launch's, its launch, and the lines the device kept before it died.
     */
    private var previousPid: Long? = null
    private var previousLaunch: Launch? = null
    private var previousContext: List<LogLine> = emptyList()
    private var out: FileOutputStream? = null
    private var launch: Launch? = null
    /** The lines and operations [seal] would take. */
    var pendingRecords = 0
        private set

    /**
     * The bytes of `current.lines` and `current.operations`: [Recorder] seals them before a batch
     * nears the limit.
     */
    var pendingBytes = 0L
        private set

    private var sealedCount = 0

    /** The batches past the cap never sealed since [takeTooLarge] last answered. */
    private var tooLarge = 0

    /**
     * How many batches were too large to seal since the last call, which counts from zero again.
     */
    fun takeTooLarge(): Int = tooLarge.also { tooLarge = 0 }

    /**
     * Opens the queue for this launch of the process [pid], whose batches say [launch], and, where
     * it is sampled, seals its first batch, the launch's start, at [nowMs]: a launch outside the
     * sample counts no session. The lines a previous launch left in `current.lines` are sealed
     * under that launch's, and the result is that seal's.
     */
    fun open(launch: Launch, nowMs: Long, pid: Long): SealResult {
        dir.mkdirs()
        deleteCutWrites(nowMs)
        // a killed launch's held problems go as they were written, with the count they had then
        for (held in dir.listFiles { f -> f.name.endsWith(HELD) }.orEmpty()) {
            release(held, count = 1)
        }
        val left =
            if (currentLaunch.exists()) {
                this.launch = decodeOrNull(serializer<Launch>(), currentLaunch.readText())
                seal()
            } else {
                SealResult(sealed = false, unreadableLines = 0)
            }
        previousLaunch = this.launch
        previousPid = if (currentPid.exists()) currentPid.readText().toLongOrNull() else null
        previousContext = readLines(ring).filterNotNull()
        this.launch = launch
        // before this launch is kept as current: a kill between the batch and the running file's
        // deletion records them again under the same launch before, and vigil keeps the first of
        // one span it is sent
        recordNotEnded()
        writeAtomically(
            currentLaunch,
            OneRPCJson.encodeToString(serializer<Launch>(), launch).toByteArray(),
        )
        writeAtomically(currentPid, pid.toString().toByteArray())
        openCurrent()
        if (launch.sampled) writeBatch(launchStart = true)
        return left
    }

    /**
     * A write a kill cut short leaves its `.tmp` beside the file it would have replaced, up to a
     * batch's size, and nothing reads it: one older than [CUT_WRITE_AGE_MS] is no write under way,
     * as a write (another process's crash stack too) takes milliseconds.
     */
    private fun deleteCutWrites(nowMs: Long) {
        for (file in dir.listFiles { f -> f.name.endsWith(".tmp") }.orEmpty()) {
            if (nowMs - file.lastModified() > CUT_WRITE_AGE_MS) file.delete()
        }
    }

    /**
     * Records each operation the launch before began and never ended as `failed("not ended")`,
     * under [underTheLaunchBefore], its duration running to the last line the device kept if that
     * came after its start, else 0: under a sampled launch as a batch each, else as problems, one a
     * name with how many, each with the lines before it.
     */
    private fun recordNotEnded() {
        val notEnded =
            if (running.exists()) {
                running.readText().split("\n").dropLast(1).mapNotNull {
                    decodeOrNull(serializer<Begun>(), it)
                }
            } else {
                emptyList()
            }
        if (notEnded.isNotEmpty()) {
            val under = underTheLaunchBefore()
            val lastAt = previousContext.lastOrNull()?.at?.toEpochMilliseconds()
            val records = notEnded.map { begun ->
                val durationMs = lastAt?.let { it - begun.startMs }?.takeIf { it >= 0 } ?: 0
                begun.record(Vigil.Outcome.Failed(NOT_ENDED), durationMs, count = 1)
            }
            if (under.sampled) {
                // a batch each, as a problem's is: together they could pass the cap, and a trim
                // counts them with the reports
                for (record in records) {
                    writeBatch(reports = listOf(BatchRecord.operation(record)), under = under)
                }
            } else {
                for (same in records.groupBy { it.name }.values) {
                    val first = same.first().copy(count = same.size.toLong())
                    writeProblem(BatchRecord.operation(first), previousContext, under)
                }
            }
        }
        deleteRunning()
    }

    /**
     * A `operations.running` left behind would send its operations as not ended at every launch
     * after: one that cannot be deleted is a disk failure, which stops the recorder.
     */
    private fun deleteRunning() {
        if (!running.delete() && running.exists()) throw IOException("delete $running")
    }

    /**
     * Forgets the operations running: the recorder stopped, and they will end unrecorded, which the
     * next launch would send as not ended.
     */
    fun forgetRunning() {
        deleteRunning()
    }

    /** Keeps [begun] in `operations.running` until [ended] writes the file again without it. */
    fun begin(begun: Begun) {
        running.appendBytes(encoded(begun))
    }

    /**
     * An operation ended: `operations.running` is written again with the ones [stillRunning] alone,
     * so it holds no more than the operations running at once, however long the process lives.
     */
    fun ended(stillRunning: Collection<Begun>) {
        if (stillRunning.isEmpty()) {
            deleteRunning()
        } else {
            writeAtomically(
                running,
                stillRunning.fold(ByteArray(0)) { all, begun -> all + encoded(begun) },
            )
        }
    }

    private fun encoded(begun: Begun): ByteArray =
        (OneRPCJson.encodeToString(serializer<Begun>(), begun) + "\n").toByteArray()

    /** A sampled launch's ended operation, sealed with its lines. */
    fun appendOperation(operation: OperationRecord) {
        val bytes =
            (OneRPCJson.encodeToString(serializer<OperationRecord>(), operation) + "\n")
                .toByteArray()
        currentOperations.appendBytes(bytes)
        pendingRecords++
        pendingBytes += bytes.size
    }

    /**
     * A newline follows [log] in `current.lines`: a line's JSON holds none (newlines are escaped).
     */
    fun append(log: LogLine) {
        val o = checkNotNull(out) { "LogQueue.append before open" }
        val bytes = (OneRPCJson.encodeToString(serializer<LogLine>(), log) + "\n").toByteArray()
        o.write(bytes)
        o.flush()
        pendingRecords++
        pendingBytes += bytes.size
    }

    /**
     * What [seal] did: [sealed], whether it wrote a batch; [unreadableLines], the lines it could
     * not read and left out: a partial last line (the process died while writing it), or lines no
     * launch can be read for.
     */
    data class SealResult(val sealed: Boolean, val unreadableLines: Int)

    /**
     * Takes the lines out of `current.lines`: a sampled launch's into a batch, with the operations
     * of `current.operations`, every launch's into the ring.
     */
    fun seal(): SealResult {
        out?.close()
        out = null
        // what follows the last newline: "" after a whole line
        val written = if (current.exists()) current.readText().split("\n") else listOf("")
        val lines = written.dropLast(1).map { decodeOrNull(serializer<LogLine>(), it) }
        val logs = lines.filterNotNull()
        val writtenOperations =
            if (currentOperations.exists()) {
                currentOperations.readText().split("\n")
            } else {
                listOf("")
            }
        val operationLines =
            writtenOperations.dropLast(1).map { decodeOrNull(serializer<OperationRecord>(), it) }
        val operations = operationLines.filterNotNull()
        val sealing = launch
        // the ring first: a failure or a kill past it repeats the lines in the ring alone, which
        // count nothing, where one after the batch would seal them again under another batchID
        if (sealing != null) roll(logs)
        val sealed =
            sealing != null &&
                sealing.sampled &&
                (logs.isNotEmpty() || operations.isNotEmpty()) &&
                writeBatch(logs = logs, operations = operations, under = sealing) != null
        val unreadable =
            (if (sealing == null) logs.size + operations.size else 0) +
                lines.count { it == null } +
                operationLines.count { it == null } +
                (if (written.last().isEmpty()) 0 else 1) +
                (if (writtenOperations.last().isEmpty()) 0 else 1)
        currentOperations.delete()
        openCurrent()
        return SealResult(sealed = sealed, unreadableLines = unreadable)
    }

    /** Keeps the last [CONTEXT_LINES] of the ring and [lines], written whole. */
    private fun roll(lines: List<LogLine>) {
        if (lines.isEmpty()) return
        val kept = (readLines(ring).filterNotNull() + lines).takeLast(CONTEXT_LINES)
        writeAtomically(
            ring,
            kept
                .joinToString("") { OneRPCJson.encodeToString(serializer<LogLine>(), it) + "\n" }
                .toByteArray(),
        )
    }

    /**
     * The lines a problem of this launch is sent with, outside the sample: the last [CONTEXT_LINES]
     * the device kept, the ring's and then this launch's not yet in it. A sampled launch sends
     * every line of itself, and a problem with none.
     */
    private fun context(): List<LogLine> {
        if (launch?.sampled != false) return emptyList()
        return (readLines(ring).filterNotNull() + readLines(current).filterNotNull()).takeLast(
            CONTEXT_LINES,
        )
    }

    /** The lines of [file], one JSON line each, null for one that cannot be read. */
    private fun readLines(file: File): List<LogLine?> {
        if (!file.exists()) return emptyList()
        // a last line without its newline is one a kill cut
        return file.readText().split("\n").dropLast(1).map {
            decodeOrNull(serializer<LogLine>(), it)
        }
    }

    /**
     * Writes a problem of the running launch ([report], a logged error or an operation) in a batch
     * of its own, as an exit record is, but held: a `.batch.held` file no send reads, which
     * [release] makes a batch with the times its site or name came meanwhile. Its context is the
     * lines before it, read now. Returns the file, or null for one past the cap, never written and
     * counted for [takeTooLarge].
     */
    fun hold(report: BatchRecord): File? = writeProblem(report, context(), held = true)

    /**
     * Makes [held] a batch to send, its problem's `count` set to [count]: written beside, then the
     * held file deleted. A kill between the two leaves both, and the batch written, with its count,
     * is the one kept.
     */
    fun release(held: File, count: Long) {
        val sealed = File(held.path.removeSuffix(HELD))
        if (sealed.exists()) {
            held.delete()
            return
        }
        val batch = read(held)
        if (batch == null || count == 1L) {
            // as it was written; one that cannot be read is refused at its send, as any such file
            if (!held.renameTo(sealed)) throw IOException("rename $held to $sealed")
            return
        }
        val counted =
            batch.copy(
                records =
                    batch.records.map {
                        when (it) {
                            is BatchRecord.loggedError ->
                                BatchRecord.loggedError(it.value.copy(count = count))
                            is BatchRecord.operation ->
                                BatchRecord.operation(it.value.copy(count = count))
                            else -> it
                        }
                    },
            )
        writeAtomically(
            sealed,
            OneRPCJson.encodeToString(serializer<SendRecords.Input>(), counted).toByteArray(),
        )
        held.delete()
    }

    /**
     * Writes [report] in a batch of its own, with [context] where the launch is outside the sample;
     * a context that would carry the batch past the cap is left out, as the problem is worth more.
     */
    private fun writeProblem(
        report: BatchRecord,
        context: List<LogLine>,
        under: Launch? = launch,
        held: Boolean = false,
    ): File? {
        if (context.isNotEmpty()) {
            // the report's place in the batch is after its context's lines
            val lines = context.map { it.copy(contextOf = context.size.toLong()) }
            val written =
                writeBatch(
                    logs = lines,
                    reports = listOf(report),
                    under = under,
                    countTooLarge = false,
                    held = held,
                )
            if (written != null) return written
        }
        return writeBatch(reports = listOf(report), under = under, held = held)
    }

    /**
     * Writes a batch of [logs], a sampled launch's [operations], [reports] (records of a report's
     * kind, a problem operation among them) and the launch's start under this launch, named for the
     * time it was sealed, its count in this launch, the lines (its operations counted with them),
     * reports and starts it holds, which [trim] orders and counts by, and its id; a batch past
     * [maxBatchBytes] is never written, as vigil would never take it, and is counted for
     * [takeTooLarge] where [countTooLarge] says so. A [held] batch is named so no send reads it
     * until [release]. Returns the file written, or null.
     *
     * What vigil refuses of a launch's sampling is refused here first, as a 400 deletes the batch
     * and a problem with it: a sampled launch sends no line as context, and one outside the sample
     * sends no start and no line but a problem's context.
     */
    private fun writeBatch(
        logs: List<LogLine> = emptyList(),
        operations: List<OperationRecord> = emptyList(),
        reports: List<BatchRecord> = emptyList(),
        launchStart: Boolean = false,
        under: Launch? = launch,
        countTooLarge: Boolean = true,
        held: Boolean = false,
    ): File? {
        val sealing = checkNotNull(under) { "LogQueue sealed a batch before open" }
        check(sealing.sampled || !launchStart) { "a launch outside the sample sent its start" }
        check(logs.all { (it.contextOf != null) != sealing.sampled }) {
            if (sealing.sampled) {
                "a sampled launch sent a line as context"
            } else {
                "a launch outside the sample sent a line of itself"
            }
        }
        val id = UUID.randomUUID().toString()
        val batch =
            SendRecords.Input(
                batchID = id,
                launch = sealing,
                launchStart = launchStart,
                records =
                    logs.map { BatchRecord.line(it) } +
                        operations.map { BatchRecord.operation(it) } +
                        reports,
            )
        val body = OneRPCJson.encodeToString(serializer<SendRecords.Input>(), batch).toByteArray()
        // a held report's count, written 1, may grow to a Long's widest at its release, which
        // rewrites the batch: room is left for it here, so the release never carries it past the
        // cap
        val countRoom = if (held) Long.MAX_VALUE.toString().length - 1 else 0
        if (body.size + countRoom > maxBatchBytes) {
            if (countTooLarge) tooLarge++
            return null
        }
        // the count orders two batches sealed within one millisecond
        sealedCount++
        // an operation is counted with the lines: what a trim drops of it is said as lines
        val kinds =
            Dropped(
                lines = logs.size + operations.size,
                payloads = reports.size,
                starts = if (launchStart) 1 else 0,
            )
        val file =
            File(
                dir,
                "%013d-%04d-%d-%d-%d-%s.batch"
                    .format(
                        Locale.ROOT,
                        System.currentTimeMillis(),
                        sealedCount,
                        kinds.lines,
                        kinds.payloads,
                        kinds.starts,
                        id,
                    ) + if (held) HELD else "",
            )
        writeAtomically(file, body)
        return file
    }

    /**
     * Queues the exit records not queued before, oldest first, and returns how many were sent.
     * Android returns its whole bounded history at every launch, so `exits_queued` keeps the
     * records of that history, by pid and time: a high-water time would hide every record after one
     * a wrong clock stamped in the future. Each record is a batch of its own: an ANR's trace is
     * every thread's stack, and [trim] drops whole batches.
     *
     * The records are written after the batches: a process that dies between the two queues them
     * again at its next launch, and vigil stores a record once. A file that cannot be read (an
     * empty one, as was met for `install_id`) queues the whole history again for the same reason.
     */
    fun appendExits(exits: List<AndroidExit>): Int {
        val queued = queuedExits()
        val fresh = exits.filter { ExitKey.of(it) !in queued }.sortedBy { atMsOf(it) }
        var sent = 0
        for (exit in fresh) {
            val under =
                if (exit.pid == previousPid) {
                    underTheLaunchBefore()
                } else {
                    checkNotNull(launch) { "LogQueue queued an exit record before open" }
                }
            // outside the sample a record that is no problem is not sent, as no line of it is
            if (!under.sampled && !isProblem(exit)) continue
            // the lines before a death are the last its own launch kept, which the ring held at
            // open; a sampled launch sent them of itself
            val context =
                if (!under.sampled && exit.pid == previousPid) previousContext else emptyList()
            writeProblem(BatchRecord.androidExit(exit), context, under)
            sent++
        }
        if (fresh.isNotEmpty()) {
            writeAtomically(
                exitsQueued,
                exits.map(ExitKey::of).joinToString("\n") { "${it.pid} ${it.atMs}" }.toByteArray(),
            )
        }
        return sent
    }

    /**
     * The launch a record of the process before (its exit record, an operation it never ended) is
     * sent under: that process's own, so a crash weighs as the launch it ended, which counted its
     * session or not, and goes with that launch's lines; but a sampled one only at the rate this
     * launch samples by, which vigil still holds, as a rate it replaced two days before is refused
     * with the record. Else, and with no launch before, under this launch.
     */
    private fun underTheLaunchBefore(): Launch {
        val running = checkNotNull(launch) { "LogQueue sent a record of the launch before open" }
        val before = previousLaunch ?: return running
        val held = !before.sampled || (running.sampled && before.rate == running.rate)
        return if (held) before else running
    }

    /** The records of Android's history already queued: none when the file cannot be read. */
    fun queuedExits(): Set<ExitKey> {
        if (!exitsQueued.exists()) return emptySet()
        return exitsQueued
            .readText()
            .lines()
            .mapNotNull { line ->
                val (pid, at) = line.split(" ").takeIf { it.size == 2 } ?: return@mapNotNull null
                ExitKey(pid.toLongOrNull() ?: return@mapNotNull null, at.toLongOrNull() ?: 0L)
            }
            .toSet()
    }

    /** Oldest first: a name starts with the time it was sealed, then its count in this launch. */
    fun batches(): List<File> =
        dir.listFiles { f -> f.name.endsWith(".batch") }.orEmpty().sortedBy { it.name }

    /** The batch [batch] holds, or null for a file that holds none this SDK reads. */
    fun read(batch: File): SendRecords.Input? =
        decodeOrNull(serializer<SendRecords.Input>(), batch.readText())

    /** What batches held that were deleted unsent, by kind. */
    data class Dropped(val lines: Int = 0, val payloads: Int = 0, val starts: Int = 0) {
        operator fun plus(other: Dropped) =
            Dropped(lines + other.lines, payloads + other.payloads, starts + other.starts)

        fun isEmpty() = this == Dropped()
    }

    /**
     * Deletes each batch past [maxBatchBytes], which vigil never takes (another SDK's), and returns
     * what went.
     */
    fun dropPastCap(): Dropped {
        var dropped = Dropped()
        for (batch in batches().filter { it.length() > maxBatchBytes }) {
            dropped += heldBy(batch)
            batch.delete()
        }
        return dropped
    }

    /**
     * Deletes batches until the rest fit [maxBatchBytes]: the batches of lines oldest first, so a
     * phone that cannot reach vigil for weeks keeps its latest lines, and only then the others
     * oldest first, as a launch's start or a crash is worth more than a line. Returns what went.
     */
    fun trim(): Dropped {
        var dropped = Dropped()
        val all = batches()
        var total = all.sumOf { it.length() }
        val (lines, others) =
            all.partition { heldBy(it).let { held -> held.payloads + held.starts == 0 } }
        for (batch in lines + others) {
            if (total <= maxBatchBytes) break
            total -= batch.length()
            dropped += heldBy(batch)
            batch.delete()
        }
        return dropped
    }

    /** What a batch's name says it holds; a name another SDK wrote says nothing this counts. */
    private fun heldBy(batch: File): Dropped {
        val parts = batch.name.removeSuffix(".batch").split("-")
        if (parts.size != NAME_PARTS) return Dropped()
        return Dropped(
            lines = parts[2].toIntOrNull() ?: 0,
            payloads = parts[3].toIntOrNull() ?: 0,
            starts = parts[4].toIntOrNull() ?: 0,
        )
    }

    private companion object {
        /** The time, the count, the three kinds' counts and the UUID's five parts. */
        const val NAME_PARTS = 10
        const val CUT_WRITE_AGE_MS = 60_000L

        /** The lines a problem outside the sample is sent with: a guess, measured on no app. */
        const val CONTEXT_LINES = 50

        /** The reason of an operation a killed launch never ended. */
        const val NOT_ENDED = "not ended"

        /** What a held batch's name ends with beside `.batch`: no send reads it. */
        const val HELD = ".held"
    }

    private fun openCurrent() {
        out?.close()
        current.delete()
        pendingRecords = 0
        pendingBytes = 0
        out = FileOutputStream(current, true)
    }
}

/**
 * [text] decoded, or null when it is not one: a line a crash cut, an older SDK's file that lacks a
 * field. kotlinx's SerializationException is an IllegalArgumentException.
 */
private fun <T> decodeOrNull(serializer: KSerializer<T>, text: String): T? =
    try {
        OneRPCJson.decodeFromString(serializer, text)
    } catch (expected: IllegalArgumentException) {
        null
    }

internal fun writeAtomically(file: File, bytes: ByteArray) {
    val tmp = File(file.path + ".tmp")
    tmp.writeBytes(bytes)
    if (!tmp.renameTo(file)) throw IOException("rename $tmp to $file")
}

/** An exit record of Android's history: a pid Android gives out again dies at another time. */
internal data class ExitKey(val pid: Long, val atMs: Long) {
    companion object {
        fun of(exit: AndroidExit) = ExitKey(exit.pid, atMsOf(exit))
    }
}

/** The record's time, in milliseconds since the epoch. */
internal fun atMsOf(exit: AndroidExit): Long = exit.at.toEpochMilliseconds()
