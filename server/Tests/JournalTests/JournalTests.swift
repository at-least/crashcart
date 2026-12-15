import CrashcartWire
import Foundation
import Logging
import Testing

@testable import Journal

struct Port: CustomStringConvertible {
  var description: String { "9003" }
}

@Test func aRecordsMetadataIsAJSONObjectByItsCases() throws {
  let metadata: Logger.Metadata = [
    "id": .string("7"), "port": .stringConvertible(Port()),
    "hosts": .array([.string("a"), .string("b")]), "nested": .dictionary(["z": "1", "a": "2"]),
  ]
  let record = Record(msg: "Server started", label: "hummingbird", metadata: MetadataJSON(metadata))
  let line = String(
    decoding: try OneRPCWire.encoder.encode(
      Stamped(event: record, time: Date(timeIntervalSince1970: 0), level: "notice")),
    as: UTF8.self)
  #expect(
    line == #"{"label":"hummingbird","level":"notice","metadata":{"hosts":["a","b"],"id":"7","#
      + #""nested":{"a":"2","z":"1"},"port":"9003"},"msg":"Server started","time":"1970-01-01T00:00:00.000Z"}"#
  )
}

struct Stuck: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "worker: stopped"
}

@Test func anEventIsStampedWithItsOwnLevel() throws {
  let line = String(
    decoding: try OneRPCWire.encoder.encode(stamped(Stuck(), time: Date(timeIntervalSince1970: 0))),
    as: UTF8.self)
  #expect(line == #"{"level":"error","msg":"worker: stopped","time":"1970-01-01T00:00:00.000Z"}"#)
}

/// What a test's watcher saw, shared with the watcher's task.
private actor Calls {
  var count = 0
  func add() { count += 1 }
}

@Test func workThatRunsLongIsSaidOnceWhileItRunsAndQuickWorkNever() async throws {
  let slow = Calls()
  let saidWhileRunning = await saying(
    after: .milliseconds(50), { await slow.add() },
    while: {
      // the work returns only once it was said, or at a bound a loaded machine does not reach
      for _ in 0..<3_000 where await slow.count == 0 {
        try? await Task.sleep(for: .milliseconds(10))
      }
      return await slow.count
    })
  #expect(saidWhileRunning == 1)
  try await Task.sleep(for: .milliseconds(200))
  #expect(await slow.count == 1)

  let quick = Calls()
  await saying(after: .seconds(2), { await quick.add() }, while: {})
  try await Task.sleep(for: .seconds(3))
  #expect(await quick.count == 0)
}
