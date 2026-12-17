package vigil.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

/** What the SDK reads of the process from Android and plants for its exit record. */
class ExitsTest {
    /** A trace past the most is left out, said on System.err; an empty one is none. */
    @Test
    fun aTracePastTheMostIsLeftOutAndSaysSo() {
        val said = java.io.ByteArrayOutputStream()
        val err = java.io.PrintStream(said, true)
        val most = ByteArray(MAX_TRACE_BYTES) { 'x'.code.toByte() }
        assertEquals(MAX_TRACE_BYTES, traceOf(most.inputStream(), 4711, err)?.size)
        assertEquals(null, traceOf((most + 'x'.code.toByte()).inputStream(), 4711, err))
        assertEquals(null, traceOf(ByteArray(0).inputStream(), 4711, err))
        assertEquals(null, traceOf(null, 4711, err))
        assertEquals(
            "vigil left out the trace of pid 4711's exit record: past $MAX_TRACE_BYTES bytes\n",
            said.toString(),
        )
    }

    @Test
    fun theReleaseIsReadBackFromTheSummaryItWasPlantedInAndFromNoOther() {
        val release = PlantedRelease("2026.11.14", "219")
        assertEquals(release, releaseOf(stateSummary(release)))
        assertEquals(null, releaseOf(null))
        assertEquals(
            "the app's own summary is no release",
            null,
            releaseOf("level=3".toByteArray()),
        )
        assertEquals(
            "an SDK of one release field planted it",
            null,
            releaseOf("vigil\n2026.11.14+219".toByteArray()),
        )
        assertEquals(
            "Android refuses a summary past 128 bytes",
            listOf(128, null),
            listOf(120, 121).map { stateSummary(PlantedRelease("v".repeat(it), "1"))?.size },
        )
    }

    @Test
    fun theMapIdIsReadFromAFrameR8Named() {
        val r8 =
            arrayOf(
                StackTraceElement(
                    "d0",
                    "a",
                    "r8-map-id-d479b6fe91574ba3eb5b70275e974d8639661a59bdf110192b2292039bfa5c50",
                    3,
                ),
                StackTraceElement(
                    "App",
                    "onCreate",
                    "r8-map-id-d479b6fe91574ba3eb5b70275e974d8639661a59bdf110192b2292039bfa5c50",
                    9,
                ),
            )
        assertEquals(
            "d479b6fe91574ba3eb5b70275e974d8639661a59bdf110192b2292039bfa5c50",
            r8MapId(r8),
        )
        assertEquals(
            "a build R8 did not process",
            null,
            r8MapId(
                arrayOf(StackTraceElement("vigil.sdk.Vigil", "start", "Vigil.kt", 50)),
            ),
        )
        assertEquals(
            "a frame without a file name",
            null,
            r8MapId(arrayOf(StackTraceElement("d0", "a", null, -1))),
        )
        assertEquals("this test's own build, which R8 did not process", null, r8MapId())
    }
}
