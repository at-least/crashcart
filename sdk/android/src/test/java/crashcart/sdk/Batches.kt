@file:OptIn(kotlin.time.ExperimentalTime::class)

package crashcart.sdk

import crashcart.sdk.api.AndroidBuild
import crashcart.sdk.api.AndroidExit
import crashcart.sdk.api.Environment
import crashcart.sdk.api.Launch
import crashcart.sdk.api.Log
import crashcart.sdk.api.LogSeverity
import crashcart.sdk.api.LoggedError
import crashcart.sdk.api.Platform
import crashcart.sdk.api.Report
import crashcart.sdk.api.SendBatch
import java.io.File
import kotlin.time.Instant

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
    )

/** A batch of [launch] with what a test names, the rest empty. */
internal fun batchOf(
    launch: Launch,
    batchID: String = "0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b",
    logs: List<Log> = emptyList(),
    exits: List<AndroidExit> = emptyList(),
) =
    SendBatch.Input(
        batchID = batchID,
        launch = launch,
        launchStart = false,
        logs = logs,
        reports = exits.map { Report.androidExit(it) },
    )

/** The exit records a batch holds. */
internal val SendBatch.Input.exits: List<AndroidExit>
    get() = reports.filterIsInstance<Report.androidExit>().map { it.value }

/** The errors the app logged that a batch holds. */
internal val SendBatch.Input.loggedErrors: List<LoggedError>
    get() = reports.filterIsInstance<Report.loggedError>().map { it.value }

internal fun lineOf(message: String) =
    Log(at = Instant.fromEpochMilliseconds(1), severity = LogSeverity.info, message = message)
