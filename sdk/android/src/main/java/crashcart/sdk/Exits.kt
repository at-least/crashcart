@file:OptIn(kotlin.time.ExperimentalTime::class)

package crashcart.sdk

import android.annotation.TargetApi
import android.app.ActivityManager
import android.app.ApplicationExitInfo
import crashcart.sdk.api.AndroidExit
import java.io.IOException
import java.io.InputStream
import kotlin.io.encoding.Base64
import kotlin.time.Instant

/*
 * How a process ended is Android's own record (ApplicationExitInfo, API 30), which a later
 * launch reads and sends unchanged (the platform's report, mapped into no
 * shape of crashcart's). The record names no app version and an update may come between the
 * death and the launch that reads it, so [plantRelease] leaves the release in the process's state
 * summary, which the record returns. Nothing else goes there: Android refuses a summary over
 * 128 bytes. The build's R8 map id needs no planting: the record's frames carry it.
 *
 * A process has one state summary: an app that also calls setProcessStateSummary writes over
 * crashcart's, and that process's records then carry no release. The prefix tells the two apart.
 */
private const val SUMMARY_PREFIX = "crashcart\n"

/** Android refuses a longer state summary. */
private const val MAX_SUMMARY_BYTES = 128

/**
 * The most bytes of a record's trace sent: its batch, the trace in base64 beside the record's other
 * fields, stays under the batch limit. A longer trace is left out of its record.
 */
internal const val MAX_TRACE_BYTES = 2 shl 20

/** The most characters of a record's description and process name sent. */
private const val MAX_DESCRIPTION_CHARS = 1024

/** A release Android carries from a process's death to the launch that reads its record. */
internal data class PlantedRelease(val version: String, val build: String)

/** The summary naming [release], or null when it is past what Android takes. */
internal fun stateSummary(release: PlantedRelease): ByteArray? =
    (SUMMARY_PREFIX + release.version + "\n" + release.build).toByteArray().takeIf {
        it.size <= MAX_SUMMARY_BYTES
    }

/**
 * The release [summary] names: null for a process crashcart's SDK never started in, a summary that
 * is the app's own, or one an SDK before version and build were two fields planted.
 */
internal fun releaseOf(summary: ByteArray?): PlantedRelease? {
    val text = summary?.toString(Charsets.UTF_8) ?: return null
    if (!text.startsWith(SUMMARY_PREFIX)) return null
    val fields = text.removePrefix(SUMMARY_PREFIX).split("\n")
    return if (fields.size == 2) PlantedRelease(fields[0], fields[1]) else null
}

private const val MAP_ID_FILE_PREFIX = "r8-map-id-"

/** A map id is a SHA-256 in hex; a longer file name is no map id. */
private const val MAX_MAP_ID_CHARS = 64

/**
 * The build's R8 map id, which its mapping.txt names (pg_map_id): R8 writes it into every class it
 * processes, this SDK's own among them, as the source file `r8-map-id-<map id>`, which a stack
 * frame carries as its file name. Null for a build R8 did not process (a debug build), or whose R8
 * rules have -renamesourcefileattribute. [stack] is this call's own unless a test gives one.
 */
internal fun r8MapId(stack: Array<StackTraceElement> = Throwable().stackTrace): String? =
    stack.firstNotNullOfOrNull { frame ->
        frame.fileName
            ?.takeIf { it.startsWith(MAP_ID_FILE_PREFIX) }
            ?.removePrefix(MAP_ID_FILE_PREFIX)
            ?.takeIf { it.isNotEmpty() && it.length <= MAX_MAP_ID_CHARS }
    }

/**
 * Android may throttle or refuse the call with a RuntimeException: one line, as a disk failure is.
 * A release past the summary's 128 bytes is not planted, and its records name none.
 */
@TargetApi(30)
internal fun plantRelease(am: ActivityManager, release: PlantedRelease) {
    val summary = stateSummary(release)
    if (summary == null) {
        System.err.println(
            "crashcart could not plant the release for this process's exit record: " +
                "version and build are past Android's 128 bytes",
        )
        return
    }
    try {
        am.setProcessStateSummary(summary)
    } catch (e: RuntimeException) {
        System.err.println(
            "crashcart could not plant the release for this process's exit record: $e",
        )
    }
}

/**
 * Every record Android still keeps for this app, newest first, its texts cut and its trace read
 * only for a record not among [queued]: the others are sent no more.
 */
@TargetApi(30)
internal fun readExits(am: ActivityManager, queued: Set<ExitKey>): List<AndroidExit> =
    am.getHistoricalProcessExitReasons(null, 0, 0).map { info ->
        val release = releaseOf(info.processStateSummary)
        AndroidExit(
            releaseVersion = release?.version,
            releaseBuild = release?.build,
            reason = info.reason.toLong(),
            status = info.status.toLong(),
            importance = info.importance.toLong(),
            pssKB = info.pss,
            rssKB = info.rss,
            at = Instant.fromEpochMilliseconds(info.timestamp),
            description = info.description?.let { cut(it, MAX_DESCRIPTION_CHARS) },
            processName = cut(info.processName, MAX_DESCRIPTION_CHARS),
            pid = info.pid.toLong(),
            traceBase64 =
                if (ExitKey(info.pid.toLong(), info.timestamp) !in queued) {
                    trace(info)?.let { Base64.encode(it) }
                } else {
                    null
                },
        )
    }

/**
 * A trace that cannot be read, or is past [MAX_TRACE_BYTES], leaves its record without one; the
 * record is still the death.
 */
@TargetApi(30)
private fun trace(info: ApplicationExitInfo): ByteArray? =
    try {
        info.traceInputStream
            ?.use { readAtMost(it, MAX_TRACE_BYTES + 1) }
            ?.takeIf {
                it.isNotEmpty() && it.size <= MAX_TRACE_BYTES
            }
    } catch (e: IOException) {
        System.err.println(
            "crashcart could not read the trace of pid ${info.pid}'s exit record: $e",
        )
        null
    }

/** At most [limit] bytes of [stream]: what is past them is never read. */
internal fun readAtMost(stream: InputStream, limit: Int): ByteArray {
    val bytes = ByteArray(limit)
    var read = 0
    while (read < limit) {
        val n = stream.read(bytes, read, limit - read)
        if (n < 0) break
        read += n
    }
    return bytes.copyOf(read)
}

/** [text] cut to at most [limit] characters, never between the two halves of a surrogate pair. */
internal fun cut(text: String, limit: Int): String {
    if (text.length <= limit) return text
    val end = if (text[limit - 1].isHighSurrogate()) limit - 1 else limit
    return text.substring(0, end)
}
