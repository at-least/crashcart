@file:OptIn(kotlin.time.ExperimentalTime::class)

package vigil.sdk

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.PrintStream
import java.nio.file.Files
import java.util.Locale
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.time.Instant
import kotlinx.serialization.serializer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import vigil.sdk.Vigil.Severity
import vigil.sdk.api.AndroidExit
import vigil.sdk.api.JVMFrame
import vigil.sdk.api.JVMSite
import vigil.sdk.api.LogLine
import vigil.sdk.api.LogSeverity
import vigil.sdk.api.LogSite
import vigil.sdk.api.OneRPCJson
import vigil.sdk.api.SendRecords

class RecorderTest {
    private val dir: File = Files.createTempDirectory("vigil").toFile()
    private val sent = mutableListOf<SendRecords.Input>()

    @Volatile private var answer: Sent = storedAtOne

    @Volatile private var nowMs = 1_000_000L
    private val executors = mutableListOf<ScheduledExecutorService>()

    /** A launch of the app over the one directory: a second call is the next launch. */
    private fun launch(
        version: String,
        executor: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor(),
    ): Recorder {
        executors += executor
        return Recorder(
            dir,
            launchOf(version).copy(deviceModel = "M511CD", installID = INSTALL),
            senderOf { batch ->
                sent += batch
                answer
            },
            { nowMs },
            { nowMs },
            executor,
            PID,
            null,
            null,
        )
    }

    private val recorder = launch("219")

    private fun SendRecords.Input.messages() = logs.map { it.message }

    /** What was sent of the launches' lines: every launch's first batch, its start, left out. */
    private fun lineBatches() = sent.filter { it.logs.isNotEmpty() }

    private fun info(message: String) = recorder.log(Severity.INFO, message, null, null)

    private val systemErr = System.err
    private val err = ByteArrayOutputStream()

    init {
        System.setErr(PrintStream(err, true))
    }

    @After
    fun restoreSystemErrAndEndTheLaunches() {
        System.setErr(systemErr)
        dir.setWritable(true)
        executors.forEach { it.shutdownNow() }
    }

    private fun errLines() = err.toString().lines().filter { it.isNotEmpty() }

    @Test
    fun aTicksLinesAreOneBatchWithTheLaunchAndAStoredBatchIsDeleted() {
        recorder.start()
        info("op=app action=start")
        recorder.log(
            Severity.WARN,
            "op=http status=fail path=/v3",
            IllegalStateException("offline"),
            null,
        )
        recorder.tickNow()
        val batch = lineBatches().single()
        assertEquals(INSTALL, batch.launch.installID)
        assertEquals("M511CD", batch.launch.deviceModel)
        assertEquals("219", batch.launch.version)
        assertEquals(listOf(LogSeverity.info, LogSeverity.warn), batch.logs.map { it.severity })
        assertEquals("op=app action=start", batch.logs[0].message)
        assertEquals(Instant.fromEpochMilliseconds(1_000_000L), batch.logs[0].at)
        val failure = batch.logs[1].message
        assertTrue(
            failure,
            failure.startsWith(
                "op=http status=fail path=/v3\njava.lang.IllegalStateException: offline",
            ),
        )
        recorder.tickNow()
        assertEquals("a stored batch is deleted", 2, sent.size)
    }

    /**
     * A line with a site is also a logged error, sent once a launch for each site in a batch of its
     * own, at the tick after it with the times the site came until then; every call is a line too,
     * and the site sends no more in the launch.
     */
    @Test
    fun aSiteLoggedManyTimesInOneLaunchIsOneEvent() {
        recorder.start()
        val pay = JVMSite(listOf(JVMFrame("shop.Checkout", "pay", "Checkout.kt", 12)))
        val load = JVMSite(listOf(JVMFrame("shop.Checkout", "load", "Checkout.kt", 30)))
        repeat(3) { recorder.log(Severity.ERROR, "order $it failed", null, pay) }
        recorder.log(Severity.FATAL, "no profile", null, load)
        recorder.log(Severity.WARN, "slow", null, null)
        recorder.tickNow()
        val logged = sent.flatMap { it.loggedErrors }
        assertEquals(listOf("order 0 failed", "no profile"), logged.map { it.message })
        assertEquals(listOf(LogSeverity.error, LogSeverity.fatal), logged.map { it.severity })
        assertEquals(listOf(LogSite.jvm(pay), LogSite.jvm(load)), logged.map { it.site })
        assertEquals(listOf(3L, 1L), logged.map { it.count })
        val ownBatches = sent.filter { it.loggedErrors.isNotEmpty() }
        assertEquals(listOf(1, 1), ownBatches.map { it.reports.size + it.logs.size })
        assertEquals(5, sent.flatMap { it.logs }.size)

        recorder.log(Severity.ERROR, "order 3 failed", null, pay)
        recorder.tickNow()
        assertEquals("sent once a launch", 2, sent.flatMap { it.loggedErrors }.size)
    }

    /**
     * A crashing process's drain makes its held logged errors batches with their counts, and a
     * launch killed before its tick leaves them held: the next launch sends them as they were
     * written.
     */
    @Test
    fun aHeldLoggedErrorIsSentWhenTheProcessCrashesOrIsKilled() {
        answer = Sent.Later("offline")
        recorder.start()
        val pay = JVMSite(listOf(JVMFrame("shop.Checkout", "pay", "Checkout.kt", 12)))
        recorder.log(Severity.ERROR, "order 0 failed", null, pay)
        recorder.log(Severity.ERROR, "order 1 failed", null, pay)
        recorder.drain(5_000)
        val load = JVMSite(listOf(JVMFrame("shop.Checkout", "load", "Checkout.kt", 30)))
        val killedThread = Executors.newSingleThreadScheduledExecutor()
        val killed = launch("219", killedThread)
        killed.start()
        killed.log(Severity.ERROR, "no profile", null, load)
        killed.log(Severity.ERROR, "no profile again", null, load)
        // no tick, no drain: the process is killed once its thread wrote what it was given
        killedThread.submit {}.get()
        killedThread.shutdownNow()
        answer = storedAtOne
        val next = launch("219")
        next.start()
        next.tickNow()
        val logged = sent.flatMap { it.loggedErrors }.map { it.message to it.count }.toSet()
        assertEquals(setOf("order 0 failed" to 2L, "no profile" to 1L), logged)
    }

    /**
     * The wait doubles from the tick's 30 s to its 30 min cap, and every retry is the batch as
     * sealed.
     */
    @Test
    fun aBatchVigilCannotTakeNowIsSentAgainWholeAfterEachBackoff() {
        // before start, which sends the start's batch
        answer = Sent.Later("unavailable")
        recorder.start()
        info("op=nav to=login")
        recorder.tickNow()
        assertEquals(1, sent.size)
        for (seconds in listOf(30, 60, 120, 240, 480, 960, 1800, 1800)) {
            val before = sent.size
            nowMs += seconds * 1000L - 1
            recorder.tickNow()
            assertEquals(
                "no send 1 ms before the ${seconds}s backoff ends (failure $before)",
                before,
                sent.size,
            )
            nowMs += 1
            recorder.tickNow()
            assertEquals(
                "a send when the ${seconds}s backoff ends (failure $before)",
                before + 1,
                sent.size,
            )
        }
        assertEquals(
            "every retry is the same batch, batchID included",
            setOf(sent[0]),
            sent.toSet(),
        )
        assertEquals(true to emptyList<LogLine>(), sent[0].launchStart to sent[0].logs)
    }

    /** A refused batch is deleted, said in a warn line once a launch for each reason. */
    @Test
    fun aRefusedBatchIsDeletedAndSaysSo() {
        val refused = "vigil.send status=refused reason=release is required"
        // the start's batch, sent at start
        answer = Sent.Refused("release is required")
        recorder.start()
        recorder.drain(5_000)
        answer = storedAtOne
        info("op=nav to=login")
        recorder.tickNow()
        // a batch of lines, refused for another reason
        answer = Sent.Refused("the body is not a batch")
        info("op=nav to=home")
        recorder.tickNow()
        answer = storedAtOne
        recorder.tickNow()
        assertEquals(4, sent.size)
        assertEquals(listOf(refused, "op=nav to=login"), sent[1].messages())
        assertEquals(
            listOf("vigil.send status=refused reason=the body is not a batch"),
            sent[3].messages(),
        )
        assertEquals(LogSeverity.warn, sent[3].logs.single().severity)
    }

    /**
     * A launch vigil refuses every batch of sends its refusal's line once: said at every refusal,
     * the line's own batch would be refused in turn, and sent again at every tick.
     */
    @Test
    fun aLaunchVigilRefusesStopsSending() {
        answer = Sent.Refused("release is required")
        recorder.start()
        recorder.drain(5_000)
        repeat(4) { recorder.tickNow() }
        assertEquals("the start's batch, then its refusal's line", 2, sent.size)
    }

    /**
     * A disk that stops taking writes stops the recorder for the launch with one line: the lines
     * logged after it are dropped, also once the disk takes writes again, and the app's calls
     * return.
     */
    @Test
    fun aDiskFailureStopsTheRecorderForTheLaunchWithOneLine() {
        recorder.start()
        info("op=nav to=login")
        recorder.drain(5_000)
        assertEquals("the start, sent at once", 1, sent.size)
        dir.setWritable(false)
        recorder.tickNow()
        recorder.tickNow()
        info("op=nav to=home")
        dir.setWritable(true)
        recorder.tickNow()
        assertEquals("nothing is sent after the stop", emptyList<SendRecords.Input>(), sent.drop(1))
        assertEquals("one line for the stop: ${errLines()}", 1, errLines().size)
        assertTrue(
            errLines().single(),
            errLines().single().startsWith("vigil stopped recording: java.io."),
        )
    }

    @Test
    fun aBatchThatCannotBeSentSaysSoOncePerRunOfFailures() {
        answer = Sent.Later("unavailable: ingest is behind")
        recorder.start()
        info("op=nav to=login")
        recorder.tickNow()
        nowMs += 31_000
        recorder.tickNow()
        assertEquals(2, sent.size)
        assertEquals(
            listOf("vigil could not send, will retry: unavailable: ingest is behind"),
            errLines(),
        )
        answer = storedAtOne
        nowMs += 61_000
        recorder.tickNow()
        info("op=nav to=home")
        answer = Sent.Later("deadline_exceeded: ")
        recorder.tickNow()
        assertEquals(
            listOf(
                "vigil could not send, will retry: unavailable: ingest is behind",
                "vigil could not send, will retry: deadline_exceeded: ",
            ),
            errLines(),
        )
    }

    /**
     * The install id that cannot be kept does not fail the app: it lasts for the launch, the
     * recorder says once that it stopped, and the app's calls still return.
     */
    @Test
    fun anInstallIdThatCannotBeKeptStopsTheRecorderWithOneLine() {
        val file = Files.createTempFile("vigil", "not-a-directory").toFile()
        val executor = Executors.newSingleThreadScheduledExecutor()
        executors += executor
        val launch = { id: String, _: Sampling -> launchOf("219", installID = id) }
        val broken =
            Vigil.open(
                file,
                launch,
                senderOf { error("sent") },
                { nowMs },
                { nowMs },
                executor,
                PID,
            )
        UUID.fromString(broken.installId)
        broken.log(Severity.INFO, "op=nav to=login", null, null)
        broken.tickNow()
        assertEquals(1, errLines().size)
        assertTrue(
            errLines().single(),
            errLines().single().startsWith("vigil stopped recording: java.io."),
        )
    }

    @Test
    fun the500thLineSealsABatchWithoutWaitingForTheTick() {
        recorder.start()
        repeat(502) { info("line $it") }
        recorder.tickNow()
        assertEquals(listOf(500, 2), lineBatches().map { it.logs.size })
        assertEquals((0 until 502).map { "line $it" }, sent.flatMap { it.messages() })
    }

    /** A batch stays far under the limit however long the app's lines are. */
    @Test
    fun aLongLineIsCutAndAMegabyteOfLinesSealsABatch() {
        recorder.start()
        repeat(20) { info("a".repeat(100_000)) }
        recorder.tickNow()
        val batches = lineBatches()
        assertEquals(
            "each line cut to 65536 characters, a batch sealed once past 1 MiB",
            listOf(16, 4),
            batches.map { it.logs.size },
        )
        assertEquals(setOf(65_536), batches.flatMap { it.messages() }.map { it.length }.toSet())
    }

    /**
     * Every launch seals its first batch as its start, whatever else it does, which the server
     * counts its session by; no later batch of it is one.
     */
    @Test
    fun aLaunchsFirstBatchIsItsStart() {
        recorder.start()
        info("op=app action=start")
        recorder.tickNow()
        nowMs += 60_000
        val next = launch("220")
        next.start()
        next.tickNow()
        assertEquals(
            listOf(
                Triple("219", true, emptyList()),
                Triple(
                    "219",
                    false,
                    listOf(
                        lineOf("op=app action=start", atMs = 1_000_000L),
                    ),
                ),
                Triple("220", true, emptyList()),
            ),
            sent.map { Triple(it.launch.version, it.launchStart, it.logs) },
        )
    }

    /**
     * A process killed mid-write leaves a partial line: the next launch sends the whole lines under
     * the release that wrote them, and says in a line of its own how many it could not read.
     */
    @Test
    fun aKilledLaunchsLinesAreSentUnderItsReleaseAndTheNextSaysTheTailWasCut() {
        recorder.start()
        info("op=nav to=login")
        recorder.drain(5_000)
        File(dir, "current.lines").appendBytes("{\"at".toByteArray())

        val next = launch("220")
        next.start()
        next.tickNow()
        assertEquals(
            listOf(
                "219" to listOf("op=nav to=login"),
                "220" to listOf("vigil.queue status=unreadable dropped_lines=1"),
            ),
            lineBatches().map { it.launch.version to it.messages() },
        )
        assertEquals(LogSeverity.warn, lineBatches()[1].logs.single().severity)
    }

    /**
     * A batch file of [bytes], sealed at [atMs] with [lines] lines, as an earlier launch left it.
     */
    private fun plantBatch(atMs: Long, lines: Int, bytes: Int, letter: Char) {
        val body =
            OneRPCJson.encodeToString(
                serializer<SendRecords.Input>(),
                batchOf(launchOf("218"), UUID.randomUUID().toString(), logs = listOf(lineOf(""))),
            )
        val padded =
            body.replace(
                """"message":""""",
                """"message":"""" + "$letter".repeat(bytes - body.length) + "\"",
            )
        File(dir, "%013d-0001-%d-0-0-%s.batch".format(Locale.ROOT, atMs, lines, UUID.randomUUID()))
            .writeText(padded)
    }

    /**
     * Past 5 MiB of batches vigil cannot take now the oldest is deleted, and a line says how many
     * lines went with it: 2.75 MiB and 2 MiB fit, 0.75 MiB more does not.
     */
    @Test
    fun unsentBatchesPast5MiBDropTheOldestAndALineCountsItsLines() {
        val mib = 1 shl 20
        plantBatch(1, lines = 2, bytes = mib * 11 / 4, letter = 'a')
        plantBatch(2, lines = 1, bytes = 2 * mib, letter = 'c')
        plantBatch(3, lines = 1, bytes = mib * 3 / 4, letter = 'd')
        answer = Sent.Later("unavailable")
        recorder.start()
        recorder.tickNow()
        sent.clear()
        answer = storedAtOne
        nowMs += 30_000
        recorder.tickNow()
        // the line is sealed by the next tick
        recorder.tickNow()
        assertEquals(
            listOf(
                listOf("c"),
                listOf("d"),
                emptyList(),
                listOf(
                    "vigil.queue status=full dropped_lines=2 " +
                        "dropped_payloads=0 dropped_starts=0",
                ),
            ),
            sent.map { batch -> batch.messages().map { if (it.length > 100) it.take(1) else it } },
        )
    }

    /**
     * vigil refuses a body past its limit, so no batch past it is kept: one exactly at it is sent,
     * one a byte past it is deleted unsent, whatever fits beside it.
     */
    @Test
    fun theSDKsKeepNoBatchPastTheBodyLimit() {
        val limit = BATCH_LIMIT_BYTES.toInt()
        // the batch past the limit is the newer: deleting the oldest first would take both
        plantBatch(1, lines = 1, bytes = limit, letter = 'b')
        plantBatch(2, lines = 1, bytes = limit + 1, letter = 'a')
        val queue = LogQueue(dir, BATCH_LIMIT_BYTES)
        assertEquals(LogQueue.Dropped(lines = 1), queue.dropPastCap())
        assertEquals(listOf(BATCH_LIMIT_BYTES), queue.batches().map { it.length() })

        queue.batches().single().delete()
        // a batch of a start, an exit record and a line past the limit: the line counts each kind
        // in
        // the Swift SDK's words, an exit record a payload
        plantBatch(3, lines = 1, bytes = limit + 1, letter = 'c')
        val planted = File(dir, dir.names().single { it.endsWith(".batch") })
        planted.renameTo(File(dir, planted.name.replace("-1-0-0-", "-1-1-1-")))
        recorder.start()
        recorder.tickNow()
        recorder.tickNow()
        assertEquals(
            "the start, then the line that counts the batch past the limit, never sent",
            listOf(
                emptyList(),
                listOf(
                    "vigil.queue status=full dropped_lines=1 " +
                        "dropped_payloads=1 dropped_starts=1",
                ),
            ),
            sent.map { it.messages() },
        )
    }

    /**
     * A batch file that holds no batch this SDK reads (one without a field, an older SDK's) is
     * deleted unsent, said as a refused batch is, and the batches after it are sent.
     */
    @Test
    fun aBatchFileThatCannotBeReadIsDeletedAndSaysSo() {
        File(dir, "%013d-0001-1-0-0-%s.batch".format(Locale.ROOT, 1, UUID.randomUUID()))
            .writeText("""{"batchID":"$INSTALL"}""")
        recorder.start()
        recorder.tickNow()
        recorder.tickNow()
        assertEquals(
            listOf(
                emptyList(),
                listOf(
                    "vigil.send status=refused reason=the file holds no batch this SDK reads",
                ),
            ),
            sent.map { it.messages() },
        )
        assertEquals(emptyList<String>(), dir.names().filter { it.endsWith(".batch") })
    }

    /** While vigil takes them, every batch is sent, whatever they come to together. */
    @Test
    fun twoLargeExitRecordsAreBothSentWhileVigilTakesThem() {
        val trace = "A".repeat(MAX_TRACE_BYTES * 4 / 3)
        recorder.start()
        recorder.reportExits {
            listOf(
                exit(4800, 2_000).copy(traceBase64 = trace),
                exit(4801, 3_000).copy(traceBase64 = trace),
            )
        }
        recorder.tickNow()
        assertEquals(listOf(4800L, 4801L), exitBatches().map { it.exits.single().pid })
    }

    /** The largest record the SDK reads, every field at its bound, is a batch under the limit. */
    @Test
    fun theLargestExitRecordIsABatchUnderTheLimit() {
        val widest = "\u0001".repeat(128 * 1024)
        val record =
            exit(4800, 2_000)
                .copy(
                    description = "\u0001".repeat(1024),
                    processName = "\u0001".repeat(1024),
                    javaStackTrace = widest,
                    traceBase64 = "A".repeat((MAX_TRACE_BYTES + 2) / 3 * 4),
                )
        val launch = launchOf("v".repeat(256)).copy(deviceModel = "m".repeat(256))
        val body =
            OneRPCJson.encodeToString(
                serializer<SendRecords.Input>(),
                batchOf(launch, exits = listOf(record)),
            )
        assertTrue("${body.length} bytes", body.toByteArray().size <= BATCH_LIMIT_BYTES)
    }

    /**
     * An exception the platform throws on the recorder's thread (a header or a permission
     * HttpURLConnection refuses) stops the recorder for the launch with one line, as a disk failure
     * does, rather than silently ending its tick.
     */
    @Test
    fun aRuntimeExceptionStopsTheRecorderWithOneLine() {
        val executor = Executors.newSingleThreadScheduledExecutor()
        executors += executor
        val throwing =
            Recorder(
                dir,
                launchOf("219"),
                senderOf(ask = { throw SecurityException("no INTERNET") }) {
                    throw SecurityException("no INTERNET")
                },
                { nowMs },
                { nowMs },
                executor,
                PID,
                null,
                null,
            )
        throwing.start()
        throwing.tickNow()
        throwing.tickNow()
        assertEquals(
            listOf("vigil stopped recording: java.lang.SecurityException: no INTERNET"),
            errLines(),
        )
    }

    @Test
    fun startSchedulesTheTickEvery30Seconds() {
        class Scheduled(
            val command: Runnable,
            val initialDelay: Long,
            val delay: Long,
            val unit: TimeUnit,
        )
        val scheduled = mutableListOf<Scheduled>()
        val executor =
            object : ScheduledThreadPoolExecutor(1) {
                override fun scheduleWithFixedDelay(
                    command: Runnable,
                    initialDelay: Long,
                    delay: Long,
                    unit: TimeUnit,
                ): ScheduledFuture<*> {
                    scheduled += Scheduled(command, initialDelay, delay, unit)
                    return super.schedule({}, 0, TimeUnit.SECONDS)
                }
            }
        val scheduling = launch("219", executor)
        scheduling.start()
        scheduling.log(Severity.INFO, "op=app action=start", null, null)
        val tick = scheduled.single()
        assertEquals(listOf(30L, 30L), listOf(tick.initialDelay, tick.delay))
        assertEquals(TimeUnit.SECONDS, tick.unit)
        executor.submit(tick.command).get()
        assertEquals(
            "what is scheduled sends the lines",
            listOf(listOf("op=app action=start")),
            lineBatches().map { it.messages() },
        )
    }

    /** The recorder's thread may write a line long after the app logged it. */
    @Test
    fun aLinesTimeIsWhenTheAppLoggedIt() {
        recorder.start()
        val busy = CountDownLatch(1)
        executors.first().execute { busy.await() }
        info("op=nav to=login")
        nowMs += 5_000
        busy.countDown()
        recorder.tickNow()
        assertEquals(
            Instant.fromEpochMilliseconds(1_000_000L),
            lineBatches().single().logs.single().at,
        )
    }

    @Test
    fun drainWaitsUntilTheLinesLoggedSoFarAreOnTheDisk() {
        recorder.start()
        executors.first().execute { Thread.sleep(200) }
        info("vigil.crash thread=main")
        recorder.drain(10_000)
        assertTrue(
            "the line is on the disk when drain returns",
            File(dir, "current.lines").length() > 0,
        )
    }

    /** A crashing process is not held past the timeout by a recorder that is stuck. */
    @Test(timeout = 10_000)
    fun drainReturnsAtItsTimeoutWhenTheRecorderIsBusy() {
        recorder.start()
        val busy = CountDownLatch(1)
        executors.first().execute { busy.await() }
        info("vigil.crash thread=main")
        recorder.drain(50)
        assertEquals("the recorder was still busy when drain returned", 1L, busy.count)
        busy.countDown()
    }

    private fun exit(
        pid: Long,
        atMs: Long,
        release: PlantedRelease? = PlantedRelease("218", "218"),
    ): AndroidExit = exitOf(pid, atMs, 6, release, "ACJtYWluIg==")

    private fun exitBatches() = sent.filter { it.exits.isNotEmpty() }

    /**
     * Android returns its whole history at every launch, newest first: each record is sent once,
     * oldest first, a batch of its own under the launch that read it, whole.
     */
    @Test
    fun anExitRecordIsSentOnceInABatchOfItsOwnByTheLaunchThatReadIt() {
        recorder.start()
        recorder.reportExits { listOf(exit(4800, 2_000), exit(4711, 1_000, release = null)) }
        recorder.tickNow()
        assertEquals(
            listOf(listOf(exit(4711, 1_000, release = null)), listOf(exit(4800, 2_000))),
            exitBatches().map { it.exits },
        )
        assertEquals(listOf("219", "219"), exitBatches().map { it.launch.version })
        assertEquals(listOf(INSTALL, INSTALL), exitBatches().map { it.launch.installID })
        assertEquals(
            "each batch its own id",
            2,
            exitBatches().map { UUID.fromString(it.batchID) }.toSet().size,
        )

        val next = launch("220")
        next.start()
        next.reportExits {
            listOf(
                exit(4900, 3_000, release = PlantedRelease("219", "219")),
                exit(4800, 2_000),
                exit(4711, 1_000, release = null),
            )
        }
        next.tickNow()
        assertEquals(3, exitBatches().size)
        assertEquals(
            listOf(exit(4900, 3_000, release = PlantedRelease("219", "219"))),
            exitBatches()[2].exits,
        )
        assertEquals(
            "the batch is the reading launch's; the record keeps the dead process's release",
            "220",
            exitBatches()[2].launch.version,
        )
    }

    /**
     * What Android throws at the read must not leave the recorder's thread: it would end the app.
     */
    @Test
    fun exitRecordsAndroidRefusesToGiveAreOneLineAndTheLaunchStillRecords() {
        recorder.start()
        recorder.reportExits { throw SecurityException("no") }
        info("op=app action=start")
        recorder.tickNow()
        assertEquals(
            listOf(
                "vigil could not read Android's exit records: java.lang.SecurityException: no",
            ),
            errLines(),
        )
        assertEquals(listOf("op=app action=start"), lineBatches().single().messages())
    }

    /**
     * Android's record of a crashed process has no stack: the one kept at the crash rides in the
     * record of its pid that died after it, whatever reason Android gave, and in no older record of
     * the same pid. A kept stack waits for its record, for a day.
     */
    @Test
    fun aJavaStackJoinsTheExitRecordOfItsPid() {
        recorder.start()
        recorder.keepCrash(4711, IllegalStateException("cart was null"))
        recorder.keepCrash(4999, IllegalStateException("its record never came"))
        val killedWhileItsCrashDialogShowed = exitOf(4711, nowMs + 15_000, 9)
        val anotherProcessOfThatPidBefore = exitOf(4711, nowMs - 60_000, 6)
        val next = launch("220")
        next.start()
        next.reportExits { listOf(killedWhileItsCrashDialogShowed, anotherProcessOfThatPidBefore) }
        next.tickNow()
        val stacks = sent.flatMap { it.exits }.associate { it.reason to it.javaStackTrace }
        val kept = stacks[9L].orEmpty()
        assertTrue(
            kept,
            kept.startsWith(
                "java.lang.IllegalStateException: cart was null\n" + "\tat vigil.sdk.RecorderTest.",
            ),
        )
        assertEquals(
            "the older record of the same pid is another process's",
            null,
            stacks[6L],
        )
        assertEquals(
            "the stack its record took is gone; the one whose record has not come waits for it",
            listOf("crash-4999"),
            dir.names().filter { it.startsWith("crash-") },
        )

        // Android writes a record a moment after the process dies: the launch after this one reads
        // it
        val late = exitOf(4999, nowMs + 20_000, 4)
        val third = launch("220")
        third.start()
        third.reportExits {
            listOf(late, killedWhileItsCrashDialogShowed, anotherProcessOfThatPidBefore)
        }
        third.tickNow()
        val lateStack = exitBatches().last().exits.single().javaStackTrace.orEmpty()
        assertTrue(
            lateStack,
            lateStack.startsWith("java.lang.IllegalStateException: its record never came\n"),
        )

        // a stack no record took in a day is of a process Android kept no record of
        third.keepCrash(5000, IllegalStateException("no record"))
        nowMs += 24 * 60 * 60 * 1000L + 1
        val nextDay = launch("220")
        nextDay.start()
        nextDay.reportExits { emptyList() }
        nextDay.tickNow()
        assertEquals(emptyList<String>(), dir.names().filter { it.startsWith("crash-") })
    }

    /**
     * A crash's stack is kept by the crashing thread while the launch's own recorder thread may be
     * reading the kept stacks to forget the ones whose records came: a stack read half written was
     * taken for one that cannot be read, and deleted, and the crash's record then came with no
     * stack. A kept stack is never seen but whole.
     */
    @Test
    fun aKeptStackIsNeverReadHalfWritten() {
        val crash =
            IllegalStateException("cart was null").apply {
                stackTrace = Array(2_000) { StackTraceElement("a.B$it", "c", "B.kt", it) }
            }
        // a stack is renamed into place whole, never written into its file: writing into this
        // read-only one would fail, and a reader could meet it half written
        val kept = File(dir, "crash-4711").apply { writeText("an older stack") }
        kept.setWritable(false)
        recorder.keepCrash(4711, crash)
        assertEquals("$nowMs\n${crash.stackTraceToString()}", kept.readText())

        // and the recorder thread leaves the file a stack is being written to
        val beingWritten = File(dir, "crash-5000.tmp").apply { writeText("") }
        recorder.start()
        recorder.reportExits { emptyList() }
        recorder.tickNow()
        assertTrue("a stack being written is left to its writer", beingWritten.exists())
    }

    private companion object {
        const val INSTALL = "2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b"
        const val PID = 4242L
    }
}
