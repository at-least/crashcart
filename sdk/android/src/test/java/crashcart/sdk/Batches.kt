@file:OptIn(kotlin.time.ExperimentalTime::class)

package crashcart.sdk

import crashcart.sdk.api.AndroidExit
import crashcart.sdk.api.Environment
import crashcart.sdk.api.Launch
import crashcart.sdk.api.Log
import crashcart.sdk.api.LogSeverity
import crashcart.sdk.api.Platform
import kotlin.time.Instant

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
        at = Instant.fromEpochMilliseconds(atMs),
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
        platform = Platform.android,
    )

internal fun lineOf(message: String) =
    Log(at = Instant.fromEpochMilliseconds(1), severity = LogSeverity.info, message = message)
