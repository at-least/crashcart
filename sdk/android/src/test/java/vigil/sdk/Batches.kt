@file:OptIn(kotlin.time.ExperimentalTime::class)

package vigil.sdk

import java.io.File
import kotlin.time.Instant
import vigil.sdk.api.AndroidBuild
import vigil.sdk.api.AndroidExit
import vigil.sdk.api.BatchRecord
import vigil.sdk.api.Environment
import vigil.sdk.api.GetSettings
import vigil.sdk.api.Launch
import vigil.sdk.api.LogLine
import vigil.sdk.api.LogSeverity
import vigil.sdk.api.LoggedError
import vigil.sdk.api.Operation
import vigil.sdk.api.OperationBudget
import vigil.sdk.api.Platform
import vigil.sdk.api.SendRecords
import vigil.sdk.api.Settings

/**
 * The names in a folder a test wrote: one that is missing fails, where an empty list would pass for
 * it.
 */
internal fun File.names(): List<String> = checkNotNull(list()) { "$this is no folder" }.toList()

/** An exit record with the fields a test names, the rest zero. */
internal fun exitOf(
    pid: Long,
    atMs: Long,
    reason: Long,
    release: PlantedRelease? = null,
    traceBase64: String? = null,
) =
    AndroidExit(
        releaseVersion = release?.version,
        releaseBuild = release?.build,
        reason = reason,
        status = 0,
        importance = 0,
        pssKB = 0,
        rssKB = 0,
        at = Instant.fromEpochMilliseconds(atMs),
        processName = "",
        pid = pid,
        traceBase64 = traceBase64,
    )

internal fun launchOf(
    version: String,
    build: String = "1",
    installID: String = "2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b",
) =
    Launch(
        installID = installID,
        version = version,
        build = build,
        environment = Environment.production,
        osVersion = "",
        deviceModel = "",
        platform = Platform.android(AndroidBuild()),
        sampled = true,
        rate = 1.0,
        threshold = LogSeverity.error,
    )

/** Settings as `vigil service set` writes them, no budget unless named. */
internal fun settingsOf(
    rate: Double,
    threshold: LogSeverity = LogSeverity.error,
    budgets: List<OperationBudget> = emptyList(),
) = Settings(rate = rate, threshold = threshold, budgets = budgets)

/** vigil's answer of a stored batch or a settings call, at the rate 1. */
internal val storedAtOne = Sent.Stored(settingsOf(1.0))

/** A sender of a test's own: what it sends, and what it asks for the settings, each answered. */
internal fun senderOf(
    ask: (GetSettings.Input) -> Sent = { storedAtOne },
    send: (SendRecords.Input) -> Sent,
): Sender =
    object : Sender {
        override fun send(batch: SendRecords.Input): Sent = send(batch)

        override fun ask(call: GetSettings.Input): Sent = ask(call)
    }

/** A batch of [launch] with what a test names, the rest empty. */
internal fun batchOf(
    launch: Launch,
    batchID: String = "0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b",
    logs: List<LogLine> = emptyList(),
    exits: List<AndroidExit> = emptyList(),
) =
    SendRecords.Input(
        batchID = batchID,
        launch = launch,
        launchStart = false,
        records = logs.map { BatchRecord.line(it) } + exits.map { BatchRecord.androidExit(it) },
    )

/** The lines a batch holds. */
internal val SendRecords.Input.logs: List<LogLine>
    get() = records.filterIsInstance<BatchRecord.line>().map { it.value }

/** The records of a batch that are no line: its reports. */
internal val SendRecords.Input.reports: List<BatchRecord>
    get() = records.filter { it !is BatchRecord.line }

/** The exit records a batch holds. */
internal val SendRecords.Input.exits: List<AndroidExit>
    get() = records.filterIsInstance<BatchRecord.androidExit>().map { it.value }

/** The operations a batch holds. */
internal val SendRecords.Input.operations: List<Operation>
    get() = records.filterIsInstance<BatchRecord.operation>().map { it.value }

/** The errors the app logged that a batch holds. */
internal val SendRecords.Input.loggedErrors: List<LoggedError>
    get() = records.filterIsInstance<BatchRecord.loggedError>().map { it.value }

/** A line as the SDK writes it, with no attributes and in no operation. */
internal fun lineOf(message: String, atMs: Long = 1, severity: LogSeverity = LogSeverity.info) =
    LogLine(
        at = Instant.fromEpochMilliseconds(atMs),
        severity = severity,
        message = message,
        attributes = emptyList(),
    )
