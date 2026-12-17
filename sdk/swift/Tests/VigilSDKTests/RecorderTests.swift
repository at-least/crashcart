import Foundation
import Testing
import VigilWire

@testable import VigilSDK

private struct Recording {
  let sender = FakeSender()
  let clock = Clock()
  let said = Said()

  func recorder(
    dir: URL? = nil, version: String = "2.2", cap: Int = batchLimitBytes,
    tickInterval: TimeInterval = Recorder.tickInterval
  ) throws -> Recorder {
    let clock = clock
    let said = said
    // a sampled launch at the rate 1 that has no settings kept: it asks for them first
    return Recorder(
      dir: try dir ?? temporaryDirectory(), launch: launch(version), sender: sender,
      now: { clock.now }, elapsedMs: { milliseconds(clock.now) },
      say: { said.append($0) }, kept: nil, budgets: nil, cap: cap, tickInterval: tickInterval)
  }

  /// A launch as `Vigil.start` opens it, sampled by the settings the launches before it kept.
  func open(_ dir: URL, version: String) -> Recorder {
    let said = said
    let clock = clock
    return Vigil.open(
      dir: dir,
      launch: { id, sampling in
        var opened = launch(version, install: id)
        opened.sampled = sampling.sampled
        opened.rate = sampling.rate
        opened.threshold = sampling.threshold
        return opened
      }, sender: sender, now: { clock.now }, elapsedMs: { milliseconds(clock.now) },
      say: { said.append($0) })
  }
}

/// A launch is a session: its first batch is `launchStart` and holds nothing else, and later batches are not.
@Test func theLaunchsFirstBatchIsItsStartAndItsLinesFollowWithoutOne() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recorder.start()
  recorder.log(.info, "player.select ok", site: site)
  recorder.log(.warn, "indexer.pull_fail reason=offline", site: site)
  recorder.tickNow()
  let sent = recording.sender.sent
  #expect(sent.map(\.launchStart) == [true, false])
  #expect(sent.map(\.logs.count) == [0, 2])
  #expect(sent.last?.logs.map(\.severity) == [.info, .warn])
  #expect(sent.last?.messages == ["player.select ok", "indexer.pull_fail reason=offline"])
  #expect(sent.last?.logs.first?.at == Date(timeIntervalSince1970: 1000))
  #expect(sent.allSatisfy { $0.launch == launch("2.2") })
  recorder.tickNow()
  #expect(recording.sender.sent.count == 2, "a stored batch is deleted")
}

/// Each MetricKit payload is sent as Apple wrote it, a batch of its own under the launch that received it.
@Test func aMetricKitPayloadIsSentUnchangedInABatchOfItsOwn() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recorder.start()
  let crash = #"{"crashDiagnostics":[{"version":"1.0.0"}],  "timeStampEnd":"2026-11-14 23:59:00"}"#
  let hang = #"{"hangDiagnostics":[{}]}"#
  recorder.report(diagnostics: [Data(crash.utf8), Data(hang.utf8)])
  recorder.tickNow()
  let sent = recording.sender.sent.dropFirst()
  #expect(sent.map(\.payloads) == [[crash], [hang]])
  #expect(sent.map(\.logs.count) == [0, 0])
  #expect(Set(sent.map(\.batchID)).count == 2, "each batch its own id")
}

/// An error or a fatal is also a logged error, sent once a launch for each site (file, function and line) in a batch
/// of its own, at the tick after it with the times the site came until then; an info or a warn is a line alone, and
/// every call is a line too.
@Test func aSiteLoggedManyTimesInOneLaunchIsOneEvent() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recorder.start()
  let pay = API.SwiftSite(fileID: "Shop/Checkout.swift", function: "pay(for:)", line: 12)
  let load = API.SwiftSite(fileID: "Shop/Checkout.swift", function: "load()", line: 30)
  for n in 0..<3 {
    recorder.log(.error, "order \(n) failed", site: pay)
  }
  recorder.log(.fatal, "no profile", site: load)
  recorder.log(.warn, "slow", site: load)
  recorder.tickNow()
  let reports = recording.sender.sent.flatMap(\.reports).compactMap { report -> API.LoggedError? in
    if case .loggedError(let logged) = report { logged } else { nil }
  }
  #expect(reports.map(\.message) == ["order 0 failed", "no profile"])
  #expect(reports.map(\.severity) == [.error, .fatal])
  #expect(reports.map(\.site) == [.swift(pay), .swift(load)])
  #expect(reports.map(\.count) == [3, 1])
  #expect(
    recording.sender.sent.filter { !$0.loggedErrors.isEmpty }.map(\.records.count) == [1, 1],
    "a batch of its own")
  #expect(recording.sender.sent.flatMap(\.messages).count == 5)
  recorder.log(.error, "order 3 failed", site: pay)
  recorder.tickNow()
  #expect(recording.sender.sent.flatMap(\.loggedErrors).count == 2, "sent once a launch")
}

/// A launch killed before its tick leaves its logged errors held: the next launch sends them as they were written.
@Test func aHeldLoggedErrorIsSentWhenTheProcessIsKilled() throws {
  let dir = try temporaryDirectory()
  let recording = Recording()
  recording.sender.answer = .later("offline")
  let killed = try recording.recorder(dir: dir)
  killed.start()
  let load = API.SwiftSite(fileID: "Shop/Checkout.swift", function: "load()", line: 30)
  killed.log(.error, "no profile", site: load)
  killed.log(.error, "no profile again", site: load)
  // no tick: the process is killed once its queue wrote what it was given
  killed.stop(CocoaError(.userCancelled))
  killed.settle()
  recording.sender.answer = storedAtOne
  let next = try recording.recorder(dir: dir)
  next.start()
  next.tickNow()
  #expect(
    recording.sender.sent.flatMap(\.loggedErrors).map { "\($0.message) \($0.count)" } == [
      "no profile 1"
    ])
}

/// A payload past the limit is never queued; a line says how large it was.
@Test func aPayloadPastTheLimitIsDroppedAndSaid() throws {
  let recording = Recording()
  let recorder = try recording.recorder(cap: 4096)
  recorder.start()
  recorder.report(diagnostics: [Data(String(repeating: "x", count: 5000).utf8)])
  recorder.tickNow()
  #expect(recording.sender.sent.map(\.payloads) == [[], []])
  #expect(
    recording.sender.sent.last?.messages == [
      "vigil.queue status=too_large dropped_payload_bytes=5000"
    ])
}

/// 500 lines seal a batch without waiting for the tick.
@Test func linesPastFiveHundredAreSentInBatchesOfFiveHundred() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recorder.start()
  for n in 0...1000 {
    recorder.log(.info, "line \(n)", site: site)
  }
  recorder.tickNow()
  let sent = recording.sender.sent.dropFirst()
  #expect(sent.map(\.logs.count) == [500, 500, 1])
  #expect(sent.map(\.messages.first) == ["line 0", "line 500", "line 1000"])
}

/// A launch killed mid-write: its whole lines are sent under its launch, and this launch counts the cut one.
@Test func aKilledLaunchsCutLineIsCountedInALineOfThisLaunch() throws {
  let dir = try temporaryDirectory()
  let killed = LogQueue(dir: dir)
  _ = try killed.open(launch: launch("2.1"))
  _ = try killed.append(line("nav login"))
  try cutLineAtTheEnd(of: dir, [9, 0, 0, 0, 1])

  let recording = Recording()
  let recorder = try recording.recorder(dir: dir)
  recorder.start()
  recorder.tickNow()
  let sent = recording.sender.sent
  #expect(sent.map(\.version) == ["2.1", "2.2", "2.2"])
  #expect(
    sent.map(\.messages) == [
      ["nav login"], [], ["vigil.queue status=unreadable dropped_lines=1"],
    ])
  #expect(sent.last?.logs.map(\.severity) == [.warn])
}

/// Six batches of just under 1 MiB pass the 5 MiB a device keeps: the oldest lines go, the launch's start stays,
/// and a line says what went.
@Test func aDeviceKeepsItsNewestFiveMebibytesAndSaysHowManyLinesItDropped() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recording.sender.answer = .later("unavailable")
  recorder.start()
  let padding = String(repeating: "x", count: (1 << 20) - 1000)
  for n in 1...6 {
    recorder.log(.info, "line \(n) \(padding)", site: site)
    recorder.tickNow()
  }
  #expect(recording.sender.sent.count == 1, "only the first tick is outside the backoff")
  recording.sender.answer = storedAtOne
  recording.clock.now += 30
  recorder.tickNow()
  // the first send, the start's, was answered later: it is sent again first, ahead of the lines kept
  let delivered = recording.sender.sent.dropFirst().map {
    $0.messages.map { $0.hasPrefix("line ") ? String($0.prefix(6)) : $0 }
  }
  #expect(
    delivered == [
      [], ["line 2"], ["line 3"], ["line 4"], ["line 5"], ["line 6"],
      ["vigil.queue status=full dropped_lines=1 dropped_payloads=0 dropped_starts=0"],
    ])
}

@Test func theWaitBetweenSendsDoublesFrom30SecondsUpTo30Minutes() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recording.sender.answer = .later("unavailable")
  recorder.start()
  recorder.tickNow()
  var sends = 1
  for wait in [30.0, 60, 120, 240, 480, 960, 1800, 1800] {
    recording.clock.now += wait - 1
    recorder.tickNow()
    #expect(recording.sender.sent.count == sends, "sent \(wait - 1) s after failure \(sends)")
    recording.clock.now += 1
    recorder.tickNow()
    sends += 1
    #expect(recording.sender.sent.count == sends, "not sent \(wait) s after failure \(sends - 1)")
  }
}

@Test func aBatchVigilCannotTakeNowWaitsItsBackoffAndIsSentAgainWhole() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recording.sender.answer = .later("unavailable")
  recorder.start()
  recorder.tickNow()
  recorder.tickNow()
  #expect(recording.sender.sent.count == 1, "no send inside the backoff")
  recording.sender.answer = storedAtOne
  recording.clock.now += 31
  recorder.tickNow()
  let sent = recording.sender.sent
  #expect(sent.count == 2)
  #expect(sent.first == sent.last)
}

@Test func aFailureStreakIsSaidOnceAndTheNextStreakAgain() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recording.sender.answer = .later("http 503: UNAVAILABLE: ingest is behind")
  recorder.start()
  recorder.tickNow()
  recording.clock.now += 31
  recorder.tickNow()
  #expect(recording.sender.sent.count == 2)
  #expect(
    recording.said.lines == [
      "vigil could not send, will retry: http 503: UNAVAILABLE: ingest is behind"
    ])
  recording.sender.answer = storedAtOne
  recording.clock.now += 61
  recorder.tickNow()
  #expect(recording.said.lines.count == 1)
  recorder.log(.info, "nav home", site: site)
  recording.sender.answer = .later("http 502")
  recorder.tickNow()
  #expect(recording.said.lines.last == "vigil could not send, will retry: http 502")
  #expect(recording.said.lines.count == 2)
}

/// A 400 says the batch will never be stored: it is deleted, and a line says why.
/// A refused batch is deleted, said in a warn line once a launch for each reason.
@Test func aRefusedBatchIsDeletedAndSaysSo() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recorder.start()
  recorder.log(.info, "nav login", site: site)
  recorder.settle()
  recording.sender.answer = .refused(
    "records[0].line.at is past what a timestamp holds")
  recorder.tickNow()
  recording.sender.answer = storedAtOne
  recorder.tickNow()
  // a batch of lines, refused for another reason
  recorder.log(.info, "nav home", site: site)
  recorder.settle()
  recording.sender.answer = .refused("the body is not a batch")
  recorder.tickNow()
  recording.sender.answer = storedAtOne
  recorder.tickNow()
  let sent = recording.sender.sent
  #expect(sent.count == 5)
  let refusals = sent.flatMap(\.logs).filter { $0.severity == .warn }.map(\.message)
  #expect(
    refusals == [
      "vigil.send status=refused reason=records[0].line.at is past what a timestamp holds",
      "vigil.send status=refused reason=the body is not a batch",
    ])
}

/// The lines a killed launch left that would make a batch past the cap are dropped and said, as a seal's are.
@Test func linesAKilledLaunchLeftPastTheCapAreSaid() throws {
  let dir = try temporaryDirectory()
  let killed = LogQueue(dir: dir)
  _ = try killed.open(launch: launch("2.1"))
  for _ in 0..<3 {
    _ = try killed.append(line(String(repeating: "x", count: 2_000)))
  }
  let recording = Recording()
  let recorder = try recording.recorder(dir: dir, cap: 4_000)
  recorder.start()
  recorder.tickNow()
  #expect(
    recording.sender.sent.flatMap(\.messages) == ["vigil.queue status=too_large dropped_lines=3"])
}

/// A stopped recorder cancels its timer: left, it would wake the queue every tick for the life of the process, its
/// handler holding the recorder.
@Test func aStoppedRecorderCancelsItsTimer() throws {
  let recording = Recording()
  weak var gone: Recorder?
  do {
    let recorder = try recording.recorder()
    recorder.start()
    recorder.settle()
    recorder.stop(CocoaError(.fileWriteOutOfSpace))
    recorder.settle()
    recorder.settle()
    gone = recorder
  }
  #expect(gone == nil, "the stopped recorder's timer still holds it")
}

/// A launch vigil refuses every batch of sends its refusal's line once: said at every refusal, the line's own batch
/// would be refused in turn, and sent again at every tick.
@Test func aLaunchVigilRefusesStopsSending() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recording.sender.answer = .refused("release is required")
  recorder.start()
  recorder.settle()
  for _ in 0..<4 {
    recorder.tickNow()
  }
  #expect(recording.sender.sent.count == 2, "the start's batch, then its refusal's line")
}

/// A sealed file without a field the API requires (an older SDK's) is answered as vigil would answer it: deleted
/// unsent, and a line says so.
@Test func aSealedFileThatHoldsNoBatchIsDeletedUnsentAndSaysSo() throws {
  let dir = try temporaryDirectory()
  try Data(#"{"batchID":"0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b"}"#.utf8).write(
    to: dir.appending(path: "0000000000001-0001-1-0-0-0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b.batch"))
  let recording = Recording()
  let recorder = try recording.recorder(dir: dir)
  recorder.start()
  recorder.tickNow()
  let sent = recording.sender.sent
  #expect(sent.map(\.launchStart) == [true, false])
  #expect(
    sent.last?.messages == [
      "vigil.send status=refused reason=the file holds no batch this SDK reads"
    ])
  #expect(try LogQueue(dir: dir).batches() == [])
}

@Test func aDiskFailureStopsTheRecorderAndNothingThrows() throws {
  let file = try temporaryDirectory().appending(path: "not-a-directory")
  try Data().write(to: file)
  let recording = Recording()
  let broken = try recording.recorder(dir: file)
  broken.start()
  broken.log(.info, "nav login", site: site)
  broken.tickNow()
  #expect(recording.sender.sent.isEmpty)
  #expect(recording.said.lines.count == 1)
  #expect(recording.said.lines.first?.hasPrefix("vigil stopped recording: ") == true)
  #expect(
    recording.said.lines.first?.contains("not-a-directory") == true,
    "the line carries the disk's error")
}

@Test func aStartWhoseDirectoryCannotBeMadeNamesTheInstallInMemoryAndStopsRecording() throws {
  let file = try temporaryDirectory().appending(path: "not-a-directory")
  try Data().write(to: file)
  let recording = Recording()
  let started = recording.open(file, version: "2.2")
  #expect(UUID(uuidString: started.installID) != nil)
  started.log(.info, "nav login", site: site)
  started.tickNow()
  #expect(recording.sender.sent.isEmpty)
  #expect(recording.said.lines.count == 1)
  #expect(recording.said.lines.first?.hasPrefix("vigil stopped recording: ") == true)
}

@Test func aStartKeepsTheInstallIDForTheNextLaunchAndSendsUnderIt() throws {
  let dir = try temporaryDirectory().appending(path: "vigil")
  let recording = Recording()
  let first = recording.open(dir, version: "2.1")
  first.log(.info, "nav login", site: site)
  first.tickNow()
  let second = recording.open(dir, version: "2.2")
  second.tickNow()
  #expect(UUID(uuidString: first.installID) != nil)
  #expect(first.installID == first.installID.lowercased())
  #expect(second.installID == first.installID)
  #expect(
    Set(recording.sender.sent.map(\.launch.installID)) == [
      first.installID
    ])
  // the first launch has no settings yet and sends no line of itself; the second samples by vigil's answer
  #expect(recording.sender.sent.map(\.launchStart) == [true])
  // each release asks once
  #expect(recording.sender.asked.map(\.version) == ["2.1", "2.2"])
  #expect(recording.said.lines == [])
}

/// The install id must not come back on another phone from a backup.
@Test func aStartLeavesItsDirectoryOutOfBackups() throws {
  let dir = try temporaryDirectory().appending(path: "vigil")
  _ = Recording().open(dir, version: "2.2")
  #expect(
    try URL(filePath: dir.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
      .isExcludedFromBackup == true)
}

/// The directory is there and the install id in it cannot be read: the launch is a new install under a new id, which
/// the next launch reads, and a line says so.
@Test func aStartThatCannotReadItsInstallIDIsANewInstallAndSaysSo() throws {
  for written in ["a directory", "no uuid"] {
    let dir = try temporaryDirectory().appending(path: "vigil")
    let id = dir.appending(path: "install_id")
    if written == "a directory" {
      try FileManager.default.createDirectory(
        at: id.appending(path: "inside"), withIntermediateDirectories: true)
    } else {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("install-1".utf8).write(to: id)
    }
    let recording = Recording()
    let started = recording.open(dir, version: "2.2")
    #expect(UUID(uuidString: started.installID) != nil, "\(written)")
    // a new install has no settings: its line goes as the context of its first problem
    started.log(.error, "cart.load_fail", site: site)
    started.tickNow()
    #expect(
      recording.sender.sent.map(\.messages) == [
        ["vigil.install status=unreadable_id action=new_install", "cart.load_fail"]
      ],
      "\(written)")
    #expect(recording.said.lines == [], "\(written)")
    #expect(recording.open(dir, version: "2.3").installID == started.installID, "\(written)")
  }
}

/// No other work of the recorder's seals a line under a batch's share, so one that arrives was sent by the timer, and a
/// second by its repeat.
@Test func theTimerSendsWhatWasLoggedSinceItsLastTick() throws {
  let recording = Recording()
  let recorder = try recording.recorder(tickInterval: 0.05)
  let arrived = recording.sender.arrived
  recorder.start()
  try #require(arrived.wait(timeout: .now() + 10) == .success, "the start's batch was not sent")
  for message in ["nav login", "nav home"] {
    recorder.log(.info, message, site: site)
    try #require(arrived.wait(timeout: .now() + 10) == .success, "no tick sent \(message)")
  }
  #expect(recording.sender.sent.map(\.messages) == [[], ["nav login"], ["nav home"]])
}

/// An app that crashes at start, before the first 30 s tick, still sends its launch: the start batch goes at once,
/// and so does a MetricKit payload the moment it is queued.
@Test func theStartAndAPayloadAreSentWithoutWaitingForTheTick() throws {
  let recording = Recording()
  let recorder = try recording.recorder()
  recorder.start()
  recorder.settle()
  #expect(recording.sender.sent.map(\.launchStart) == [true])
  recorder.report(diagnostics: [Data(#"{"crashDiagnostics":[]}"#.utf8)])
  recorder.settle()
  #expect(recording.sender.sent.map(\.payloads) == [[], [#"{"crashDiagnostics":[]}"#]])
}
