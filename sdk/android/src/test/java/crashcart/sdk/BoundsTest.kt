package crashcart.sdk

import java.io.ByteArrayInputStream
import java.io.InputStream
import org.junit.Assert.assertEquals
import org.junit.Test

/** What the SDK reads from the device or the app is read up to a bound, never whole. */
class BoundsTest {
    @Test
    fun aStreamIsReadUpToItsLimitAndNoFurther() {
        var read = 0
        val endless =
            object : InputStream() {
                override fun read(): Int {
                    read++
                    return 7
                }
            }
        assertEquals(1000, readAtMost(endless, 1000).size)
        assertEquals("bytes read of an endless stream", 1000, read)
        assertEquals(
            listOf<Byte>(1, 2),
            readAtMost(ByteArrayInputStream(byteArrayOf(1, 2)), 10).toList(),
        )
    }

    @Test
    fun aTextIsCutAtItsLimitAndNeverInsideASurrogatePair() {
        assertEquals("abc", cut("abcdef", 3))
        assertEquals("abc", cut("abc", 3))
        assertEquals("a", cut("a😀b", 2))
        assertEquals("a😀", cut("a😀b", 3))
    }
}
