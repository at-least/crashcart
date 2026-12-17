package vigil.sdk

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.URL
import java.util.zip.GZIPOutputStream
import kotlin.coroutines.Continuation
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.startCoroutine
import vigil.sdk.api.GetSettings
import vigil.sdk.api.OneRPCCallException
import vigil.sdk.api.OneRPCRefused
import vigil.sdk.api.OneRPCRequest
import vigil.sdk.api.OneRPCResponse
import vigil.sdk.api.OneRPCSignedInTransport
import vigil.sdk.api.OneRPCUnreadableAnswer
import vigil.sdk.api.OneRPCUnwritableInput
import vigil.sdk.api.SendRecords
import vigil.sdk.api.Settings
import vigil.sdk.api.getSettings
import vigil.sdk.api.sendRecords

/** What vigil said to a batch, or to a call for the settings. */
internal sealed interface Sent {
    /** Stored, or answered: the service's settings, which every answer carries. */
    data class Stored(val settings: Settings) : Sent

    /**
     * 400: vigil never stores this batch, which is deleted; or never answers this settings call,
     * asked again at the next launch.
     */
    data class Refused(val reason: String) : Sent

    /**
     * Every other answer (401, 429, 503, a 200 that is not vigil's) and the network: the same
     * batch, later.
     */
    data class Later(val reason: String) : Sent
}

internal interface Sender {
    /** [batch] is a sealed batch as [LogQueue] read it back. */
    fun send(batch: SendRecords.Input): Sent

    /** Asks for the install's settings, naming the release it runs. */
    fun ask(call: GetSettings.Input): Sent
}

/**
 * Sends a batch with the API's `sendRecords`, and asks for the settings with its `getSettings`,
 * over an [OneRPCSignedInTransport] that POSTs its body gzipped (java.util.zip) on the platform's
 * HttpURLConnection: the SDK brings no HTTP library into the app, so it cannot meet another version
 * of one there.
 */
internal class HttpSender(private val url: String, private val key: String) : Sender {
    /**
     * What a request's path is appended to, or null for a URL the app gave that is none, or of
     * another scheme than http's (an `ftp:` or `file:` URL opens no HttpURLConnection): every send
     * is then later, and `start` never fails.
     */
    private val base: String? =
        try {
            val base = url.trimEnd('/') + "/"
            URL(base).takeIf { it.protocol in HTTP_SCHEMES }?.let { base }
                ?: throw MalformedURLException("$url is not an http or https URL")
        } catch (e: MalformedURLException) {
            System.err.println("vigil was given no URL it can send to: $e")
            null
        }

    override fun send(batch: SendRecords.Input): Sent = call { transport ->
        transport.sendRecords(batch).settings
    }

    override fun ask(call: GetSettings.Input): Sent = call { transport ->
        transport.getSettings(call).settings
    }

    /** One of the API's calls, its answer's settings or what failed it. */
    private fun call(block: suspend (Transport) -> Settings): Sent {
        val transport = Transport(base ?: return Sent.Later("$url is not a URL"))
        return try {
            Sent.Stored(inPlace { block(transport) })
        } catch (e: OneRPCCallException) {
            when (e) {
                // a batch JSON cannot hold is one it never will
                is OneRPCUnwritableInput -> Sent.Refused(e.toString())
                is OneRPCRefused -> {
                    val detail = e.error.errors.firstOrNull()?.detail.orEmpty()
                    answered(e.status, detail.ifEmpty { "no detail" })
                }
                // a proxy's page is no error body, and its 200 no stored batch
                is OneRPCUnreadableAnswer ->
                    answered(e.response.status, e.response.body.ifEmpty { "an empty body" })
            }
        } catch (e: IOException) {
            Sent.Later(e.toString())
        } catch (e: RuntimeException) {
            // HttpURLConnection refuses a header or a permission this way: one failed send, said
            // once a streak
            Sent.Later(e.toString())
        }
    }

    /** What an answer that stored nothing means for the batch, its reason cut short. */
    private fun answered(status: Int, reason: String): Sent {
        val said = cut(reason, MAX_REASON_CHARS)
        return when (status) {
            200 -> Sent.Later("http 200: not vigil's answer: $said")
            400 -> Sent.Refused(said)
            else -> Sent.Later("http $status: $said")
        }
    }

    /** The API's requests sent to [base]. */
    private inner class Transport(private val base: String) : OneRPCSignedInTransport {
        override suspend fun send(request: OneRPCRequest): OneRPCResponse = post(base, request)
    }

    /** One request, its body gzipped; the answer's body is read up to [MAX_ANSWER_BYTES]. */
    private fun post(base: String, request: OneRPCRequest): OneRPCResponse {
        val zipped =
            ByteArrayOutputStream()
                .also { out ->
                    GZIPOutputStream(out).use { it.write(request.body.orEmpty().toByteArray()) }
                }
                .toByteArray()
        var opened: HttpURLConnection? = null
        try {
            // inside the try: opening throws an IOException when the URL's handler cannot
            val c = URL(base + request.path).openConnection() as HttpURLConnection
            opened = c
            c.requestMethod = request.verb.name
            c.doOutput = true
            c.connectTimeout = TIMEOUT_MS
            c.readTimeout = TIMEOUT_MS
            c.setFixedLengthStreamingMode(zipped.size)
            c.setRequestProperty("Content-Type", "application/json")
            c.setRequestProperty("Content-Encoding", "gzip")
            c.setRequestProperty("Authorization", "Bearer $key")
            c.outputStream.use { it.write(zipped) }
            val status = c.responseCode
            val body = (if (status < 400) c.inputStream else c.errorStream)
            val text =
                body?.use { readAtMost(it, MAX_ANSWER_BYTES) }?.toString(Charsets.UTF_8).orEmpty()
            return OneRPCResponse(status, text)
        } finally {
            opened?.disconnect()
        }
    }

    private companion object {
        const val TIMEOUT_MS = 30_000
        val HTTP_SCHEMES = setOf("http", "https")
        const val MAX_ANSWER_BYTES = 64 * 1024
        const val MAX_REASON_CHARS = 200
    }
}

/**
 * [block] run to its end on this thread: the API's client functions suspend only in
 * [OneRPCSignedInTransport.send], and [HttpSender]'s returns without suspending, so no coroutine
 * library is needed.
 */
private fun <T> inPlace(block: suspend () -> T): T {
    var result: Result<T>? = null
    block.startCoroutine(Continuation(EmptyCoroutineContext) { result = it })
    return checkNotNull(result) { "the API's call suspended" }.getOrThrow()
}
