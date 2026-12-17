@file:OptIn(kotlin.time.ExperimentalTime::class)

package vigil.sdk

import java.io.File
import java.nio.file.Files
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import vigil.sdk.Vigil.Severity
import vigil.sdk.api.Attribute
import vigil.sdk.api.BatchRecord
import vigil.sdk.api.GetSettings
import vigil.sdk.api.JVMFrame
import vigil.sdk.api.JVMSite
import vigil.sdk.api.LogSeverity
import vigil.sdk.api.LogSite
import vigil.sdk.api.OperationBudget
import vigil.sdk.api.OperationOutcome
import vigil.sdk.api.SendRecords

/** Launches of one install, each sampled by the settings the launches before it kept. */
class SamplingTest {
    private val dir: File = Files.createTempDirectory("vigil").toFile()
    private val sent = mutableListOf<SendRecords.Input>()
    private val asked = mutableListOf<GetSettings.Input>()

    @Volatile private var answer: Sent = storedAtOne

    @Volatile private var askAnswer: Sent = storedAtOne

    @Volatile private var nowMs = 1_765_400_000_000L
    private val executors = mutableListOf<ScheduledExecutorService>()

    /** The calls in the order they were made: `ask` or `send`. */
    private val calls = mutableListOf<String>()

    private val sender =
        senderOf(
            ask = { call ->
                synchronized(sent) {
                    asked += call
                    calls += "ask"
                }
                askAnswer
            },
        ) { batch ->
            synchronized(sent) {
                sent += batch
                calls += "send"
            }
            answer
        }

    init {
        // the install's id, whose fraction is 0.696 (sdk/testdata/sampling.json)
        writeAtomically(File(dir, "install_id"), INSTALL.toByteArray())
    }

    /** A launch of [version] in the process [pid], as `Vigil.start` opens it. */
    private fun launch(pid: Long, version: String = "219"): Recorder {
        val executor = Executors.newSingleThreadScheduledExecutor()
        executors += executor
        return Vigil.open(
            dir,
            { id, sampling ->
                launchOf(version, installID = id)
                    .copy(
                        sampled = sampling.sampled,
                        rate = sampling.rate,
                        threshold = sampling.threshold,
                    )
            },
            sender,
            { nowMs },
            { nowMs },
            executor,
            pid,
        )
    }

    @After
    fun endTheLaunches() {
        executors.forEach { it.shutdownNow() }
    }

    private fun sentNow() = synchronized(sent) { sent.toList() }

    private fun keep(
        rate: Double,
        version: String = "219",
        answeredAtMs: Long = nowMs,
        budgets: List<OperationBudget> = emptyList(),
    ) =
        KeptSettings.write(
            dir,
            KeptSettings(
                settings = settingsOf(rate, budgets = budgets),
                answeredAtMs = answeredAtMs,
                version = version,
                build = "1",
            ),
        )

    private val site = JVMSite(listOf(JVMFrame("shop.Pay", "pay", "Pay.kt", 3)))

    /**
     * Both SDKs sample an install alike: the vectors are Python's, apart from either SDK, and hold
     * an id whose first byte has its top bit set, which a signed read would sample at every rate,
     * and each id at its own fraction, which a `<=` would sample.
     */
    @Test
    fun theTwoSDKsSampleTheSameInstalls() {
        val vectors = Json.parseToJsonElement(File("../testdata/sampling.json").readText())
        val cases = vectors.jsonObject.getValue("cases").jsonArray
        assertTrue("${cases.size} cases", cases.size >= 8)
        for (case in cases) {
            val id = case.jsonObject.getValue("installID").jsonPrimitive.content
            val fraction = case.jsonObject.getValue("fraction").jsonPrimitive.double
            assertEquals(id, fraction, Sampling.fractionOf(id), 0.0)
            for (rated in case.jsonObject.getValue("rates").jsonArray) {
                val rate = rated.jsonObject.getValue("rate").jsonPrimitive.double
                val sampled = rated.jsonObject.getValue("sampled").jsonPrimitive.boolean
                val text = rated.jsonObject.getValue("text").jsonPrimitive.content
                assertEquals("$id: the text of $rate", text, Sampling.rateText(rate))
                assertEquals("$id at $rate", sampled, Sampling.sampled(id, rate))
            }
        }
    }

    /**
     * An install vigil has not answered yet sends its problems alone, with the lines before each,
     * and asks for its settings, which the next launch samples by; no start, no line of itself.
     */
    @Test
    fun anInstallWithNoSettingsYetSendsItsProblemsAlone() {
        val first = launch(pid = 1)
        first.log(Severity.INFO, "opened the cart", null, null)
        first.log(Severity.ERROR, "card declined", null, site)
        first.tickNow()
        assertEquals(listOf("219"), asked.map { it.version })
        val batches = sentNow()
        assertEquals("one batch, no start: $batches", listOf(false), batches.map { it.launchStart })
        val problem = batches.single()
        assertEquals(1, problem.loggedErrors.size)
        assertEquals(listOf("opened the cart", "card declined"), problem.logs.map { it.message })
        assertEquals(listOf(2L, 2L), problem.logs.map { it.contextOf })
        assertEquals(
            "no settings: the rate 1 and the threshold error",
            Triple(false, 1.0, LogSeverity.error),
            Triple(problem.launch.sampled, problem.launch.rate, problem.launch.threshold),
        )

        // vigil answered the rate 1: the next launch is sampled, and asks no more today
        val next = launch(pid = 2)
        next.log(Severity.INFO, "opened the cart", null, null)
        next.tickNow()
        assertEquals(1, asked.size)
        val later = sentNow().drop(1)
        assertEquals(1, later.count { it.launchStart })
        assertEquals(listOf(true, true), later.map { it.launch.sampled })
        assertEquals(listOf("opened the cart"), later.flatMap { it.logs }.map { it.message })
        assertEquals(listOf(null), later.flatMap { it.logs }.map { it.contextOf })
    }

    /**
     * An install outside the sample sends no line of itself and counts no session: each problem
     * goes with the last 50 lines the device kept, this launch's and the one's before, and the exit
     * record of the process before with that process's last lines.
     */
    @Test
    fun anInstallNotSampledSendsItsProblemsWithTheirContextAlone() {
        keep(rate = 0.5)
        answer = Sent.Stored(settingsOf(0.5))
        val first = launch(pid = 1)
        for (n in 1..60) first.log(Severity.INFO, "line $n", null, null)
        first.tickNow()
        first.log(Severity.ERROR, "card declined", null, site)
        first.tickNow()
        // killed before its tick: the next launch seals it into the ring for the exit record
        first.log(Severity.INFO, "after the error", null, null)
        first.drain(5_000)
        assertEquals(1, sentNow().size)
        val problem = sentNow().single()
        assertEquals(false, problem.launch.sampled)
        assertEquals(0.5, problem.launch.rate, 0.0)
        assertEquals(
            (12..60).map { "line $it" } + "card declined",
            problem.logs.map { it.message },
        )
        assertEquals(setOf(50L), problem.logs.map { it.contextOf }.toSet())
        assertTrue(
            "the report last: ${problem.records.last()}",
            problem.records.last() is BatchRecord.loggedError,
        )

        val next = launch(pid = 2)
        next.reportExits {
            listOf(
                exitOf(1, nowMs, reason = 4),
                exitOf(7, nowMs - 9, reason = 4),
                // swiped away while in the background: no problem, and not sent outside the sample
                exitOf(8, nowMs - 5, reason = 10).copy(importance = 400),
                // an ANR the user closed: the reason the user requested, the dump a hang
                exitOf(9, nowMs - 7, reason = 10, traceBase64 = "ZHVtcA==").copy(importance = 400),
            )
        }
        next.drain(5_000)
        val exits = sentNow().drop(1)
        assertEquals(listOf(7L, 9L, 1L), exits.flatMap { it.exits }.map { it.pid })
        assertEquals(emptyList<String>(), exits.first().logs.map { it.message })
        assertEquals(
            listOf("card declined", "after the error"),
            exits.last().logs.map { it.message }.takeLast(2),
        )
        assertEquals(50, exits.last().logs.size)
        assertEquals(listOf(false, false, false), exits.map { it.launchStart })
    }

    /**
     * Every answer carries the settings, which the next launch samples by: a launch's sampling is
     * fixed at its start. A launch asks for them when none were answered in a day or the last
     * answer was another release's.
     */
    @Test
    fun theSettingsReachAnInstallInEveryAnswer() {
        keep(rate = 1.0)
        val first = launch(pid = 1)
        answer = Sent.Stored(settingsOf(0.5, LogSeverity.warn))
        askAnswer = answer
        first.log(Severity.INFO, "sampled", null, null)
        first.tickNow()
        assertEquals(
            "sampled to its end",
            listOf(true, true),
            sentNow().map { it.launch.sampled },
        )
        assertEquals(emptyList<GetSettings.Input>(), asked)

        val second = launch(pid = 2)
        assertEquals(LogSeverity.warn, second.threshold)
        second.tickNow()
        assertEquals(emptyList<GetSettings.Input>(), asked)

        nowMs += SETTINGS_MAX_AGE_MS + 1
        launch(pid = 3).tickNow()
        assertEquals(1, asked.size)
        launch(pid = 4, version = "220").tickNow()
        assertEquals(listOf("219", "220"), asked.map { it.version })
        assertEquals("the first launch's start alone", 1, sentNow().count { it.launchStart })
    }

    /**
     * The exit record of the process before goes under that process's launch, so its crash weighs
     * as the launch it ended: a first launch, outside the sample, sends its crash with its lines
     * and counts it in no rate; a sampled one's crash counts beside its session. Under a rate
     * changed since, which vigil may no longer hold, it goes under the running launch instead.
     */
    @Test
    fun aCrashIsSentUnderTheLaunchItEnded() {
        val first = launch(pid = 1)
        first.log(Severity.INFO, "opened the app", null, null)
        first.tickNow()
        answer = Sent.Stored(settingsOf(0.9))
        val second = launch(pid = 2)
        second.reportExits {
            listOf(exitOf(1, nowMs, reason = 4), exitOf(9, nowMs - 9, reason = 4))
        }
        second.tickNow()
        val crashes = sentNow().filter { it.exits.isNotEmpty() }
        assertEquals(listOf(9L, 1L), crashes.flatMap { it.exits }.map { it.pid })
        assertEquals(listOf(true, false), crashes.map { it.launch.sampled })
        assertEquals(
            listOf(emptyList(), listOf("opened the app")),
            crashes.map { batch ->
                batch.logs.map { it.message }
            },
        )

        // the second launch was sampled at 1, the third at 0.9: the crash goes under the third
        val third = launch(pid = 3)
        third.reportExits { listOf(exitOf(2, nowMs, reason = 4)) }
        third.drain(5_000)
        val last = sentNow().last { it.exits.isNotEmpty() }
        assertEquals(listOf(2L), last.exits.map { it.pid })
        assertEquals(true to 0.9, last.launch.sampled to last.launch.rate)
    }

    /**
     * A launch samples by no settings vigil may no longer hold: answered more than two days ago, or
     * in the clock's future, or kept in a file that cannot be read, they are none: the launch sends
     * its problems alone, at no rate vigil checks, and asks again.
     */
    @Test
    fun settingsVigilMayNoLongerHoldAreNone() {
        val twoDays = 2 * SETTINGS_MAX_AGE_MS
        for ((pid, kept) in
            listOf<Pair<Long, () -> Unit>>(
                1L to { keep(rate = 1.0, answeredAtMs = nowMs - twoDays - 1) },
                2L to { keep(rate = 1.0, answeredAtMs = nowMs + 60_000) },
                3L to { File(dir, "settings").writeText("{\"settings\":") },
            )) {
            kept()
            val r = launch(pid = pid)
            r.tickNow()
            assertEquals("launch $pid: the threshold of none", LogSeverity.error, r.threshold)
            assertEquals("launch $pid asked", pid.toInt(), asked.size)
            assertEquals("launch $pid: no start", 0, sentNow().count { it.launchStart })
        }
        keep(rate = 1.0, answeredAtMs = nowMs - twoDays)
        launch(pid = 4).tickNow()
        assertEquals("settings of two days are still held", 1, sentNow().count { it.launchStart })
    }

    /**
     * A launch asks before it sends; vigil out of reach holds the batches back with the call, and a
     * refusal of the call, said in a line, holds back none.
     */
    @Test
    fun aSettingsCallGoesFirstAndARefusalHoldsNoBatchBack() {
        // answered a day and a minute ago: due, and still held, so the launch is sampled
        keep(rate = 1.0, answeredAtMs = nowMs - SETTINGS_MAX_AGE_MS - 60_000)
        askAnswer = Sent.Later("offline")
        val first = launch(pid = 1)
        first.tickNow()
        assertEquals(listOf("ask"), calls)
        nowMs += 60 * 60 * 1000L
        askAnswer = Sent.Refused("no such release")
        first.log(Severity.INFO, "opened the app", null, null)
        first.tickNow()
        assertEquals(listOf("ask", "ask", "send", "send"), calls)
        first.tickNow()
        assertEquals(
            listOf("opened the app", "vigil.settings status=refused reason=no such release"),
            sentNow().flatMap { it.logs }.map { it.message },
        )
        assertEquals("asked no more this launch", 2, asked.size)
    }

    /**
     * An operation's `tracestate` writes its launch's rate as both SDKs do: the shortest decimal
     * that reads back as it, in plain digits, where Double.toString writes `1.0E-4`.
     */
    @Test
    fun aRateIsWrittenInPlainDigitsInTheTracestate() {
        val vectors = Json.parseToJsonElement(File("../testdata/sampling.json").readText())
        val texts = vectors.jsonObject.getValue("rateTexts").jsonArray
        assertTrue("${texts.size} rates", texts.size >= 10)
        for (rated in texts) {
            val rate = rated.jsonObject.getValue("rate").jsonPrimitive.double
            val text = rated.jsonObject.getValue("text").jsonPrimitive.content
            assertEquals("the text of $rate", text, Sampling.rateText(rate))
        }
        assertEquals("vigil=s:android;r:0.0001", tracestate(0.0001))
    }

    /**
     * A sampled install sends its launch, its lines and every operation, ok or failed, in the
     * launch's batches; each operation is one of a trace whose `traceparent` says sampled, with the
     * rate vigil set in its `tracestate`.
     */
    @Test
    fun aSampledInstallSendsItsLaunchLinesAndOperations() {
        keep(rate = 1.0)
        val r = launch(pid = 1)
        val pay = r.begin("checkout", mapOf("cart" to "3 items"))
        r.log(Severity.INFO, "paying", null, null, mapOf("method" to "card"))
        nowMs += 40
        pay.end()
        val sync = r.begin("sync", emptyMap())
        sync.end(Vigil.Outcome.Failed("offline"))
        sync.end()
        r.tickNow()
        val batches = sentNow()
        assertEquals(listOf(true, false), batches.map { it.launchStart })
        val operations = batches.flatMap { it.operations }
        assertEquals(listOf("checkout", "sync"), operations.map { it.name })
        assertEquals(
            listOf(OperationOutcome.ok, OperationOutcome.failed),
            operations.map { it.outcome },
        )
        assertEquals(listOf(null, "offline"), operations.map { it.reason })
        assertEquals("a second end records nothing", listOf(1L, 1L), operations.map { it.count })
        assertEquals(listOf(Attribute("cart", "3 items")), operations.first().attributes)
        assertEquals(listOf(Attribute("method", "card")), batches.last().logs.single().attributes)
        val checkout = operations.first()
        assertEquals(
            "00-${checkout.traceID}-${checkout.spanID}-01",
            pay.traceparent,
        )
        assertEquals("vigil=s:android;r:1", pay.tracestate)
        assertEquals(nowMs - 40, checkout.start.toEpochMilliseconds())
        assertEquals("by the monotonic clock", listOf(40L, 0L), operations.map { it.durationMs })
        assertEquals(listOf(null), operations.map { it.parentSpanID }.distinct())
    }

    /**
     * A line logged while an operation runs carries its trace and span: the operation begun last
     * and not yet ended, whatever thread logs it.
     */
    @Test
    fun anOperationsLinesAreInItsTrace() {
        keep(rate = 1.0)
        val r = launch(pid = 1)
        r.log(Severity.INFO, "before", null, null)
        val outer = r.begin("checkout", emptyMap())
        r.log(Severity.INFO, "in checkout", null, null)
        val inner = r.begin("pay", emptyMap())
        val other = Thread { r.log(Severity.INFO, "in pay, from another thread", null, null) }
        other.start()
        other.join()
        inner.end()
        r.log(Severity.INFO, "in checkout again", null, null)
        r.drain(5_000)
        assertEquals(
            "operations.running holds the ones running alone",
            1,
            File(dir, "operations.running").readLines().size,
        )
        outer.end()
        r.log(Severity.INFO, "after", null, null)
        r.tickNow()
        assertEquals(false, File(dir, "operations.running").exists())
        val spans = sentNow().flatMap { it.operations }.associate { it.name to it.spanID }
        val traces = sentNow().flatMap { it.operations }.associate { it.spanID to it.traceID }
        assertEquals(
            listOf(
                "before" to null,
                "in checkout" to spans["checkout"],
                "in pay, from another thread" to spans["pay"],
                "in checkout again" to spans["checkout"],
                "after" to null,
            ),
            sentNow().flatMap { it.logs }.map { it.message to it.spanID },
        )
        for (line in sentNow().flatMap { it.logs }) {
            assertEquals(line.message, traces[line.spanID], line.traceID)
        }
    }

    /**
     * An operation a killed launch never ended is a failure at the next start, under the launch
     * that began it, its duration to the last line that launch wrote: a sampled launch's as an
     * operation, one outside the sample's as its problem, one a name with how many, with its
     * context.
     */
    @Test
    fun anOperationNotEndedIsAFailureAtTheNextStart() {
        val first = launch(pid = 1)
        first.begin("checkout", emptyMap())
        first.begin("checkout", emptyMap())
        first.begin("sync", emptyMap()).end()
        nowMs += 5_000
        first.log(Severity.INFO, "still paying", null, null)
        // killed: no tick, no drain, once its thread wrote what it was given
        executors.last().submit {}.get()
        executors.last().shutdownNow()

        keep(rate = 1.0)
        val second = launch(pid = 2)
        second.tickNow()
        val outside = sentNow().filter { it.operations.isNotEmpty() }
        assertEquals(listOf(false), outside.map { it.launch.sampled })
        val notEnded = outside.single().operations.single()
        assertEquals("checkout" to 2L, notEnded.name to notEnded.count)
        assertEquals(OperationOutcome.failed to "not ended", notEnded.outcome to notEnded.reason)
        assertEquals(5_000L, notEnded.durationMs)
        assertEquals(listOf("still paying"), outside.single().logs.map { it.message })

        second.begin("pay", emptyMap())
        second.begin("sync", emptyMap())
        executors.last().submit {}.get()
        executors.last().shutdownNow()
        launch(pid = 3).tickNow()
        // a batch each: together they could pass the cap
        assertEquals(
            listOf(listOf("pay"), listOf("sync")),
            sentNow()
                .filter { it.operations.isNotEmpty() }
                .takeLast(2)
                .map { batch ->
                    batch.operations.map { it.name }
                },
        )
        val sampled = sentNow().last { it.operations.isNotEmpty() }
        assertEquals(true, sampled.launch.sampled)
        assertEquals(listOf("sync"), sampled.operations.map { it.name })
        assertEquals("before any line of its launch", 0L, sampled.operations.single().durationMs)
        assertEquals(emptyList<String>(), sampled.logs.map { it.message })

        // the launch that began it sampled at 1, the next at 0.9, which vigil may hold alone: the
        // failure goes under the next
        launch(pid = 4).begin("upload", emptyMap())
        executors.last().submit {}.get()
        executors.last().shutdownNow()
        keep(rate = 0.9)
        launch(pid = 5).tickNow()
        val moved = sentNow().last { it.operations.isNotEmpty() }
        assertEquals(listOf("upload"), moved.operations.map { it.name })
        assertEquals(true to 0.9, moved.launch.sampled to moved.launch.rate)

        // the launch that began it sampled at 0.9, the next with settings three days old, so none
        // and outside the sample: vigil may not hold 0.9, so the failure goes under the next
        launch(pid = 6).begin("upload", emptyMap())
        executors.last().submit {}.get()
        executors.last().shutdownNow()
        nowMs += 3 * SETTINGS_MAX_AGE_MS
        launch(pid = 7).tickNow()
        val stale = sentNow().last { it.operations.isNotEmpty() }
        assertEquals(false to 1.0, stale.launch.sampled to stale.launch.rate)
    }

    /**
     * An install outside the sample sends an operation's problem (a failure, or a run past its
     * name's budget) once a launch for each name, at the tick, with the times it came, and its
     * context; an operation that is none, nothing. Its trace says unsampled.
     */
    @Test
    fun anOperationsProblemOutsideTheSampleIsSentOnceALaunchWithItsCount() {
        keep(
            rate = 0.5,
            budgets = listOf(OperationBudget("checkout", 100), OperationBudget("upload", 100)),
        )
        val r = launch(pid = 1)
        r.log(Severity.INFO, "opened the cart", null, null)
        val first = r.begin("checkout", emptyMap())
        repeat(2) { r.begin("checkout", emptyMap()).end(Vigil.Outcome.Failed("declined")) }
        first.end(Vigil.Outcome.Failed("declined"))
        r.begin("sync", emptyMap()).end(Vigil.Outcome.Failed("offline"))
        r.begin("search", emptyMap()).end()
        // an ok one past its name's budget is a problem too, one within it none
        r.begin("upload", emptyMap()).end()
        val slow = r.begin("upload", emptyMap())
        nowMs += 101
        slow.end()
        r.tickNow()
        r.begin("checkout", emptyMap()).end(Vigil.Outcome.Failed("declined"))
        r.tickNow()
        val problems = sentNow().filter { it.operations.isNotEmpty() }
        assertEquals(
            listOf("checkout" to 3L, "sync" to 1L, "upload" to 1L),
            problems.flatMap { it.operations }.map { it.name to it.count },
        )
        assertEquals(listOf(false, false, false), problems.map { it.launch.sampled })
        assertEquals("opened the cart", problems.first().logs.first().message)
        assertTrue("flags 00: ${first.traceparent}", first.traceparent.endsWith("-00"))
        assertEquals("vigil=s:android;r:0.5", first.tracestate)

        val budgets = mapOf("checkout" to 100L)
        val record = Begun("checkout", "a".repeat(32), "b".repeat(16), 0, emptyList())
        assertEquals(false, isProblem(record.record(Vigil.Outcome.Ok, 100, 1), budgets))
        assertEquals(true, isProblem(record.record(Vigil.Outcome.Ok, 101, 1), budgets))
        assertEquals(
            "no settings: no budget",
            false,
            isProblem(record.record(Vigil.Outcome.Ok, 101, 1), null),
        )
    }

    /**
     * With no settings, an operation's `tracestate` is none: its rate is no rate vigil set. One
     * named "" is not recorded, said in a line; a name and an attribute are cut to the bytes vigil
     * takes, at a character's start.
     */
    @Test
    fun anOperationWithNoSettingsCarriesNoRate() {
        val r = launch(pid = 1)
        val op = r.begin("checkout", emptyMap())
        assertNull(op.tracestate)
        r.begin("", emptyMap()).end(Vigil.Outcome.Failed("x"))
        r.log(Severity.ERROR, "card declined", null, site)
        r.tickNow()
        assertEquals(
            listOf("vigil.operation status=refused reason=empty_name", "card declined"),
            sentNow().flatMap { it.logs }.map { it.message },
        )
        assertEquals(emptyList<String>(), sentNow().flatMap { it.operations }.map { it.name })
        assertEquals("é".repeat(64), cutBytes("é".repeat(65), MAX_NAME_BYTES))
        assertEquals("a" + "é".repeat(63), cutBytes("a" + "é".repeat(64), MAX_NAME_BYTES))
    }

    /**
     * A launch stopped by its disk before its queue opened leaves the operations the launch before
     * never ended: the next launch records them.
     */
    @Test
    fun aLaunchStoppedBeforeItsQueueOpenedLeavesTheNotEndedToTheNext() {
        val first = launch(pid = 1)
        first.begin("checkout", emptyMap())
        first.log(Severity.INFO, "paying", null, null)
        executors.last().submit {}.get()
        executors.last().shutdownNow()
        // the next open seals the line into the ring first, which a directory in its place refuses
        val ring = File(dir, "ring.lines")
        ring.delete()
        File(ring, "in the way").mkdirs()
        launch(pid = 2).drain(5_000)
        assertTrue("the ring's way cleared", ring.deleteRecursively())
        launch(pid = 3).tickNow()
        assertEquals(
            listOf("checkout" to "not ended"),
            sentNow().flatMap { it.operations }.map { it.name to it.reason },
        )
    }

    /**
     * A line's attributes are the map as it was when the app logged it: the recorder's thread reads
     * the line later, and an app that reuses its map would otherwise send what it holds then, or
     * have the thread fail on it while the app writes it.
     */
    @Test
    fun aLinesAttributesAreTheMapAsLogged() {
        keep(rate = 1.0)
        val r = launch(pid = 1)
        val busy = java.util.concurrent.CountDownLatch(1)
        executors.last().submit { busy.await() }
        val attributes = mutableMapOf("cart" to "3 items")
        r.log(Severity.INFO, "opened the cart", null, null, attributes)
        attributes["cart"] = "9 items"
        busy.countDown()
        r.tickNow()
        assertEquals(
            listOf(Attribute("cart", "3 items")),
            sentNow().flatMap { it.logs }.single { it.message == "opened the cart" }.attributes,
        )
    }

    /**
     * What an operation holds is cut to what vigil takes (a name and a key to 128 bytes, a value
     * and a reason to 1,024, its first 32 attributes), and an app that never ends one cannot grow
     * what the SDK keeps of them: past 100 running, one more is not recorded, said in a line.
     */
    @Test
    fun anOperationIsCutToWhatVigilTakesAndItsRunningOnesAreBounded() {
        keep(rate = 1.0)
        val r = launch(pid = 1)
        val many = (1..40).associate { "k".repeat(200) + it to "v".repeat(2_000) }
        r.begin("n".repeat(200), many).end(Vigil.Outcome.Failed("r".repeat(2_000)))
        repeat(100) { r.begin("leak", emptyMap()) }
        r.begin("one too many", emptyMap()).end()
        r.tickNow()
        val cut = sentNow().flatMap { it.operations }.single()
        assertEquals(128, cut.name.length)
        assertEquals(32, cut.attributes.size)
        // keys apart within their first bytes, given last first: the 32 kept are the first by key
        val apart = (40 downTo 1).associate { "k" + it.toString().padStart(2, '0') to "v" }
        assertEquals(
            "the first 32 by key",
            (1..32).map { "k" + it.toString().padStart(2, '0') },
            attributesOf(apart).map { it.key },
        )
        assertEquals(
            "by code point, as Swift orders scalars: U+1F600 after U+FFFD, where UTF-16 puts it first",
            listOf("\uFFFD", "\uD83D\uDE00"),
            attributesOf(mapOf("\uD83D\uDE00" to "a", "\uFFFD" to "b")).map { it.key },
        )
        assertEquals(
            "unnormalized: e and a combining acute before f, as their scalars are, where é is after",
            listOf("e\u0301", "f"),
            attributesOf(mapOf("f" to "a", "e\u0301" to "b")).map { it.key },
        )
        assertEquals(
            setOf(128 to 1_024),
            cut.attributes.map { it.key.length to it.value.length }.toSet(),
        )
        assertEquals(1_024, cut.reason?.length)
        assertEquals(
            listOf("vigil.operation status=refused reason=too_many_running running=100"),
            sentNow().flatMap { it.logs }.map { it.message },
        )
    }

    /**
     * The ring keeps the lines a sampled launch sent too: a problem of the launch after, outside
     * the sample, goes with them.
     */
    @Test
    fun theRingKeepsTheLinesASampledLaunchSent() {
        keep(rate = 1.0)
        answer = Sent.Stored(settingsOf(0.5))
        val sampled = launch(pid = 1)
        sampled.log(Severity.INFO, "sampled line", null, null)
        sampled.tickNow()
        val outside = launch(pid = 2)
        outside.log(Severity.ERROR, "card declined", null, site)
        outside.tickNow()
        val problem = sentNow().last()
        assertEquals(
            listOf("sampled line", "card declined"),
            problem.logs.map { it.message },
        )
    }

    /**
     * Before Android 11 a crash leaves no exit record: its line is a logged error at the
     * throwable's frames, sent by a launch outside the sample with its context as the process dies.
     * With exit records it is a line alone, the record the report.
     */
    @Test
    fun aCrashWithNoExitRecordIsALoggedErrorAtItsFrames() {
        val r = launch(pid = 1)
        r.log(Severity.INFO, "opened checkout", null, null)
        val e = IllegalStateException("no cart")
        assertNull(Vigil.crashSiteOf(e, exitRecords = true))
        val stackless = IllegalStateException("no stack").apply { stackTrace = emptyArray() }
        assertNull(
            "vigil refuses a site with no frame",
            Vigil.crashSiteOf(stackless, exitRecords = false),
        )
        r.log(
            Severity.FATAL,
            "vigil.crash thread=main",
            e,
            Vigil.crashSiteOf(e, exitRecords = false),
        )
        r.drain(5_000)
        r.tickNow()
        val crash = sentNow().single { it.loggedErrors.isNotEmpty() }
        assertEquals(false, crash.launch.sampled)
        assertEquals(
            "aCrashWithNoExitRecordIsALoggedErrorAtItsFrames",
            crash.loggedErrors.single().site.let {
                (it as LogSite.jvm).value.frames.first().method
            },
        )
        assertEquals("opened checkout", crash.logs.first().message)
    }

    /**
     * A new install id, made for one that could not be read, samples by no settings the install
     * before it kept: it asks vigil for its own, which tells vigil of the release it runs.
     */
    @Test
    fun aNewInstallIdAsksForItsOwnSettings() {
        keep(rate = 1.0)
        File(dir, "install_id").writeText("not-a-uuid")
        askAnswer = Sent.Later("offline")
        val r = launch(pid = 1)
        r.tickNow()
        assertEquals(1, asked.size)
        assertEquals("no start: unsampled", 0, sentNow().count { it.launchStart })
        // no answer came: the launch after it, the new id read back, still takes none
        launch(pid = 2).tickNow()
        assertEquals(2, asked.size)
        assertEquals("no start: unsampled", 0, sentNow().count { it.launchStart })
    }

    /**
     * Settings of the id before go whatever they are, a directory in their place too: the launch
     * records, takes none of them, asks for its own and keeps the answer.
     */
    @Test
    fun theSettingsOfTheIdBeforeGoWhateverTheyAre() {
        File(dir, "settings").mkdirs()
        File(dir, "settings/held").writeText("x")
        File(dir, "install_id").writeText("not-a-uuid")
        val r = launch(pid = 1)
        r.log(Severity.ERROR, "card declined", null, site)
        r.tickNow()
        assertEquals(1, asked.size)
        assertEquals(
            listOf("card declined"),
            sentNow().flatMap { it.loggedErrors }.map { it.message },
        )
        assertEquals(1.0, KeptSettings.read(dir)?.settings?.rate)
    }

    /**
     * The settings kept name the release they were answered to, and the next launch of another asks
     * again. A batch a launch of the release before left is sent after the running launch asked:
     * its answer is not kept under that release, or the next launch would ask once more.
     */
    @Test
    fun anOlderReleasesBatchLeavesTheSettingsKeptForTheRunningOne() {
        keep(rate = 1.0, version = "218")
        val before = launch(pid = 1, version = "218")
        before.log(Severity.INFO, "opened the cart", null, null)
        // killed: its line is left, and its launch's start, to the next launch to send
        executors.last().submit {}.get()
        executors.last().shutdownNow()

        // outside the sample, the launch of 219 sends no batch of its own whose answer is kept last
        keep(rate = 0.001, version = "218")
        val r = launch(pid = 2, version = "219")
        r.tickNow()
        assertEquals("the launch of 219 asked", listOf("219"), asked.map { it.version })
        assertTrue(
            "the batches of 218 were sent after it asked",
            sentNow().any { it.launch.version == "218" },
        )
        assertEquals(
            "the launch of 219 sent nothing",
            emptyList<SendRecords.Input>(),
            sentNow().filter { it.launch.version == "219" },
        )
        assertEquals("219", KeptSettings.read(dir)?.version)
    }

    /** A line at or above the launch's threshold is a logged error, and takes its site. */
    @Test
    fun aLineAtOrAboveTheThresholdTakesItsSite() {
        assertNotNull("a warn at the threshold warn", Vigil.siteOf(Severity.WARN, LogSeverity.warn))
        assertNotNull(
            "a fatal over the threshold error",
            Vigil.siteOf(Severity.FATAL, LogSeverity.error),
        )
        assertNull(Vigil.siteOf(Severity.INFO, LogSeverity.warn))
        assertNull(Vigil.siteOf(Severity.WARN, LogSeverity.error))
        // a threshold word this SDK does not know is error: no info or warn line sends a report
        assertNull(Vigil.siteOf(Severity.WARN, LogSeverity("loud")))
        assertNotNull(
            "an error at an unknown threshold",
            Vigil.siteOf(Severity.ERROR, LogSeverity("loud")),
        )
    }

    private companion object {
        const val INSTALL = "2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b"
    }
}
