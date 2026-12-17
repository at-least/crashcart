package vigil.sdk

import com.sun.net.httpserver.HttpServer
import java.net.InetSocketAddress
import java.util.zip.GZIPInputStream
import kotlinx.serialization.serializer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import vigil.sdk.api.GetSettings
import vigil.sdk.api.LogSeverity
import vigil.sdk.api.OneRPCJson
import vigil.sdk.api.OperationBudget
import vigil.sdk.api.SendRecords
import vigil.sdk.api.Settings

/** vigil's v1/SendRecords as ingest answers it: 200, or a status and its error body. */
class HttpSenderTest {
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
    private var status = 200
    private var errorBody = ""
    private var storedBody =
        """{"batchID":"0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b",""" +
            """"settings":{"rate":1,"threshold":"error","budgets":[]}}"""
    private var path = ""
    private var got = ByteArray(0)
    private var auth = ""
    private var contentType = ""
    private var contentEncoding = ""

    init {
        server.createContext("/") { ex ->
            path = ex.requestURI.path
            auth = ex.requestHeaders.getFirst("Authorization").orEmpty()
            contentType = ex.requestHeaders.getFirst("Content-Type").orEmpty()
            contentEncoding = ex.requestHeaders.getFirst("Content-Encoding").orEmpty()
            val raw = ex.requestBody.readBytes()
            got =
                if (contentEncoding == "gzip") {
                    GZIPInputStream(raw.inputStream()).readBytes()
                } else {
                    raw
                }
            val b = (if (status == 200) storedBody else errorBody).toByteArray()
            ex.responseHeaders.add("Content-Type", "application/json")
            ex.sendResponseHeaders(status, b.size.toLong())
            ex.responseBody.write(b)
            ex.close()
        }
        server.start()
    }

    @After fun stop() = server.stop(0)

    private val sender = HttpSender("http://127.0.0.1:${server.address.port}/", "key-1")
    private val batch = batchOf(launchOf("219"))

    @Test
    fun aStoredBatchArrivesWholeAsGzippedJsonWithTheBearerKey() {
        assertEquals(storedAtOne, sender.send(batch))
        assertEquals("/v1/SendRecords", path)
        assertArrayEquals(
            OneRPCJson.encodeToString(serializer<SendRecords.Input>(), batch).toByteArray(),
            got,
        )
        assertEquals("Bearer key-1", auth)
        assertEquals("application/json", contentType)
        assertEquals("gzip", contentEncoding)
    }

    /**
     * A settings call names the install's release and is answered with the service's settings,
     * which the next launch samples by.
     */
    @Test
    fun aSettingsCallIsAnsweredWithTheServicesSettings() {
        storedBody =
            """{"settings":{"rate":0.25,"threshold":"warn",""" +
                """"budgets":[{"operation":"checkout","milliseconds":800}]}}"""
        val launch = launchOf("219")
        val call =
            GetSettings.Input(
                installID = launch.installID,
                version = launch.version,
                build = launch.build,
                environment = launch.environment,
                platform = launch.platform,
            )
        assertEquals(
            Sent.Stored(
                Settings(
                    rate = 0.25,
                    threshold = LogSeverity.warn,
                    budgets = listOf(OperationBudget("checkout", 800)),
                ),
            ),
            sender.ask(call),
        )
        assertEquals("/v1/GetSettings", path)
        assertEquals("Bearer key-1", auth)
        assertEquals(
            OneRPCJson.encodeToString(serializer<GetSettings.Input>(), call),
            got.toString(Charsets.UTF_8),
        )
    }

    @Test
    fun a400IsRefusedWithVigilsDetail() {
        status = 400
        errorBody =
            """{"errors":[{"code":"PARAMETER_ERROR.INVALID","detail":"the body is not a batch: """ +
                """launch: missing","status":"400","title":"An invalid parameter"}]}"""
        assertEquals(
            Sent.Refused("the body is not a batch: launch: missing"),
            sender.send(batch),
        )
    }

    /** Only a refused batch is deleted: a wrong key or a busy vigil must leave it on the device. */
    @Test
    fun everyOtherAnswerKeepsTheBatchForLaterAndNamesItsStatus() {
        // the JVM's HttpURLConnection gives no error body for a 401 in streaming mode; the status
        // is what decides
        for (http in listOf(401, 413, 429, 500, 503)) {
            status = http
            errorBody =
                """{"errors":[{"code":"BUSY","detail":"send again later","status":"$http",""" +
                    """"title":"Busy"}]}"""
            val sent = sender.send(batch)
            assertTrue("$http: $sent", sent is Sent.Later && sent.reason.startsWith("http $http"))
        }
        assertEquals(Sent.Later("http 503: send again later"), sender.send(batch))
    }

    /**
     * A 200 of something in front of vigil (Caddy's empty one where no route matches) stored
     * nothing: the batch stays on the device.
     */
    @Test
    fun a200ThatIsNotVigilsAnswerIsLater() {
        val long = "x".repeat(300)
        // a batchID alone is no answer of a vigil this SDK speaks to, which answers settings too
        val noSettings = """{"batchID":"0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b"}"""
        for ((body, said) in
            listOf(
                "" to "an empty body",
                "{}" to "{}",
                long to long.take(200),
                noSettings to noSettings,
            )) {
            storedBody = body
            assertEquals(
                Sent.Later("http 200: not vigil's answer: $said"),
                sender.send(batch),
            )
        }
    }

    @Test
    fun a400ThatNamesNoErrorIsRefused() {
        status = 400
        errorBody = """{"errors":[]}"""
        assertEquals(Sent.Refused("no detail"), sender.send(batch))
    }

    /** A 400 a proxy answered with its own page is refused too, its page said cut short. */
    @Test
    fun a400WithAProxysPageIsRefused() {
        status = 400
        errorBody = "<html>Bad Request</html>" + " ".repeat(1_000)
        assertEquals(
            Sent.Refused("<html>Bad Request</html>" + " ".repeat(176)),
            sender.send(batch),
        )
    }

    @Test
    fun aProxysPageIsSaidAsItIsCutShort() {
        status = 502
        errorBody = "<html>Bad Gateway</html>" + " ".repeat(1_000_000)
        assertEquals(
            Sent.Later("http 502: " + ("<html>Bad Gateway</html>" + " ".repeat(176))),
            sender.send(batch),
        )
    }

    /** A URL the app gave that is none fails no `start`: every send is later. */
    @Test
    fun noUrlIsLater() {
        assertEquals(
            Sent.Later("vigil.example is not a URL"),
            HttpSender("vigil.example", "k").send(batch),
        )
    }

    /** A URL of another scheme than http's is no endpoint: every send waits, none throws. */
    @Test
    fun aURLOfAnotherSchemeIsLater() {
        for (url in listOf("ftp://example.com", "file:///tmp/vigil", "jar:file:/x!/y")) {
            val sent = HttpSender(url, "k").send(batch)
            assertTrue("$url: $sent", sent is Sent.Later)
        }
    }

    /**
     * A header HttpURLConnection refuses throws no exception out of the sender: the send is later.
     */
    @Test
    fun aRefusedHeaderIsLater() {
        val sent = HttpSender("http://127.0.0.1:${server.address.port}/", "key\r\nX: y").send(batch)
        assertTrue("$sent", sent is Sent.Later)
    }

    @Test
    fun noServerIsLater() {
        server.stop(0)
        val sent = sender.send(batch)
        assertTrue("$sent", sent is Sent.Later)
    }
}
