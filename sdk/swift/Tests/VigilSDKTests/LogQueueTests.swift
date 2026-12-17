import Foundation
import Testing
import VigilWire

@testable import VigilSDK

/// A process killed mid-write leaves a partial line: the next launch seals the lines before it under the launch that
/// wrote them, counts the cut one, and starts its own batch.
@Test func aKilledLaunchsLinesAreSealedUnderItsOwnLaunchByTheNext() throws {
  let dir = try temporaryDirectory()
  let first = LogQueue(dir: dir)
  _ = try first.open(launch: launch("2.1"))
  _ = try first.append(line("a"))
  _ = try first.append(line("b"))
  try cutLineAtTheEnd(of: dir, Array(#"{"at_ms"#.utf8))

  let second = LogQueue(dir: dir)
  #expect(try second.open(launch: launch("2.2")).unreadable == 1)
  _ = try second.append(line("c"))
  _ = try second.seal()

  let batches = try sealed(second)
  #expect(batches.map(\.version) == ["2.1", "2.2"])
  #expect(batches.map(\.messages) == [["a", "b"], ["c"]])
  #expect(Set(batches.map(\.batchID)).count == 2)
}

/// ü is two bytes: a cut between them is no line either.
@Test func aTailCutInsideACharacterIsLeftOutAndCounted() throws {
  let dir = try temporaryDirectory()
  let first = LogQueue(dir: dir)
  _ = try first.open(launch: launch("2.1"))
  _ = try first.append(line("a"))
  try cutLineAtTheEnd(of: dir, Array(#"{"message":"\#u{FC}"#.utf8).dropLast())

  let second = LogQueue(dir: dir)
  #expect(try second.open(launch: launch("2.2")).unreadable == 1)
  #expect(try sealed(second).map(\.messages) == [["a"]])
}

/// A launch file that holds no launch this SDK reads (an older SDK's shape, a corrupt disk) leaves its lines
/// unsendable: they are counted and dropped, and the queue opens.
@Test func linesUnderAnUnreadableLaunchAreCountedAndDropped() throws {
  let dir = try temporaryDirectory()
  try Data(#"{"install_id":"install-1","release":"1.2+34"}"#.utf8)
    .write(to: dir.appending(path: "current.launch"))
  let left = try ["a", "b"].map { try OneRPCWire.encoder.encode(line($0)) + Data("\n".utf8) }
  try Data(left.joined()).write(to: dir.appending(path: "current.items"))
  let queue = LogQueue(dir: dir)
  #expect(try queue.open(launch: launch("2.2")).unreadable == 2)
  #expect(try queue.batches() == [])
  _ = try queue.append(line("c"))
  _ = try queue.seal()
  #expect(try sealed(queue).map(\.messages) == [["c"]])
}

@Test func aLaunchThatWroteNoLinesLeavesNoBatch() throws {
  let dir = try temporaryDirectory()
  _ = try LogQueue(dir: dir).open(launch: launch("2.1"))
  let second = LogQueue(dir: dir)
  #expect(try second.open(launch: launch("2.2")).unreadable == 0)
  #expect(try second.batches() == [])
}

/// A launch can end after it wrote `current.launch` and before `current.items` exists.
@Test func aLaunchThatEndedBeforeItsItemsFileExistedIsOpenedOver() throws {
  let dir = try temporaryDirectory()
  try OneRPCWire.encoder.encode(launch("2.1")).write(to: dir.appending(path: "current.launch"))
  let queue = LogQueue(dir: dir)
  #expect(try queue.open(launch: launch("2.2")).unreadable == 0)
  _ = try queue.append(line("a"))
  _ = try queue.seal()
  #expect(try sealed(queue).map(\.version) == ["2.2"])
}

/// 70 000 bytes, past any buffer a reader of the file might cut at.
@Test func aLineLongerThan64KilobytesIsReadBackWhole() throws {
  let queue = LogQueue(dir: try temporaryDirectory())
  _ = try queue.open(launch: launch("2.1"))
  let long = String(repeating: "x", count: 70000)
  _ = try queue.append(line(long))
  _ = try queue.append(line("after"))
  #expect(try queue.seal() == 0)
  #expect(try sealed(queue).map(\.messages) == [[long, "after"]])
}

/// Batches are sent in this order: twenty sealed as fast as the disk allows share a millisecond, and a later launch
/// counts from one again.
@Test func batchesAreOldestFirstWithinAMillisecondAndAcrossLaunches() throws {
  let dir = try temporaryDirectory()
  let first = LogQueue(dir: dir)
  _ = try first.open(launch: launch("2.1"))
  for n in 0..<20 {
    _ = try first.append(line("\(n)"))
    _ = try first.seal()
  }
  Thread.sleep(forTimeInterval: 0.002)
  let second = LogQueue(dir: dir)
  _ = try second.open(launch: launch("2.2"))
  _ = try second.append(line("20"))
  _ = try second.seal()
  #expect(try sealed(second).map(\.messages) == (0...20).map { ["\($0)"] })
}

/// Past the cap, lines go before a launch's start or a crash: log batches oldest first, then the others oldest first,
/// and every kind deleted is counted.
@Test func trimDeletesLogBatchesFirstAndCountsEachKind() throws {
  let dir = try temporaryDirectory()
  let queue = LogQueue(dir: dir)
  _ = try queue.open(launch: launch("2.1"))
  try queue.sealStart()
  #expect(
    try queue.seal(
      .metricKitDiagnostic(API.MetricKitDiagnostic(payloadJSON: #"{"crashDiagnostics":[]}"#))))
  for lines in [["oldest 1", "oldest 2"], ["old"], ["new"]] {
    for message in lines {
      _ = try queue.append(line(message))
    }
    _ = try queue.seal()
  }
  let sizes = try queue.batches().map { try Data(contentsOf: $0).count }
  let keepingTwo = LogQueue(dir: dir, cap: sizes[0] + sizes[1])
  #expect(try keepingTwo.trim() == LogQueue.Dropped(lines: 4, payloads: 0, starts: 0))
  #expect(try sealed(keepingTwo).map(\.launchStart) == [true, false])
  #expect(try sealed(keepingTwo).map(\.payloads.count) == [0, 1])
  let keepingNone = LogQueue(dir: dir, cap: 0)
  #expect(try keepingNone.trim() == LogQueue.Dropped(lines: 0, payloads: 1, starts: 1))
}

/// A batch file this queue did not name (an older SDK's) is trimmed as a log batch of nothing, never trapping the app.
@Test func aBatchNameThisQueueDidNotWriteIsTrimmedWithoutTrapping() throws {
  let dir = try temporaryDirectory()
  try Data("{}".utf8).write(
    to: dir.appending(path: "1765400000000-0001-3-0f8e1234-6c1d-4e5f-9a7b-2c3d4e5f6a7b.batch"))
  let queue = LogQueue(dir: dir, cap: 0)
  #expect(try queue.trim() == LogQueue.Dropped(lines: 0, payloads: 0, starts: 0))
  #expect(try queue.batches() == [])
}

/// No batch past the cap is ever written, so none is sent that ingest would refuse for its size.
@Test func aBatchPastTheCapIsNeverKept() throws {
  let queue = LogQueue(dir: try temporaryDirectory(), cap: 4096)
  _ = try queue.open(launch: launch("2.1"))
  #expect(
    try !queue.seal(
      .metricKitDiagnostic(
        API.MetricKitDiagnostic(payloadJSON: String(repeating: "x", count: 5000)))))
  _ = try queue.append(line(String(repeating: "y", count: 5000)))
  #expect(try queue.seal() == 1)
  #expect(try queue.batches() == [])
}

/// Lines are sealed before they pass half a batch's limit, so long lines are sent in more batches, not dropped.
@Test func linesPastHalfTheLimitAreSealedBeforeTheyPassIt() throws {
  let queue = LogQueue(dir: try temporaryDirectory())
  _ = try queue.open(launch: launch("2.1"))
  let quarter = String(repeating: "z", count: batchLimitBytes / 4)
  for _ in 0..<5 {
    #expect(try queue.append(line(quarter)) == 0)
  }
  #expect(try queue.seal() == 0)
  let batches = try sealed(queue)
  #expect(batches.map(\.logs.count) == [1, 1, 1, 1, 1])
  #expect(try queue.batches().allSatisfy { try Data(contentsOf: $0).count <= batchLimitBytes })
}

/// Lines are sealed before they pass half the queue's own cap, not the limit's: under a smaller cap, three lines of
/// half of it go in three batches, none past the cap.
@Test func linesPastHalfTheQueuesCapAreSealedBeforeTheyPassIt() throws {
  let queue = LogQueue(dir: try temporaryDirectory(), cap: 4_096)
  _ = try queue.open(launch: launch("2.1"))
  var tooLarge = 0
  for _ in 0..<3 {
    tooLarge += try queue.append(line(String(repeating: "z", count: 2_000)))
  }
  tooLarge += try queue.seal()
  #expect(tooLarge == 0)
  #expect(try sealed(queue).map(\.logs.count) == [1, 1, 1])
}

/// A launch outside the sample: its batches send no line of itself.
private func unsampled(_ version: String) -> API.Launch {
  var outside = launch(version)
  outside.sampled = false
  return outside
}

private let declined = API.BatchRecord.loggedError(
  API.LoggedError(
    at: Date(timeIntervalSince1970: 0.005), severity: .error, message: "card declined", count: 1,
    site: .swift(site)))

/// A problem outside the sample goes with its context while the batch fits the cap, and without it past the cap: the
/// problem is worth more than the lines before it, and a batch past the cap is never sent.
@Test func aContextThatWouldPassTheCapIsLeftOutAndTheProblemSent() throws {
  for (lineCharacters, contextLines) in [(10, 3), (2_000, 0)] {
    let queue = LogQueue(dir: try temporaryDirectory(), cap: 4_000)
    _ = try queue.open(launch: unsampled("2.2"))
    for _ in 0..<3 {
      _ = try queue.append(line(String(repeating: "x", count: lineCharacters)))
    }
    try queue.release(try #require(try queue.hold(declined), "the problem was held"), count: 1)
    let batches = try sealed(queue)
    #expect(batches.map(\.logs.count) == [contextLines], "lines of \(lineCharacters) characters")
    #expect(batches.flatMap(\.loggedErrors).map(\.message) == ["card declined"])
  }
}

/// A held problem's count, written 1, is rewritten at its release: the batch was written with room for the count's
/// widest, so no count carries it past the cap, where it would be dropped unsent. Each width of context is tried, so
/// one lands within a count's digits of the cap.
@Test func aCountedBatchStaysWithinTheCap() throws {
  let cap = 4_000
  var past: [Int] = []
  for lineCharacters in 900...1_400 {
    let dir = try temporaryDirectory()
    let queue = LogQueue(dir: dir, cap: cap)
    _ = try queue.open(launch: unsampled("2.2"))
    for _ in 0..<3 {
      _ = try queue.append(line(String(repeating: "x", count: lineCharacters)))
    }
    if let held = try queue.hold(declined) {
      try queue.release(held, count: .max)
    }
    let sizes = try queue.batches().map { try Data(contentsOf: $0).count }
    if sizes.contains(where: { $0 > cap }) {
      past.append(lineCharacters)
    }
    try FileManager.default.removeItem(at: dir)
  }
  #expect(past == [], "the widths of context whose counted batch passed the cap")
}

/// A logged error held, counted and written as a batch, then killed before its held file went: the next launch keeps
/// the batch with its count.
@Test func aCountedBatchOutlivesItsHeldFile() throws {
  let dir = try temporaryDirectory()
  let queue = LogQueue(dir: dir)
  _ = try queue.open(launch: unsampled("2.2"))
  let held = try #require(try queue.hold(declined), "the problem was held")
  let body = try Data(contentsOf: held)
  try queue.release(held, count: 3)
  try body.write(to: held)
  let next = LogQueue(dir: dir)
  _ = try next.open(launch: unsampled("2.2"))
  #expect(try sealed(next).flatMap(\.loggedErrors).map(\.count) == [3])
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".held") }
      == [])
}

/// What vigil refuses of a launch's sampling is never written, as a 400 deletes the batch and a problem with it: a
/// start or a line of itself outside the sample.
@Test func aBatchVigilWouldRefuseForItsSamplingIsNeverWritten() throws {
  let queue = LogQueue(dir: try temporaryDirectory())
  _ = try queue.open(launch: unsampled("2.2"))
  #expect(throws: LogQueue.Unsendable.self) { try queue.sealStart() }
  _ = try queue.append(line("a line of itself"))
  #expect(try queue.seal() == 0)
  #expect(try queue.batches() == [], "its lines go to the ring alone")
}
