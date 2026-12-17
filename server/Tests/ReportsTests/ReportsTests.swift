import Budget
import Domain
import Foundation
import Testing
import VigilWire

@testable import Reports

let testdata = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata")

func fixture(_ path: String) throws -> Data {
  try Data(contentsOf: testdata.appending(path: path))
}

func exit(
  reason: Int32, status: Int32 = 0, importance: Int32 = 100, trace: Data? = nil,
  javaStackTrace: String? = nil
) -> AndroidExit {
  AndroidExit(
    releaseVersion: "1.4.0", releaseBuild: "212", reason: reason, status: status,
    importance: importance, pssKB: 0, rssKB: 0, atMilliseconds: 1_765_400_000_000,
    description: nil, processName: "app.vigil.e2e", pid: 4242, trace: trace,
    javaStackTrace: javaStackTrace)
}

/// `Reports.read` within the budget of the body's size, as the worker reads it.
func readReport(_ kind: ReportKind, body: Data) throws(Unresolved) -> SentReport {
  var budget = WorkBudget(reading: body.count)
  return try Reports.read(kind, body: body, budget: &budget)
}

func body(_ exit: AndroidExit) throws -> Data {
  try OneRPCWire.encoder.encode(exit)
}

func java(_ className: String, _ method: String, _ file: String?, _ line: Int?) -> SentFrame {
  .java(SentJavaFrame(className: className, method: method, file: file, line: line))
}

let stack = """
  java.lang.IllegalStateException: cart is empty
  \tat a.b.c.b(r8-map-id-5cb7:12)
  \tat app.shop.Main.onCreate(Main.kt:8)
  \tat android.app.Activity.performCreate(Native Method)
  \tSuppressed: java.io.IOException: closed
  \t\tat a.b.d.a(r8-map-id-5cb7:3)
  Caused by: a.b.e: no row
  second line
  \tat a.b.f.a(Unknown Source:4)
  \t... 2 more

  """

@Test func aKeptJavaStackIsACrashWhateverTheReason() throws {
  let read = try readReport(
    .androidExit, body: body(exit(reason: 9, importance: 400, javaStackTrace: stack)))
  #expect(read.outcome == .crash)
  #expect(
    read.exceptions == [
      SentException(
        type: "java.lang.IllegalStateException", message: "cart is empty",
        frames: [
          java("a.b.c", "b", "r8-map-id-5cb7", 12),
          java("app.shop.Main", "onCreate", "Main.kt", 8),
          java("android.app.Activity", "performCreate", nil, nil),
        ]),
      SentException(
        type: "a.b.e", message: "no row\nsecond line",
        frames: [
          java("a.b.f", "a", nil, 4), java("app.shop.Main", "onCreate", "Main.kt", 8),
          java("android.app.Activity", "performCreate", nil, nil),
        ]),
    ])
  let crlf = try readReport(
    .androidExit,
    body: body(exit(reason: 4, javaStackTrace: stack.replacingOccurrences(of: "\n", with: "\r\n"))))
  #expect(crlf.exceptions.map(\.frames.count) == [3, 3])
}

@Test func aStackIsReadUpToItsBounds() throws {
  var budget = WorkBudget(reading: 1 << 20)
  let repeated =
    "java.lang.Error: x\n\tat a.B.c(B.kt:1)\nCaused by: java.lang.Error: y\n"
    + String(repeating: "\t... 1 more\n", count: 3)
  #expect(try readStackTrace(repeated, budget: &budget).map(\.frames.count) == [1, 1])
  let deep =
    "java.lang.Error: x\n"
    + String(repeating: "\tat a.B.c(B.kt:1)\n", count: maxFramesPerException + 5)
  #expect(try readStackTrace(deep, budget: &budget).map(\.frames.count) == [maxFramesPerException])
  let long =
    "java.lang.Error: x\n"
    + String(repeating: "Caused by: java.lang.Error: y\n", count: maxCauses + 5)
  #expect(try readStackTrace(long, budget: &budget).count == maxCauses + 1)
  let dump =
    "\"main\" prio=5\n"
    + String(repeating: "  at a.B.c(B.kt:1)\n", count: maxFramesPerException + 5)
  #expect(try readANR(dump, budget: &budget)?.frames.count == maxFramesPerException)
}

@Test func anANRIsItsDumpsMainThread() throws {
  let read = try readReport(
    .androidExit, body: body(exit(reason: 10, trace: try fixture("android/anr.txt"))))
  #expect(read.outcome == .hang)
  let anr = try #require(read.exceptions.first)
  #expect(anr.type == "ANR")
  #expect(anr.message?.hasPrefix("Input dispatching timed out") == true)
  #expect(
    Array(anr.frames.prefix(4)) == [
      java("java.lang.Thread", "sleep", nil, nil),
      java("java.lang.Thread", "sleep", "Thread.java", 450),
      java("java.lang.Thread", "sleep", "Thread.java", 355),
      java(
        "f40", "run", "r8-map-id-5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5",
        25),
    ])
}

@Test func aNativeCrashIsItsTombstonesCrashingThread() throws {
  let read = try readReport(
    .androidExit, body: body(exit(reason: 5, trace: try fixture("android/tombstone.pb"))))
  #expect(read.outcome == .crash)
  let crash = try #require(read.exceptions.first)
  #expect(crash.type == "SIGSEGV")
  #expect(crash.message == "SEGV_MAPERR")
  #expect(
    crash.frames.first
      == .native(
        SentNativeFrame(
          binary:
            "/data/app/~~qqb-6og7rRr9WjN_xim7RQ==/app.crashcart.e2e-eIQzAcdG0cIpgk_L1b-lbw==/base.apk!libcrasher.so",
          debugID: DebugID(kind: .elf, id: "ebd996d6f8168c0919d9d8c41867b9bf28f72a65"),
          offset: 0x66a, isReturnAddress: false, function: nil)))
  let lost = try readReport(.androidExit, body: body(exit(reason: 5)))
  #expect(lost.outcome == .crash)
  #expect(lost.exceptions == [SentException(type: "REASON_CRASH_NATIVE", message: nil, frames: [])])
  #expect(lost.unreadTrace == .noTombstone)
  let cut = try readReport(
    .androidExit, body: body(exit(reason: 5, trace: try fixture("android/tombstone.pb").prefix(40)))
  )
  #expect(cut.exceptions == lost.exceptions)
  #expect(cut.unreadTrace == .notATombstone)
}

/// A native crash's trace that is no tombstone is not stored, as it may hold the process's logs and memory, which a
/// kept tombstone leaves out: the kept record says why, and reads as the trace it came with did.
@Test func aNativeCrashsTraceThatIsNoTombstoneIsLeftOutAndSaysWhy() throws {
  let cut = exit(reason: 5, trace: try fixture("android/tombstone.pb").prefix(40))
  var budget = WorkBudget(reading: 40)
  let keptCut = kept(cut, budget: &budget)
  #expect(keptCut.trace == nil)
  #expect(keptCut.traceLeftOut == .notATombstone)
  #expect(try readReport(.androidExit, body: body(keptCut)).unreadTrace == .notATombstone)
  let dump = exit(reason: 6, trace: Data("----- pid 4243 at 2026-01-01 -----\n".utf8))
  #expect(kept(dump, budget: &budget) == dump)
}

@Test func aKillIsACrashedSessionOnlyWhenTheUserCouldSeeIt() throws {
  let cases: [(AndroidExit, Outcome)] = [
    (exit(reason: 3, importance: 100), .visibleKill),
    (exit(reason: 3, importance: 400), .other),
    (exit(reason: 17, importance: 200), .visibleKill),
    (exit(reason: 2, status: 9, importance: 100), .visibleKill),
    (exit(reason: 2, status: 15, importance: 100), .other),
    (exit(reason: 10, importance: 100), .other),
    (exit(reason: 4), .crash),
    (exit(reason: 6), .hang),
  ]
  for (exit, outcome) in cases {
    #expect(try readReport(.androidExit, body: body(exit)).outcome == outcome, "\(exit.reason)")
  }
}

@Test func aDiagnosticIsItsAttributedThread() throws {
  let read = try readReport(.metricKitDiagnostic, body: fixture("ios/crash-diagnostic.json"))
  #expect(read.outcome == .crash)
  let crash = try #require(read.exceptions.first)
  #expect(crash.type == "EXC_BAD_ACCESS")
  #expect(crash.message == "SIGSEGV")
  #expect(crash.frames.count == 17)
  #expect(
    crash.frames.first
      == .native(
        SentNativeFrame(
          binary: "MXProbe",
          debugID: DebugID(kind: .machO, id: "3aa44474-dc71-3f3c-aded-94c8db9fbbbb"),
          offset: 17_996, isReturnAddress: false, function: nil)))
  #expect(
    crash.frames.dropFirst().allSatisfy {
      if case .native(let frame) = $0 { frame.isReturnAddress } else { false }
    })
}

@Test func aBodyThatIsNoExitRecordIsUnresolved() {
  #expect(throws: Unresolved.notAnExitRecord) {
    try readReport(.androidExit, body: Data(#"{"type":"log"}"#.utf8))
  }
}

@Test func aPayloadThatIsNoneIsUnresolved() throws {
  #expect(throws: Unresolved.notAMetricKitPayload) {
    try readReport(.metricKitDiagnostic, body: Data("[1]".utf8))
  }
  #expect(try readReport(.metricKitDiagnostic, body: Data("{}".utf8)).outcome == .other)
}

/// A crash diagnostic whose attributed thread is `depth` frames, each the one before's only subFrame.
func payload(depth: Int) -> Data {
  let open = #"{"binaryName":"App","offsetIntoBinaryTextSegment":1,"subFrames":["#
  let frames =
    String(repeating: open, count: depth - 1)
    + #"{"binaryName":"App","offsetIntoBinaryTextSegment":1}"#
    + String(repeating: "]}", count: depth - 1)
  return Data(
    (#"{"crashDiagnostics":[{"callStackTree":{"callStacks":[{"threadAttributed":true,"callStackRootFrames":["#
      + frames + "]}]}}]}").utf8)
}

/// JSONDecoder refuses JSON nested past 512 levels; the thread's first frame is 8 down and each further one 2.
@Test func aPayloadNestedPastTheDecodersDepthIsRefused() async throws {
  let deepest = (512 - 8) / 2 + 1
  let read = try await Task.detached {
    try readReport(.metricKitDiagnostic, body: payload(depth: deepest))
  }.value
  #expect(read.exceptions.first?.frames.count == deepest)
  for depth in [deepest + 1, 100_000] {
    await #expect(throws: Unresolved.notAMetricKitPayload) {
      try await Task.detached {
        try readReport(.metricKitDiagnostic, body: payload(depth: depth))
      }
      .value
    }
  }
}

@Test func aBodyCostingMoreThanItsBudgetIsUnresolved() throws {
  let sent = try body(exit(reason: 4, javaStackTrace: stack))
  var budget = WorkBudget(bytes: 0, steps: 3)
  #expect(throws: Unresolved.tooMuchWork) {
    try Reports.read(.androidExit, body: sent, budget: &budget)
  }
}

/// A loop that opens with a draw ends whatever its count comes to: a count of 0 draws a step too.
@Test func aDrawOfNoStepsStillDrawsOne() throws {
  var budget = WorkBudget(bytes: 0, steps: 2)
  let none = 0
  try budget.step(none)
  try budget.step(0 * 1)
  #expect(budget.stepsSpent == 2)
  #expect(throws: TooMuchWork(resource: .steps, limit: 2)) { try budget.step(none) }
  var counted = WorkBudget(bytes: 0, steps: 9)
  try counted.step(7)
  #expect(counted.stepsSpent == 7)
}

@Test func aLoggedErrorIsOneExceptionOfItsSeverityWhoseFramesAreItsSite() throws {
  let swift = LoggedError(
    atMilliseconds: 1, severity: .fatal, message: "no profile", count: 1,
    site: .swift(SourceFrame(fileID: "Shop/Profile.swift", function: "load()", line: 9)))
  let read = try readReport(.loggedError, body: try JSONEncoder().encode(swift))
  #expect(read.outcome == .loggedError)
  #expect(read.exceptions.map(\.type) == ["fatal"])
  #expect(read.exceptions.map(\.message) == ["no profile"])
  #expect(
    read.exceptions.flatMap(\.frames)
      == [.source(SourceFrame(fileID: "Shop/Profile.swift", function: "load()", line: 9))])
  let jvm = LoggedError(
    atMilliseconds: 1, severity: .error, message: "x", count: 1,
    site: .jvm(
      (0..<12).map { (index: Int) in
        LoggedError.JVMFrame(
          className: "a.b", method: "m\(index)", file: "r8-map-id-d4", line: index)
      }))
  let frames = try readReport(.loggedError, body: try JSONEncoder().encode(jvm)).exceptions
    .flatMap(\.frames)
  #expect(frames.count == 8)
  #expect(
    frames.first
      == .java(SentJavaFrame(className: "a.b", method: "m0", file: "r8-map-id-d4", line: 0)))
  #expect(throws: Unresolved.notALoggedError) {
    try readReport(.loggedError, body: Data("{}".utf8))
  }
}
