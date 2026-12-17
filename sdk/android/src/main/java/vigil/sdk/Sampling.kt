package vigil.sdk

import java.io.File
import java.io.IOException
import java.math.BigDecimal
import java.security.MessageDigest
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.serializer
import vigil.sdk.api.LogSeverity
import vigil.sdk.api.OneRPCJson
import vigil.sdk.api.Settings

/**
 * vigil's last answer of the install's settings, kept in `settings`: the release it was given to
 * and when, which say whether `start` asks again.
 */
@Serializable
internal data class KeptSettings(
    @SerialName("settings") val settings: Settings,
    @SerialName("answeredAtMs") val answeredAtMs: Long,
    @SerialName("version") val version: String,
    @SerialName("build") val build: String,
) {
    /**
     * Whether a launch of [version] and [build] at [nowMs] asks vigil for its settings: once a day,
     * and at the first launch of each release, so every install names each release it runs, which
     * the deploy rule reads. An answer the clock puts in the future is due too: a clock once wrong
     * ahead would otherwise keep the install from asking for days.
     */
    fun due(version: String, build: String, nowMs: Long): Boolean =
        version != this.version ||
            build != this.build ||
            nowMs < answeredAtMs ||
            nowMs - answeredAtMs > SETTINGS_MAX_AGE_MS

    /**
     * Whether a launch at [nowMs] may sample by these settings: vigil takes a rate for two days
     * after it replaced it (`rateHeldFor`), so settings answered longer ago, or in the clock's
     * future, are none, and the launch sends its problems alone at no rate vigil checks.
     */
    fun heldAt(nowMs: Long): Boolean = nowMs >= answeredAtMs && nowMs - answeredAtMs <= RATE_HELD_MS

    companion object {
        private fun file(dir: File) = File(dir, "settings")

        /** Deletes the kept settings: a new install id takes none of the id's before it. */
        @Throws(IOException::class)
        fun forget(dir: File) {
            // a directory in its place goes too: the answer's settings are written there next
            val kept = file(dir)
            if (kept.exists() && !kept.deleteRecursively()) throw IOException("delete $kept")
        }

        /**
         * The kept settings, or null where none are: a file that cannot be read or decoded (cut by
         * a kill, an older SDK's) is none, and the next answer replaces it.
         */
        fun read(dir: File): KeptSettings? {
            val file = file(dir)
            if (!file.isFile) return null
            return try {
                OneRPCJson.decodeFromString(serializer<KeptSettings>(), file.readText())
            } catch (expected: IllegalArgumentException) {
                null
            } catch (expected: IOException) {
                // a file the disk cannot read is none either: the next answer is written anew
                null
            }
        }

        /** Keeps [kept] whole (beside, then renamed): a kill leaves the one before. */
        @Throws(IOException::class)
        fun write(dir: File, kept: KeptSettings) {
            writeAtomically(
                file(dir),
                OneRPCJson.encodeToString(serializer<KeptSettings>(), kept).toByteArray(),
            )
        }
    }
}

/**
 * How a launch sends, fixed at its start: an answer during it is taken from the next launch.
 * [budgets] is each operation's time budget by name, null where the launch samples by no settings:
 * it times no operation against a budget, and its rate is no rate vigil set.
 */
internal data class Sampling(
    val sampled: Boolean,
    val rate: Double,
    val threshold: LogSeverity,
    val budgets: Map<String, Long>?,
) {
    companion object {
        /**
         * The launch's sampling at [nowMs] by [kept]: an install with no settings it may sample by
         * ([KeptSettings.heldAt]) sends its problems alone, at the rate 1 and the threshold
         * `error`, so a large app taking the SDK cannot flood vigil before it has answered once.
         */
        fun of(installId: String, kept: KeptSettings?, nowMs: Long): Sampling {
            val settings =
                kept?.takeIf { it.heldAt(nowMs) }?.settings
                    ?: return Sampling(
                        sampled = false,
                        rate = 1.0,
                        threshold = LogSeverity.error,
                        budgets = null,
                    )
            return Sampling(
                sampled = sampled(installId, settings.rate),
                rate = settings.rate,
                threshold = settings.threshold,
                budgets = settings.budgets.associate { it.operation to it.milliseconds },
            )
        }

        /**
         * [rate] as an operation's `tracestate` writes it: the shortest decimal that reads back as
         * it, in plain digits with no trailing zero (`1`, `0.5`, `0.0001`), where Double.toString
         * writes `1.0E-4`. sdk/testdata's vectors hold both SDKs to it.
         */
        fun rateText(rate: Double): String =
            BigDecimal(rate.toString()).stripTrailingZeros().toPlainString()

        /** Whether [installId] is in the sample at [rate]: its fraction is under it. */
        fun sampled(installId: String, rate: Double): Boolean = fractionOf(installId) < rate

        /**
         * Where [installId] falls in [0, 1): the first 8 bytes of the SHA-256 of its UTF-8, read
         * big-endian and unsigned, over 2^64, as sdk/testdata's vectors have it: Python wrote them
         * apart from either SDK and both SDKs' tests read, so an install is sampled by both or by
         * neither.
         */
        fun fractionOf(installId: String): Double {
            val digest = MessageDigest.getInstance("SHA-256").digest(installId.toByteArray())
            var prefix = 0uL
            for (i in 0 until PREFIX_BYTES) {
                prefix = (prefix shl Byte.SIZE_BITS) or digest[i].toUByte().toULong()
            }
            // ULong.toDouble rounds once, to the nearest, as Python's and Swift's conversions do
            return prefix.toDouble() / TWO_TO_THE_64
        }

        private const val PREFIX_BYTES = 8
        private const val TWO_TO_THE_64 = 18_446_744_073_709_551_616.0
    }
}

/**
 * The severities in their order, for "at or above the threshold". A word this SDK does not know
 * ranks as `error`: as a threshold, every line ranking above it would take a stack and send a
 * logged error vigil refuses.
 */
internal fun LogSeverity.rank(): Int =
    LogSeverity.known.indexOf(this).takeIf { it >= 0 }
        ?: LogSeverity.known.indexOf(LogSeverity.error)

/** A day: `start` asks for settings answered longer ago than this. */
internal const val SETTINGS_MAX_AGE_MS = 24 * 60 * 60 * 1000L

/** vigil's `rateHeldFor`, two days: a launch samples by no settings answered longer ago. */
internal const val RATE_HELD_MS = 2 * SETTINGS_MAX_AGE_MS
