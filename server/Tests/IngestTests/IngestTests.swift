import CrashcartWire
import Domain
import Foundation
import Ingest
import Reports
import Testing

@testable import Tombstone

func at(_ milliseconds: Int64) -> Date {
  Date(timeIntervalSince1970: Double(milliseconds) / 1000)
}

/// An iOS launch's first batch: a line and a MetricKit payload.
func iosBatch() -> API.SendBatch.Input {
  API.SendBatch.Input(
    batchID: "0B6F3A5E-6C1D-4E5F-9A7B-2C3D4E5F6A7B",
    launch: API.Launch(
      installID: "5d1c9e0a-3b2f-4c8d-9e7a-1f2b3c4d5e6f", version: "1.4.0", build: "212",
      environment: .production, osVersion: "18.2", deviceModel: "iPhone17,3", platform: .ios,
      iosExecutableUUID: "1C7F4B6F-7D2E-4F60-8B8C-3D4E5F6A7B8C",
      iosAppBinaries: ["Shop", "Shop Kit"]),
    launchStart: true,
    logs: [API.Log(at: at(1_765_400_000_123), severity: .warn, message: "a line")],
    androidExits: [],
    metricKitDiagnostics: [
      API.MetricKitDiagnostic(
        payloadJSON: #"{"crashDiagnostics":[],"timeStampBegin":"2026-12-10 21:59:00"}"#)
    ])
}

/// A debug Android launch's first batch: a line, a crash with its planted release and Java stack, and an ANR.
func androidBatch() -> API.SendBatch.Input {
  API.SendBatch.Input(
    batchID: "9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d",
    launch: API.Launch(
      installID: "2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b", version: "1.4.0", build: "212",
      environment: .debug, osVersion: "14", deviceModel: "Pixel 8", platform: .android,
      iosAppBinaries: [],
      androidR8MapID: "d479b6fe91574ba3eb5b70275e974d8639661a59bdf110192b2292039bfa5c50"),
    launchStart: true,
    logs: [API.Log(at: at(1_765_400_000_001), severity: .fatal, message: "checkout failed")],
    androidExits: [
      API.AndroidExit(
        releaseVersion: "1.3.9", releaseBuild: "211", reason: 4, status: 0, importance: 100,
        pssKB: 1024, rssKB: 2048, at: at(1_765_399_990_000), description: "crash",
        processName: "com.example.shop", pid: 4242, traceBase64: "AAEC/w==",
        javaStackTrace: "java.lang.IllegalStateException: x\n\tat a.b(C.kt:1)"),
      API.AndroidExit(
        reason: 6, status: 0, importance: 400, pssKB: 0, rssKB: 0, at: at(1_765_399_990_500),
        processName: "com.example.shop", pid: 4243),
    ],
    metricKitDiagnostics: [])
}

@Test func anIOSBatchPlansItsSessionLineAndDiagnosticWithItsIdsLowercase() throws {
  let planned = try plan(iosBatch())
  #expect(planned.batchID == "0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b")
  #expect(planned.installID == "5d1c9e0a-3b2f-4c8d-9e7a-1f2b3c4d5e6f")
  #expect(planned.release == ReleaseName(version: "1.4.0", build: "212"))
  #expect(planned.counts)
  #expect(planned.startsSession)
  #expect(planned.debugIDs == [DebugID(kind: .machO, id: "1c7f4b6f-7d2e-4f60-8b8c-3d4e5f6a7b8c")])
  #expect(planned.launch.appBinaries == ["Shop", "Shop Kit"])
  #expect(
    planned.lines == [Line(atMilliseconds: 1_765_400_000_123, severity: .warn, message: "a line")])
  #expect(planned.reports.map(\.kind) == [.metricKitDiagnostic])
  #expect(planned.reports.map(\.release) == [planned.release])
  #expect(planned.unreadable == 0)
}

@Test func anExitRecordIsOfItsPlantedReleaseAndKeyedByInstallPidAndTime() throws {
  let planned = try plan(androidBatch())
  #expect(planned.counts == false)
  #expect(
    planned.debugIDs == [
      DebugID(
        kind: .r8Mapping, id: "d479b6fe91574ba3eb5b70275e974d8639661a59bdf110192b2292039bfa5c50")
    ])
  #expect(planned.reports.map(\.kind) == [.androidExit, .androidExit])
  #expect(
    planned.reports.map(\.release) == [
      ReleaseName(version: "1.3.9", build: "211"), ReleaseName(version: "1.4.0", build: "212"),
    ])
  #expect(
    planned.reports.map(\.dedupeKey) == [
      "exit:2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b:4242:1765399990000",
      "exit:2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b:4243:1765399990500",
    ])
  let stored = try JSONDecoder().decode(AndroidExit.self, from: planned.reports[0].body)
  #expect(stored.trace == Data([0, 1, 2, 255]))
  #expect(stored.javaStackTrace == "java.lang.IllegalStateException: x\n\tat a.b(C.kt:1)")
}

@Test func aBuildR8DidNotProcessNamesNoMapID() throws {
  var batch = androidBatch()
  batch.launch.androidR8MapID = nil
  #expect(try plan(batch).debugIDs == [])
}

/// A native crash's tombstone is stored without the process's logcat tail, which debuggerd writes into it and crashcart
/// does not keep; an ANR's text dump is stored as it came.
@Test func aNativeCrashsTombstoneIsStoredWithoutTheProcesssLogs() throws {
  var batch = androidBatch()
  var log = LogMessage()
  log.message = "user 42 signed in with password hunter2"
  var buffer = LogBuffer()
  buffer.name = "main"
  buffer.logs = [log]
  var tombstone = Tombstone()
  tombstone.logBuffers = [buffer]
  let dump = Data("----- pid 4243 at 2026-01-01 -----\n".utf8)
  batch.androidExits[0].reason = 5
  batch.androidExits[0].traceBase64 =
    Data(try tombstone.serializedBytes() as [UInt8]).base64EncodedString()
  batch.androidExits[1].traceBase64 = dump.base64EncodedString()
  let stored = try plan(batch).reports.map {
    try JSONDecoder().decode(AndroidExit.self, from: $0.body).trace
  }
  let keptTrace = try #require(stored.first ?? nil, "the native crash's stored trace")
  #expect(try Tombstone(serializedBytes: keptTrace).logBuffers.isEmpty)
  #expect(stored.last == dump)
}

@Test func aDiagnosticIsOfTheReleaseItsPayloadNames() throws {
  var batch = iosBatch()
  let payload =
    #"{"crashDiagnostics":[{"diagnosticMetaData":{"appVersion":"1.3.9","appBuildVersion":"200"}}]}"#
  batch.metricKitDiagnostics = [API.MetricKitDiagnostic(payloadJSON: payload)]
  let report = try #require(try plan(batch).reports.first)
  #expect(report.release == ReleaseName(version: "1.3.9", build: "200"))
  #expect(report.body == Data(payload.utf8))
  #expect(report.dedupeKey.count == "diagnostic:".count + 64)
}

@Test func onlyAProductionLaunchsFirstBatchCountsItsSession() throws {
  var batch = iosBatch()
  batch.launch.environment = .testflight
  #expect(try plan(batch).counts == false)
  #expect(try plan(batch).startsSession == false)
  batch.launch.environment = API.Environment(rawValue: "a word a later SDK sends")
  #expect(try plan(batch).counts == false)
  batch.launch.environment = .production
  batch.launchStart = false
  #expect(try plan(batch).startsSession == false)
}

/// An installed app sends these words for good: a case renamed in sdk/api keeps its word as its raw value, or the
/// batches of every build before it count nothing, lose their lines or are refused.
@Test func theWordsInstalledAppsSendStayAsTheyAre() throws {
  let environments: [API.Environment] = [.debug, .testflight, .production]
  #expect(environments.map(\.rawValue) == ["debug", "testflight", "production"])
  let platforms: [API.Platform] = [.ios, .android]
  #expect(platforms.map(\.rawValue) == ["ios", "android"])
  let severities: [API.LogSeverity] = [.info, .warn, .error, .fatal]
  #expect(severities.map(\.rawValue) == ["info", "warn", "error", "fatal"])
  var batch = iosBatch()
  batch.logs = severities.map { API.Log(at: at(1), severity: $0, message: "x") }
  #expect(try plan(batch).lines.map(\.severity) == [.info, .warn, .error, .fatal])
}

/// The keys every installed app's batch has, no more. This fails when sdk/api gains a field that is no `T?`: installed
/// apps do not send it, so each of their batches would be answered 400 and deleted. Write the field `T?`; never add its
/// key here.
@Test func aBatchOfTheKeysInstalledAppsSendIsStillTaken() throws {
  let sent = #"""
    {"batchID":"0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b",
     "launch":{"installID":"2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b","version":"1.4.0","build":"212",
       "environment":"production","osVersion":"14","deviceModel":"Pixel 8","platform":"android","iosAppBinaries":[]},
     "launchStart":true,
     "logs":[{"at":1765400000001,"severity":"info","message":"a line"}],
     "androidExits":[{"reason":6,"status":0,"importance":400,"pssKB":0,"rssKB":0,"at":1765399990500,
       "processName":"com.example.shop","pid":4243}],
     "metricKitDiagnostics":[{"payloadJSON":"{\"crashDiagnostics\":[]}"}]}
    """#
  let planned = try plan(JSONDecoder().decode(API.SendBatch.Input.self, from: Data(sent.utf8)))
  #expect(planned.lines.count == 1)
  #expect(planned.reports.count == 2)
}

/// A severity added to sdk/api alone compiles, and its lines would be dropped as unreadable: Domain's Severity takes
/// it too.
@Test func aLineOfEverySeverityTheAPINamesIsKept() throws {
  var batch = iosBatch()
  batch.logs = API.LogSeverity.known.map {
    API.Log(at: at(1), severity: $0, message: $0.rawValue)
  }
  let planned = try plan(batch)
  #expect(planned.lines.map(\.message) == API.LogSeverity.known.map(\.rawValue))
  #expect(planned.unreadable == 0)
}

@Test func linesAreInTimeOrderAndOnesOfAnUnknownSeverityCounted() throws {
  var batch = iosBatch()
  batch.logs = [
    API.Log(at: at(3), severity: .info, message: "c"),
    API.Log(at: at(2), severity: API.LogSeverity(rawValue: "trace"), message: "b"),
    API.Log(at: at(1), severity: .info, message: "a"),
    API.Log(at: at(3), severity: .error, message: "d"),
  ]
  let planned = try plan(batch)
  #expect(planned.lines.map(\.message) == ["a", "c", "d"])
  #expect(planned.lineTimes == Timestamp(rawValue: 1_000)...Timestamp(rawValue: 3_000))
  #expect(planned.unreadable == 1)
}

@Test func aTimeLeftOutOrPastInt64MicrosecondsIsRefused() throws {
  var batch = iosBatch()
  // near the last millisecond Int64 microseconds hold (9_223_372_036_854_775), and under 2^53, where a Date's Double
  // still holds each millisecond
  let late: Int64 = 9_000_000_000_000_000
  batch.logs = [API.Log(at: at(late), severity: .info, message: "a")]
  #expect(try plan(batch).lineTimes?.upperBound == Timestamp(rawValue: late * 1_000))
  let past = Int64.max / 1_000 + 1_000
  batch.logs.append(API.Log(at: at(past), severity: .info, message: "b"))
  #expect(throws: IngestRefusal.timeOutOfRange(parameter: "logs[1].at", date: at(past))) {
    try plan(batch)
  }
  batch.logs[1].at = Date(timeIntervalSince1970: 1e300)
  #expect(throws: IngestRefusal.timeOutOfRange(parameter: "logs[1].at", date: batch.logs[1].at!)) {
    try plan(batch)
  }
  var android = androidBatch()
  android.androidExits[1].at = nil
  #expect(throws: IngestRefusal.noTime(parameter: "androidExits[1].at")) { try plan(android) }
}

@Test func aLaunchOfNoPlatformOrIdsThatAreNoUUIDsIsRefused() {
  var batch = iosBatch()
  batch.launch.platform = API.Platform(rawValue: "windows")
  #expect(throws: IngestRefusal.unknownPlatform("windows")) { try plan(batch) }
  batch = iosBatch()
  batch.launch.iosExecutableUUID = nil
  #expect(throws: IngestRefusal.notAUUID(parameter: "launch.iosExecutableUUID", value: "")) {
    try plan(batch)
  }
  batch = iosBatch()
  batch.batchID = "batch-1"
  #expect(throws: IngestRefusal.notAUUID(parameter: "batchID", value: "batch-1")) {
    try plan(batch)
  }
  batch = iosBatch()
  batch.launch.installID = ""
  #expect(throws: IngestRefusal.notAUUID(parameter: "launch.installID", value: "")) {
    try plan(batch)
  }
}

@Test func aBatchOfNoReleaseIsRefused() {
  for parameter in ["launch.version", "launch.build"] {
    var batch = androidBatch()
    if parameter == "launch.version" {
      batch.launch.version = ""
    } else {
      batch.launch.build = ""
    }
    #expect(throws: IngestRefusal.empty(parameter: parameter)) { try plan(batch) }
  }
}

@Test func anExitRecordsTraceThatIsNoBase64AndNumbersPast32BitsAreRefused() {
  var batch = androidBatch()
  batch.androidExits[1].traceBase64 = "not base64!"
  #expect(throws: IngestRefusal.notBase64(parameter: "androidExits[1].traceBase64")) {
    try plan(batch)
  }
  batch = androidBatch()
  batch.androidExits[0].pid = Int(Int32.max) + 1
  #expect(
    throws: IngestRefusal.notInt32(parameter: "androidExits[0].pid", value: Int(Int32.max) + 1)
  ) {
    try plan(batch)
  }
  batch = androidBatch()
  batch.androidExits[0].reason = Int(Int32.min) - 1
  #expect(
    throws: IngestRefusal.notInt32(parameter: "androidExits[0].reason", value: Int(Int32.min) - 1)
  ) {
    try plan(batch)
  }
}

@Test func theWindowAdmitsItsLimitEachSecondAndNamesTheFirstRefusal() {
  var window = RateWindow(second: 10)
  let first = (0..<3).map { _ in window.admit(at: 10, limit: 2) }
  #expect(first == [.admitted, .admitted, .refusedFirst])
  #expect(window.admit(at: 10, limit: 2) == .refused)
  #expect(window.admit(at: 11, limit: 2) == .admitted)
}

@Test func refusalsAreSaidOnceASecondWithTheirCountSinceTheLastLine() {
  var tally = RefusalTally()
  #expect(tally.count(at: 10) == 1)
  #expect(tally.count(at: 10) == nil)
  #expect(tally.count(at: 10) == nil)
  // the two the line of second 10 did not say, and this one
  #expect(tally.count(at: 12) == 3)
  #expect(tally.count(at: 13) == 1)
}
