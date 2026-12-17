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
import vigil.sdk.api.LoggedError
import vigil.sdk.api.OneRPCJson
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
 * The launch is kept in `current.launch`, so lines a killed process left are sealed by the next
 * under the launch that wrote them.
 *
 * Not thread-safe: [Recorder] calls it from its executor's one thread.
 */
internal class LogQueue(private val dir: File, private val maxBatchBytes: Long) {
    private val current = File(dir, "current.lines")
    private val currentLaunch = File(dir, "current.launch")
    private val exitsQueued = File(dir, "exits_queued")
    private var out: FileOutputStream? = null
    private var launch: Launch? = null
    var pendingLines = 0
        private set

    /** The bytes of `current.lines`: [Recorder] seals them before a batch nears the limit. */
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
     * Opens the queue for this launch, whose batches say [launch], and seals its first batch, the
     * launch's start, at [nowMs]. The lines a previous launch left in `current.lines` are sealed
     * under that launch's, and the result is that seal's.
     */
    fun open(launch: Launch, nowMs: Long): SealResult {
        dir.mkdirs()
        deleteCutWrites(nowMs)
        val left =
            if (currentLaunch.exists()) {
                this.launch = decodeOrNull(serializer<Launch>(), currentLaunch.readText())
                seal()
            } else {
                SealResult(sealed = false, unreadableLines = 0)
            }
        this.launch = launch
        writeAtomically(
            currentLaunch,
            OneRPCJson.encodeToString(serializer<Launch>(), launch).toByteArray(),
        )
        openCurrent()
        writeBatch(launchStart = true)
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
     * A newline follows [log] in `current.lines`: a line's JSON holds none (newlines are escaped).
     */
    fun append(log: LogLine) {
        val o = checkNotNull(out) { "LogQueue.append before open" }
        val bytes = (OneRPCJson.encodeToString(serializer<LogLine>(), log) + "\n").toByteArray()
        o.write(bytes)
        o.flush()
        pendingLines++
        pendingBytes += bytes.size
    }

    /**
     * What [seal] did: [sealed], whether it wrote a batch; [unreadableLines], the lines it could
     * not read and left out: a partial last line (the process died while writing it), or lines no
     * launch can be read for.
     */
    data class SealResult(val sealed: Boolean, val unreadableLines: Int)

    fun seal(): SealResult {
        out?.close()
        out = null
        // what follows the last newline: "" after a whole line
        val written = if (current.exists()) current.readText().split("\n") else listOf("")
        val lines = written.dropLast(1).map { decodeOrNull(serializer<LogLine>(), it) }
        val logs = lines.filterNotNull()
        val sealing = launch
        val sealed =
            sealing != null && logs.isNotEmpty() && writeBatch(logs = logs, under = sealing)
        val unreadable =
            (if (sealing == null) logs.size else 0) +
                lines.count { it == null } +
                (if (written.last().isEmpty()) 0 else 1)
        openCurrent()
        return SealResult(sealed = sealed, unreadableLines = unreadable)
    }

    /**
     * Seals an error the app logged in a batch of its own, as an exit record is; one past the cap
     * is never written, and counted for [takeTooLarge].
     */
    fun seal(logged: LoggedError) {
        writeBatch(reports = listOf(BatchRecord.loggedError(logged)))
    }

    /**
     * Writes a batch of [logs], [reports] (records of a report's kind) and the launch's start under
     * this launch, named for the time it was sealed, its count in this launch, the lines, reports
     * and starts it holds, which [trim] orders and counts by, and its id; a batch past
     * [maxBatchBytes] is never written, as vigil would never take it. Returns whether it was
     * written.
     */
    private fun writeBatch(
        logs: List<LogLine> = emptyList(),
        reports: List<BatchRecord> = emptyList(),
        launchStart: Boolean = false,
        under: Launch? = launch,
    ): Boolean {
        val sealing = checkNotNull(under) { "LogQueue sealed a batch before open" }
        val id = UUID.randomUUID().toString()
        val batch =
            SendRecords.Input(
                batchID = id,
                launch = sealing,
                launchStart = launchStart,
                records = logs.map { BatchRecord.line(it) } + reports,
            )
        val body = OneRPCJson.encodeToString(serializer<SendRecords.Input>(), batch).toByteArray()
        if (body.size > maxBatchBytes) {
            tooLarge++
            return false
        }
        // the count orders two batches sealed within one millisecond
        sealedCount++
        val held =
            Dropped(lines = logs.size, payloads = reports.size, starts = if (launchStart) 1 else 0)
        writeAtomically(
            File(
                dir,
                "%013d-%04d-%d-%d-%d-%s.batch"
                    .format(
                        Locale.ROOT,
                        System.currentTimeMillis(),
                        sealedCount,
                        held.lines,
                        held.payloads,
                        held.starts,
                        id,
                    ),
            ),
            body,
        )
        return true
    }

    /**
     * Queues the exit records not queued before, oldest first, and returns how many. Android
     * returns its whole bounded history at every launch, so `exits_queued` keeps the records of
     * that history, by pid and time: a high-water time would hide every record after one a wrong
     * clock stamped in the future. Each record is a batch of its own: an ANR's trace is every
     * thread's stack, and [trim] drops whole batches.
     *
     * The records are written after the batches: a process that dies between the two queues them
     * again at its next launch, and vigil stores a record once. A file that cannot be read (an
     * empty one, as was met for `install_id`) queues the whole history again for the same reason.
     */
    fun appendExits(exits: List<AndroidExit>): Int {
        val queued = queuedExits()
        val fresh = exits.filter { ExitKey.of(it) !in queued }.sortedBy { atMsOf(it) }
        for (exit in fresh) {
            writeBatch(reports = listOf(BatchRecord.androidExit(exit)))
        }
        if (fresh.isNotEmpty()) {
            writeAtomically(
                exitsQueued,
                exits.map(ExitKey::of).joinToString("\n") { "${it.pid} ${it.atMs}" }.toByteArray(),
            )
        }
        return fresh.size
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
    }

    private fun openCurrent() {
        out?.close()
        current.delete()
        pendingLines = 0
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
