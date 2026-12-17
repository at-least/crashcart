import Foundation
import Synchronization
import Testing
import VigilWire

@testable import VigilSDK

func temporaryDirectory() throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
    "vigil-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

let installA = "01020304-0506-0708-090a-0b0c0d0e0f10"

func launch(_ version: String, install: String = installA) -> API.Launch {
  API.Launch(
    installID: install, version: version, build: "227", environment: .production,
    osVersion: "18.2",
    deviceModel: "iPad16,10",
    platform: .ios(API.IOSBuild(executableUUID: installA, appBinaries: ["Shop"])),
    sampled: true, rate: 1, threshold: .error
  )
}

/// Where a test's lines are logged from.
let site = API.SwiftSite(fileID: "Shop/Tests.swift", function: "run()", line: 1)

/// A line as the SDK writes it, with no attributes and in no operation.
func line(_ message: String, at: Date = Date(timeIntervalSince1970: 0.001)) -> API.LogLine {
  API.LogLine(at: at, severity: .info, message: message, attributes: [])
}

extension API.SendRecords.Input {
  var version: String { launch.version }
  /// The lines the batch holds.
  var logs: [API.LogLine] {
    records.compactMap {
      if case .line(let line) = $0 { line } else { nil }
    }
  }
  /// The records of the batch that are no line: its reports.
  var reports: [API.BatchRecord] {
    records.filter {
      if case .line = $0 { false } else { true }
    }
  }
  var messages: [String] { logs.map(\.message) }
  /// Its reports, each as a test names it.
  var payloads: [String] {
    records.compactMap {
      switch $0 {
      case .line: nil
      case .metricKitDiagnostic(let diagnostic): diagnostic.payloadJSON
      case .androidExit(let exit): "an Android exit record: \(exit)"
      case .loggedError(let logged): "a logged error: \(logged.message)"
      case .operation(let operation): "an operation: \(operation.name)"
      }
    }
  }
}

func sealed(_ queue: LogQueue) throws -> [API.SendRecords.Input] {
  try queue.batches().map { try #require(try queue.read($0)) }
}

/// What a process killed mid-write leaves at the end of `current.items`.
func cutLineAtTheEnd(of dir: URL, _ bytes: [UInt8]) throws {
  let handle = try FileHandle(forWritingTo: dir.appendingPathComponent("current.items"))
  try handle.seekToEnd()
  try handle.write(contentsOf: Data(bytes))
  try handle.close()
}

final class FakeSender: Sender {
  /// Signalled by each send, for a test that waits for one the recorder makes by itself.
  let arrived = DispatchSemaphore(value: 0)
  private let keptSent = Mutex<[API.SendRecords.Input]>([])
  private let keptAnswer = Mutex(Sent.stored)

  var sent: [API.SendRecords.Input] { keptSent.withLock { $0 } }
  var answer: Sent {
    get { keptAnswer.withLock { $0 } }
    set { keptAnswer.withLock { $0 = newValue } }
  }

  func send(_ batch: API.SendRecords.Input) -> Sent {
    keptSent.withLock { $0.append(batch) }
    defer { arrived.signal() }
    return answer
  }
}

final class Clock: Sendable {
  private let keptNow = Mutex(Date(timeIntervalSince1970: 1000))
  var now: Date {
    get { keptNow.withLock { $0 } }
    set { keptNow.withLock { $0 = newValue } }
  }
}

final class Said: Sendable {
  private let keptLines = Mutex<[String]>([])
  var lines: [String] { keptLines.withLock { $0 } }
  func append(_ line: String) { keptLines.withLock { $0.append(line) } }
}
