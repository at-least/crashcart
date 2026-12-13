package crashcart.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

/** What the SDK reads of the process from Android and plants for its exit record. */
class ExitsTest {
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
            releaseOf("crashcart\n2026.11.14+219".toByteArray()),
        )
        assertEquals(
            "Android refuses a summary past 128 bytes",
            listOf(128, null),
            listOf(116, 117).map { stateSummary(PlantedRelease("v".repeat(it), "1"))?.size },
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
                arrayOf(StackTraceElement("crashcart.sdk.Crashcart", "start", "Crashcart.kt", 50)),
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
