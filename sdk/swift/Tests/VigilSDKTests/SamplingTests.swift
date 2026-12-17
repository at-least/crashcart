import Foundation
import Testing
import VigilWire

@testable import VigilSDK

/// The install's id, whose fraction is 0.696 (sdk/testdata/sampling.json): sampled at the rate 1, not at 0.5.
private let install = "2e3f4a5b-6c7d-4e8f-9a0b-1c2d3e4f5a6b"

/// sdk/testdata/sampling.json, which Python wrote apart from both SDKs.
private struct Vectors: Decodable {
  struct Case: Decodable {
    struct Rated: Decodable {
      var rate: Double
      var sampled: Bool
      var text: String
    }

    var installID: String
    var fraction: Double
    var rates: [Rated]
  }

  struct RateText: Decodable {
    var rate: Double
    var text: String
  }

  var cases: [Case]
  var rateTexts: [RateText]

  static func read() throws -> Vectors {
    let file = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../testdata/sampling.json")
    return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: file))
  }
}

/// Launches of one install, each sampled by the settings the launches before it kept.
private final class Install: Sendable {
  let dir: URL
  let sender = FakeSender()
  let clock = Clock()
  let said = Said()

  init() throws {
    dir = try temporaryDirectory()
    try Data(install.utf8).write(to: dir.appending(path: "install_id"))
    clock.now = Date(timeIntervalSince1970: 1_765_400_000)
  }

  /// A launch of `version`, as `Vigil.start` opens it, started.
  func launch(_ version: String = "2.2") -> Recorder {
    let clock = clock
    let said = said
    return Vigil.open(
      dir: dir,
      launch: { id, sampling in
        var opened = VigilSDKTests.launch(version, install: id)
        opened.sampled = sampling.sampled
        opened.rate = sampling.rate
        opened.threshold = sampling.threshold
        return opened
      }, sender: sender, now: { clock.now }, elapsedMs: { milliseconds(clock.now) },
      say: { said.append($0) })
  }

  /// Leaves `recorder` as a kill does, once its queue wrote what it was given: no tick, no end of what runs. Its timer
  /// next fires 30 s on, past the test.
  func kill(_ recorder: Recorder) {
    recorder.settle()
  }

  /// Keeps settings as an answer to `version` at `answeredAt` would.
  func keep(
    rate: Double, version: String = "2.2", answeredAt: Date? = nil,
    threshold: API.LogSeverity = .error, budgets: [API.OperationBudget] = []
  ) throws {
    try KeptSettings.write(
      KeptSettings(
        settings: settings(rate: rate, threshold: threshold, budgets: budgets),
        answeredAtMs: milliseconds(answeredAt ?? clock.now), version: version, build: "227"),
      in: dir)
  }
}

/// Both SDKs sample an install alike: the vectors are Python's, apart from either SDK, and hold an id whose first
/// byte has its top bit set, which a signed read would sample at every rate, and each id at its own fraction, which a
/// `<=` would sample.
@Test func theTwoSDKsSampleTheSameInstalls() throws {
  let vectors = try Vectors.read()
  #expect(vectors.cases.count >= 8)
  for vector in vectors.cases {
    #expect(Sampling.fraction(of: vector.installID) == vector.fraction, "\(vector.installID)")
    for rated in vector.rates {
      #expect(
        Sampling.rateText(rated.rate) == rated.text,
        "\(vector.installID): the text of \(rated.rate)")
      #expect(
        Sampling.sampled(installID: vector.installID, rate: rated.rate) == rated.sampled,
        "\(vector.installID) at \(rated.rate)")
    }
  }
}

/// An operation's `tracestate` writes its launch's rate as both SDKs do: the shortest decimal that reads back as it,
/// in plain digits, where Swift's own text writes `1e-05`.
@Test func aRateIsWrittenInPlainDigitsInTheTracestate() throws {
  let texts = try Vectors.read().rateTexts
  #expect(texts.count >= 10)
  for rated in texts {
    #expect(Sampling.rateText(rated.rate) == rated.text, "the text of \(rated.rate)")
  }
  #expect(tracestate(rate: 0.0001) == "vigil=s:ios;r:0.0001")
}

/// An install vigil has not answered yet sends its problems alone, with the lines before each, and asks for its
/// settings, which the next launch samples by; no start, no line of itself.
@Test func anInstallWithNoSettingsYetSendsItsProblemsAlone() throws {
  let device = try Install()
  let first = device.launch()
  first.log(.info, "opened the cart", site: site)
  first.log(.error, "card declined", site: site)
  first.tickNow()
  #expect(device.sender.asked.map(\.version) == ["2.2"])
  let batches = device.sender.sent
  #expect(batches.map(\.launchStart) == [false], "one batch, no start")
  let problem = try #require(batches.first)
  #expect(problem.loggedErrors.map(\.message) == ["card declined"])
  #expect(problem.messages == ["opened the cart", "card declined"])
  #expect(problem.logs.map(\.contextOf) == [2, 2])
  #expect(problem.launch.sampled == false)
  #expect(problem.launch.rate == 1, "no settings: the rate 1")
  #expect(problem.launch.threshold == .error, "no settings: the threshold error")

  // vigil answered the rate 1: the next launch is sampled, and asks no more today
  let next = device.launch()
  next.log(.info, "opened the cart", site: site)
  next.tickNow()
  #expect(device.sender.asked.count == 1)
  let later = device.sender.sent.dropFirst()
  #expect(later.filter(\.launchStart).count == 1)
  #expect(later.map(\.launch.sampled) == [true, true])
  #expect(later.flatMap(\.messages) == ["opened the cart"])
  #expect(later.flatMap(\.logs).map(\.contextOf) == [nil])
}

/// An install outside the sample sends no line of itself and counts no session: each problem (a logged error, a
/// MetricKit payload) goes with the last 50 lines the device kept, this launch's and the ones' before.
@Test func anInstallNotSampledSendsItsProblemsWithTheirContextAlone() throws {
  let device = try Install()
  try device.keep(rate: 0.5)
  device.sender.answer = .stored(settings(rate: 0.5))
  let first = device.launch()
  for n in 1...60 {
    first.log(.info, "line \(n)", site: site)
  }
  first.tickNow()
  first.log(.error, "card declined", site: site)
  first.tickNow()
  first.log(.info, "after the error", site: site)
  first.tickNow()
  let problem = try #require(device.sender.sent.first)
  #expect(device.sender.sent.count == 1)
  #expect(problem.launch.sampled == false)
  #expect(problem.launch.rate == 0.5)
  #expect(problem.messages == (12...60).map { "line \($0)" } + ["card declined"])
  #expect(Set(problem.logs.map(\.contextOf)) == [50])
  guard case .loggedError = problem.records.last else {
    Issue.record("the report last: \(String(describing: problem.records.last))")
    return
  }

  // the next launch's MetricKit payload, of the launch that crashed, goes with the lines the device kept
  let next = device.launch()
  next.report(diagnostics: [Data(#"{"crashDiagnostics":[]}"#.utf8)])
  next.settle()
  let crash = try #require(device.sender.sent.last)
  #expect(crash.payloads == [#"{"crashDiagnostics":[]}"#])
  #expect(crash.messages.suffix(2) == ["card declined", "after the error"])
  #expect(crash.logs.count == 50)
  #expect(device.sender.sent.map(\.launchStart) == [false, false])
}

/// Every answer carries the settings, which the next launch samples by: a launch's sampling is fixed at its start. A
/// launch asks for them when none were answered in a day or the last answer was another release's.
@Test func theSettingsReachAnInstallInEveryAnswer() throws {
  let device = try Install()
  try device.keep(rate: 1)
  let first = device.launch()
  device.sender.answer = .stored(settings(rate: 0.5, threshold: .warn))
  device.sender.askAnswer = device.sender.answer
  first.log(.info, "sampled", site: site)
  first.tickNow()
  #expect(device.sender.sent.map(\.launch.sampled) == [true, true], "sampled to its end")
  #expect(device.sender.asked == [])

  // sampled out at 0.5, with the threshold warn: its warn is a logged error
  let second = device.launch()
  second.log(.warn, "slow", site: site)
  second.tickNow()
  #expect(device.sender.asked == [])
  #expect(device.sender.sent.last?.launch.threshold == .warn)
  #expect(device.sender.sent.last?.loggedErrors.map(\.message) == ["slow"])

  device.clock.now += KeptSettings.maxAge + 1
  device.launch().tickNow()
  #expect(device.sender.asked.count == 1)
  device.launch("2.3").tickNow()
  #expect(device.sender.asked.map(\.version) == ["2.2", "2.3"])
  #expect(device.sender.sent.filter(\.launchStart).count == 1, "the first launch's start alone")
}

/// A launch samples by no settings vigil may no longer hold: answered more than two days ago, or in the clock's
/// future, or kept in a file that cannot be read, they are none: the launch sends its problems alone, at no rate vigil
/// checks, and asks again.
@Test func settingsVigilMayNoLongerHoldAreNone() throws {
  let device = try Install()
  let twoDays = KeptSettings.rateHeldFor
  let kept: [() throws -> Void] = [
    { try device.keep(rate: 1, answeredAt: device.clock.now - twoDays - 0.001) },
    { try device.keep(rate: 1, answeredAt: device.clock.now + 60) },
    { try Data(#"{"settings":"#.utf8).write(to: device.dir.appending(path: "settings")) },
  ]
  for (index, keep) in kept.enumerated() {
    try keep()
    let recorder = device.launch()
    recorder.log(.warn, "slow", site: site)
    recorder.tickNow()
    #expect(device.sender.asked.count == index + 1, "launch \(index) asked")
    #expect(
      device.sender.sent.isEmpty, "launch \(index): no start, and a warn is no problem at error")
  }
  try device.keep(rate: 1, answeredAt: device.clock.now - twoDays)
  device.launch().tickNow()
  #expect(device.sender.sent.map(\.launchStart) == [true], "settings of two days are still held")
}

/// A launch asks before it sends; vigil out of reach holds the batches back with the call, and a refusal of the call,
/// said in a line, holds back none.
@Test func aSettingsCallGoesFirstAndARefusalHoldsNoBatchBack() throws {
  let device = try Install()
  // answered a day and a minute ago: due, and still held, so the launch is sampled
  try device.keep(rate: 1, answeredAt: device.clock.now - KeptSettings.maxAge - 60)
  device.sender.askAnswer = .later("offline")
  let first = device.launch()
  first.settle()
  #expect(device.sender.calls.count == 1)
  #expect(device.sender.sent.isEmpty)
  device.clock.now += 60 * 60
  device.sender.askAnswer = .refused("no such release")
  first.log(.info, "opened the app", site: site)
  first.tickNow()
  #expect(device.sender.asked.count == 2)
  #expect(device.sender.sent.count == 2, "the start and the line, after the call")
  first.tickNow()
  #expect(
    device.sender.sent.flatMap(\.messages) == [
      "opened the app", "vigil.settings status=refused reason=no such release",
    ])
  #expect(device.sender.asked.count == 2, "asked no more this launch")
  guard case .ask = device.sender.calls[1], case .send = device.sender.calls[2] else {
    Issue.record("the call goes before the batches: \(device.sender.calls)")
    return
  }
}

/// The ring keeps the lines a sampled launch sent too: a problem of the launch after, outside the sample, goes with
/// them.
@Test func theRingKeepsTheLinesASampledLaunchSent() throws {
  let device = try Install()
  try device.keep(rate: 1)
  device.sender.answer = .stored(settings(rate: 0.5))
  let sampled = device.launch()
  sampled.log(.info, "sampled line", site: site)
  sampled.tickNow()
  let outside = device.launch()
  outside.log(.error, "card declined", site: site)
  outside.tickNow()
  #expect(device.sender.sent.last?.messages == ["sampled line", "card declined"])
}

/// A new install id, made for one that could not be read, samples by no settings the install before it kept: it asks
/// vigil for its own, which tells vigil of the release it runs.
@Test func aNewInstallIDAsksForItsOwnSettings() throws {
  let device = try Install()
  try device.keep(rate: 1)
  try Data("not-a-uuid".utf8).write(to: device.dir.appending(path: "install_id"))
  device.sender.askAnswer = .later("offline")
  device.launch().tickNow()
  #expect(device.sender.asked.count == 1)
  #expect(device.sender.sent.filter(\.launchStart).isEmpty, "no start: unsampled")
  // no answer came: the launch after it, the new id read back, still takes none
  device.launch().tickNow()
  #expect(device.sender.asked.count == 2)
  #expect(device.sender.sent.filter(\.launchStart).isEmpty, "no start: unsampled")
}

/// Settings of the id before go whatever they are, a directory in their place too: the launch records, takes none of
/// them, asks for its own and keeps the answer.
@Test func theSettingsOfTheIDBeforeGoWhateverTheyAre() throws {
  let device = try Install()
  let kept = device.dir.appending(path: "settings")
  try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
  try Data("x".utf8).write(to: kept.appending(path: "held"))
  try Data("not-a-uuid".utf8).write(to: device.dir.appending(path: "install_id"))
  let recorder = device.launch()
  recorder.log(.error, "card declined", site: site)
  recorder.tickNow()
  #expect(device.sender.asked.count == 1)
  #expect(device.sender.sent.flatMap(\.loggedErrors).map(\.message) == ["card declined"])
  #expect(KeptSettings.read(in: device.dir)?.settings.rate == 1)
  #expect(device.said.lines == [])
}

/// A line at or above the launch's threshold is a logged error; a threshold word this SDK does not know is error, so
/// no info or warn line sends a report.
@Test func aLineAtOrAboveTheThresholdTakesItsSite() throws {
  for (threshold, logged) in [
    (API.LogSeverity.warn, ["warn", "error", "fatal"]), (.error, ["error", "fatal"]),
    (API.LogSeverity(rawValue: "loud"), ["error", "fatal"]),
  ] {
    let device = try Install()
    try device.keep(rate: 0.5, threshold: threshold)
    let recorder = device.launch()
    for (line, severity) in [Vigil.Severity.info, .warn, .error, .fatal].enumerated() {
      recorder.log(
        severity, severity.rawValue,
        site: API.SwiftSite(fileID: "Shop/Pay.swift", function: "pay()", line: line))
    }
    recorder.tickNow()
    #expect(
      device.sender.sent.flatMap(\.loggedErrors).map(\.message) == logged,
      "at the threshold \(threshold.rawValue)")
  }
}

/// A sampled install sends its launch, its lines and every operation, ok or failed, in the launch's batches; each
/// operation is one of a trace whose `traceparent` says sampled, with the rate vigil set in its `tracestate`.
@Test func aSampledInstallSendsItsLaunchLinesAndOperations() throws {
  let device = try Install()
  try device.keep(rate: 1)
  let recorder = device.launch()
  let pay = recorder.begin("checkout", attributes: ["cart": "3 items"])
  recorder.log(.info, "paying", attributes: ["method": "card"], site: site)
  device.clock.now += 0.04
  pay.end()
  let sync = recorder.begin("sync", attributes: [:])
  sync.end(.failed(reason: "offline"))
  sync.end()
  recorder.tickNow()
  let batches = device.sender.sent
  #expect(batches.map(\.launchStart) == [true, false])
  let operations = batches.flatMap(\.operations)
  #expect(operations.map(\.name) == ["checkout", "sync"])
  #expect(operations.map(\.outcome) == [.ok, .failed])
  #expect(operations.map(\.reason) == [nil, "offline"])
  #expect(operations.map(\.count) == [1, 1], "a second end records nothing")
  #expect(operations.first?.attributes == [API.Attribute(key: "cart", value: "3 items")])
  #expect(batches.last?.logs.first?.attributes == [API.Attribute(key: "method", value: "card")])
  let checkout = try #require(operations.first)
  #expect(pay.traceparent == "00-\(checkout.traceID)-\(checkout.spanID)-01")
  #expect(pay.tracestate == "vigil=s:ios;r:1")
  #expect(checkout.start == device.clock.now - 0.04)
  #expect(operations.map(\.durationMs) == [40, 0], "by the monotonic clock")
  #expect(operations.map(\.parentSpanID) == [nil, nil])
}

/// A line logged while an operation runs carries its trace and span: the operation begun last and not yet ended,
/// whatever thread logs it; `operations.running` holds the ones running alone.
@Test func anOperationsLinesAreInItsTrace() throws {
  let device = try Install()
  try device.keep(rate: 1)
  let recorder = device.launch()
  let running = device.dir.appending(path: "operations.running")
  recorder.log(.info, "before", site: site)
  let outer = recorder.begin("checkout", attributes: [:])
  recorder.log(.info, "in checkout", site: site)
  let inner = recorder.begin("pay", attributes: [:])
  let logged = DispatchSemaphore(value: 0)
  Thread {
    recorder.log(.info, "in pay, from another thread", site: site)
    logged.signal()
  }.start()
  logged.wait()
  inner.end()
  recorder.log(.info, "in checkout again", site: site)
  recorder.settle()
  let lines = String(decoding: try Data(contentsOf: running), as: UTF8.self).split(separator: "\n")
  #expect(lines.count == 1, "operations.running holds the ones running alone")
  outer.end()
  recorder.log(.info, "after", site: site)
  recorder.tickNow()
  #expect(!FileManager.default.fileExists(atPath: running.path))
  let operations = device.sender.sent.flatMap(\.operations)
  let spans = Dictionary(uniqueKeysWithValues: operations.map { ($0.name, $0.spanID) })
  let traces = Dictionary(uniqueKeysWithValues: operations.map { ($0.spanID, $0.traceID) })
  let logs = device.sender.sent.flatMap(\.logs)
  #expect(
    logs.map(\.message) == [
      "before", "in checkout", "in pay, from another thread", "in checkout again", "after",
    ])
  #expect(logs.map(\.spanID) == [nil, spans["checkout"], spans["pay"], spans["checkout"], nil])
  for line in logs {
    #expect(line.traceID == line.spanID.flatMap { traces[$0] }, "\(line.message)")
  }
}

/// An operation a killed launch never ended is a failure at the next start, under the launch that began it unless
/// that one was sampled at another rate than the running launch, its duration to the last line that launch wrote:
/// under a sampled launch as an operation, else as its problem, one a name with how many, with its context.
@Test func anOperationNotEndedIsAFailureAtTheNextStart() throws {
  let device = try Install()
  let first = device.launch()
  _ = first.begin("checkout", attributes: [:])
  _ = first.begin("checkout", attributes: [:])
  first.begin("sync", attributes: [:]).end()
  device.clock.now += 5
  first.log(.info, "still paying", site: site)
  device.kill(first)

  // the launch that began them was outside the sample: they go under it
  try device.keep(rate: 1)
  let second = device.launch()
  second.tickNow()
  let outside = try #require(device.sender.sent.first { !$0.operations.isEmpty })
  #expect(outside.launch.sampled == false)
  let notEnded = try #require(outside.operations.first)
  #expect(outside.operations.count == 1)
  #expect(notEnded.name == "checkout")
  #expect(notEnded.count == 2)
  #expect(notEnded.outcome == .failed)
  #expect(notEnded.reason == "not ended")
  #expect(notEnded.durationMs == 5_000)
  #expect(outside.messages == ["still paying"])

  // sampled at 1, as the next launch: under the launch that began it, a batch each, as together they could pass the cap
  _ = second.begin("pay", attributes: [:])
  _ = second.begin("sync", attributes: [:])
  device.kill(second)
  let third = device.launch()
  third.tickNow()
  #expect(
    device.sender.sent.filter { !$0.operations.isEmpty }.suffix(2).map { $0.operations.map(\.name) }
      == [
        ["pay"], ["sync"],
      ])
  let sampled = try #require(device.sender.sent.last { !$0.operations.isEmpty })
  #expect(sampled.launch.sampled)
  #expect(sampled.launch.rate == 1)
  #expect(sampled.operations.map(\.name) == ["sync"])
  #expect(sampled.operations.first?.durationMs == 0, "before any line of its launch")
  #expect(sampled.messages == [])

  // sampled at 1, the next at 0.9, which vigil may hold alone: the failure goes under the next
  _ = third.begin("upload", attributes: [:])
  device.kill(third)
  try device.keep(rate: 0.9)
  device.launch().tickNow()
  let moved = try #require(device.sender.sent.last { !$0.operations.isEmpty })
  #expect(moved.operations.map(\.name) == ["upload"])
  #expect(moved.launch.sampled)
  #expect(moved.launch.rate == 0.9)

  // the launch that began it sampled (at 1, as the answers to the launch before kept), the next with settings three
  // days old, so none and outside the sample: vigil may not hold that rate, so the failure goes under the next
  let fifth = device.launch()
  _ = fifth.begin("upload", attributes: [:])
  device.kill(fifth)
  device.clock.now += 3 * KeptSettings.maxAge
  device.launch().tickNow()
  let stale = try #require(device.sender.sent.last { !$0.operations.isEmpty })
  #expect(stale.launch.sampled == false)
  #expect(stale.launch.rate == 1)
}

/// An install outside the sample sends an operation's problem (a failure, or a run past its name's budget) once a
/// launch for each name, at the tick, with the times it came, and its context; an operation that is none, nothing.
/// Its trace says unsampled.
@Test func anOperationsProblemOutsideTheSampleIsSentOnceALaunchWithItsCount() throws {
  let device = try Install()
  try device.keep(
    rate: 0.5,
    budgets: [
      API.OperationBudget(operation: "checkout", milliseconds: 100),
      API.OperationBudget(operation: "upload", milliseconds: 100),
    ])
  let recorder = device.launch()
  recorder.log(.info, "opened the cart", site: site)
  let first = recorder.begin("checkout", attributes: [:])
  for _ in 0..<2 {
    recorder.begin("checkout", attributes: [:]).end(.failed(reason: "declined"))
  }
  first.end(.failed(reason: "declined"))
  recorder.begin("sync", attributes: [:]).end(.failed(reason: "offline"))
  recorder.begin("search", attributes: [:]).end()
  // an ok one past its name's budget is a problem too, one within it none
  recorder.begin("upload", attributes: [:]).end()
  let slow = recorder.begin("upload", attributes: [:])
  device.clock.now += 0.101
  slow.end()
  recorder.tickNow()
  recorder.begin("checkout", attributes: [:]).end(.failed(reason: "declined"))
  recorder.tickNow()
  let problems = device.sender.sent.filter { !$0.operations.isEmpty }
  #expect(
    problems.flatMap(\.operations).map { "\($0.name) \($0.count)" } == [
      "checkout 3", "sync 1", "upload 1",
    ])
  #expect(problems.map(\.launch.sampled) == [false, false, false])
  #expect(problems.first?.messages.first == "opened the cart")
  #expect(first.traceparent.hasSuffix("-00"), "flags 00: \(first.traceparent)")
  #expect(first.tracestate == "vigil=s:ios;r:0.5")

  let budgets: [String: Int64] = ["checkout": 100]
  let begun = Begun(
    name: "checkout", traceID: String(repeating: "a", count: 32),
    spanID: String(repeating: "b", count: 16), startMs: 0, attributes: [])
  #expect(!isProblem(begun.record(.ok, durationMs: 100, count: 1), budgets: budgets))
  #expect(isProblem(begun.record(.ok, durationMs: 101, count: 1), budgets: budgets))
  #expect(
    !isProblem(begun.record(.ok, durationMs: 101, count: 1), budgets: nil), "no settings: no budget"
  )
}

/// With no settings, an operation's `tracestate` is none: its rate is no rate vigil set. One named "" is not
/// recorded, said in a line; a name and an attribute are cut to the bytes vigil takes, at a character's start.
@Test func anOperationWithNoSettingsCarriesNoRate() throws {
  let device = try Install()
  let recorder = device.launch()
  let operation = recorder.begin("checkout", attributes: [:])
  #expect(operation.tracestate == nil)
  recorder.begin("", attributes: [:]).end(.failed(reason: "x"))
  recorder.log(.error, "card declined", site: site)
  recorder.tickNow()
  #expect(
    device.sender.sent.flatMap(\.messages) == [
      "vigil.operation status=refused reason=empty_name", "card declined",
    ])
  #expect(device.sender.sent.flatMap(\.operations) == [])
  #expect(
    cutBytes(String(repeating: "é", count: 65), to: maxNameBytes)
      == String(repeating: "é", count: 64))
  #expect(
    cutBytes("a" + String(repeating: "é", count: 64), to: maxNameBytes)
      == "a" + String(repeating: "é", count: 63))
  #expect(
    attributes(of: [String(repeating: "k", count: 200): String(repeating: "v", count: 2000)])
      == [
        API.Attribute(
          key: String(repeating: "k", count: 128), value: String(repeating: "v", count: 1024))
      ])
}

/// What an operation holds is cut to what vigil takes (a name and a key to 128 bytes, a value and a reason to 1,024,
/// its first 32 attributes), and an app that never ends one cannot grow what the SDK keeps of them: past 100 running,
/// one more is not recorded, said in a line.
@Test func anOperationIsCutToWhatVigilTakesAndItsRunningOnesAreBounded() throws {
  let device = try Install()
  try device.keep(rate: 1)
  let recorder = device.launch()
  let many = Dictionary(
    uniqueKeysWithValues: (1...40).map {
      (String(repeating: "k", count: 200) + "\($0)", String(repeating: "v", count: 2_000))
    })
  recorder.begin(String(repeating: "n", count: 200), attributes: many)
    .end(.failed(reason: String(repeating: "r", count: 2_000)))
  for _ in 0..<100 {
    _ = recorder.begin("leak", attributes: [:])
  }
  recorder.begin("one too many", attributes: [:]).end()
  recorder.tickNow()
  let cut = try #require(device.sender.sent.flatMap(\.operations).first)
  #expect(device.sender.sent.flatMap(\.operations).count == 1)
  #expect(cut.name.utf8.count == 128)
  #expect(cut.attributes.count == 32)
  // keys apart within their first bytes, given last first: the 32 kept are the first by key
  let apart = Dictionary(
    uniqueKeysWithValues: (1...40).reversed().map { ("k" + zeroPadded($0, to: 2), "v") })
  let firstByKey = (1...32).map { "k" + zeroPadded($0, to: 2) }
  #expect(attributes(of: apart).map(\.key) == firstByKey, "the first 32 by key")
  #expect(
    attributes(of: ["\u{1F600}": "a", "\u{FFFD}": "b"]).map(\.key) == ["\u{FFFD}", "\u{1F600}"],
    "by scalar: U+1F600 after U+FFFD")
  #expect(
    attributes(of: ["f": "a", "e\u{0301}": "b"]).map(\.key) == ["e\u{0301}", "f"],
    "unnormalized: e and a combining acute before f, as their scalars are, where é is after")
  #expect(Set(cut.attributes.map { "\($0.key.utf8.count) \($0.value.utf8.count)" }) == ["128 1024"])
  #expect(cut.reason?.utf8.count == 1_024)
  #expect(
    device.sender.sent.flatMap(\.messages) == [
      "vigil.operation status=refused reason=too_many_running running=100"
    ])
}

/// A launch stopped by its disk before its queue opened leaves the operations the launch before never ended: the next
/// launch records them.
@Test func aLaunchStoppedBeforeItsQueueOpenedLeavesTheNotEndedToTheNext() throws {
  let device = try Install()
  let first = device.launch()
  _ = first.begin("checkout", attributes: [:])
  first.log(.info, "paying", site: site)
  device.kill(first)
  // the next open seals the line into the ring first, which a directory in its place refuses
  let ring = device.dir.appending(path: "ring.lines")
  #expect(
    !FileManager.default.fileExists(atPath: ring.path),
    "the line is not in the ring before the next open")
  try FileManager.default.createDirectory(
    at: ring.appending(path: "in the way"), withIntermediateDirectories: true)
  device.launch().settle()
  #expect(device.said.lines.contains { $0.hasPrefix("vigil stopped recording") })
  try FileManager.default.removeItem(at: ring)
  device.launch().tickNow()
  #expect(
    device.sender.sent.flatMap(\.operations).map { "\($0.name) \($0.reason ?? "")" } == [
      "checkout not ended"
    ])
}

/// The settings kept name the release they were answered to, and the next launch of another asks again. A batch a
/// launch of the release before left is sent after the running launch asked: its answer is not kept under that
/// release, or the next launch would ask once more.
@Test func anOlderReleasesBatchLeavesTheSettingsKeptForTheRunningOne() throws {
  let device = try Install()
  try device.keep(rate: 1, version: "2.1")
  let before = device.launch("2.1")
  before.log(.info, "opened the cart", site: site)
  // killed: its line is left, and its launch's start, to the next launch to send
  device.kill(before)

  // outside the sample, the launch of 2.2 sends no batch of its own whose answer is kept last
  try device.keep(rate: 0.001, version: "2.1")
  device.launch("2.2").tickNow()
  #expect(device.sender.asked.map(\.version) == ["2.2"], "the launch of 2.2 asked")
  let versions = device.sender.sent.map(\.launch.version)
  #expect(versions.contains("2.1"), "the batches of 2.1 were sent after it asked")
  #expect(!versions.contains("2.2"), "the launch of 2.2 sent nothing")
  #expect(KeptSettings.read(in: device.dir)?.version == "2.2")
}
