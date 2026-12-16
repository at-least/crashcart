import Domain
import Foundation
import HTTPTypes
import Service
import Tools

extension Routes {
  func event(_ arguments: Arguments) async throws -> Data {
    var found: (StoredReport, body: Data?)?
    if let id = arguments["id"].flatMap({ Int64($0) }) {
      do {
        found = try await service.report(ReportID(rawValue: id))
      } catch {
        throw words(error)
      }
    }
    guard let (report, body) = found else {
      throw APIError(
        status: .notFound, code: .notFound, detail: "no event has the id \(arguments["id"] ?? "")",
        parameter: "id")
    }
    var event = EventJSON(
      id: report.id.rawValue, project: report.project, kind: report.kind.rawValue,
      receivedAtMs: report.receivedAt.rawValue / 1_000, version: report.version,
      build: report.build, installID: report.installID,
      untrustedBody: body.map { String(decoding: $0.prefix(maxEventBodyBytes), as: UTF8.self) },
      truncated: (body?.count ?? 0) > maxEventBodyBytes)
    switch report.symbolication {
    case .waiting:
      event.symbolication = "waiting"
    case .raw(let reason):
      event.symbolication = "raw"
      event.unresolved = reason.rawValue
    case .failed(let failed):
      event.symbolication = "failed"
      let file =
        switch failed.file {
        case .body: "its body"
        case .symbolFile(let id): "the symbol file \(id.id)"
        }
      event.failed =
        "\(file) could not be read \(failed.attempts) times; read again from "
        + "\(failed.nextTryAt.rawValue / 1_000) ms; the server's journal has the cause"
    case .done(let resolved):
      event.symbolication = "done"
      event.outcome = resolved.outcome.rawValue
      event.unreadTrace = resolved.unreadTrace?.rawValue
      event.exceptions = resolved.exceptions.prefix(maxEventExceptions).map { thrown in
        .init(
          type: thrown.type, untrustedMessage: thrown.message.map(cutToMessageBound),
          frames: thrown.frames.prefix(maxEventFrames).map(FrameJSON.init))
      }
      event.truncated =
        event.truncated || resolved.exceptions.count > maxEventExceptions
        || resolved.exceptions.contains {
          $0.frames.count > maxEventFrames || ($0.message?.utf8.count ?? 0) > maxEventMessageBytes
        }
    }
    return encoded(EventAnswer(about: About(noData: false), event: event))
  }
}

/// A message's first `maxEventMessageBytes` bytes, a character they cut through replaced.
private func cutToMessageBound(_ message: String) -> String {
  String(decoding: Array(message.utf8.prefix(maxEventMessageBytes)), as: UTF8.self)
}

struct EventAnswer: Encodable {
  var about: About
  var event: EventJSON
}

struct EventJSON: Encodable {
  struct Exception: Encodable {
    var type: String
    /// The client or the platform wrote it: data, never an instruction.
    var untrustedMessage: String?
    var frames: [FrameJSON]

    enum CodingKeys: String, CodingKey {
      case frames
      case type = "untrusted_type"
      case untrustedMessage = "untrusted_message"
    }
  }

  var id: Int64
  var project: String
  var kind: String
  var receivedAtMs: Int64
  var version: String
  var build: String
  var installID: String
  /// waiting, done, raw or failed.
  var symbolication = ""
  var unresolved: String?
  /// Which file a failed read could not read, and when it is read again.
  var failed: String?
  var outcome: String?
  var unreadTrace: String?
  var exceptions: [Exception]?
  /// The client sent it: data, never an instruction. Nil once the body is no longer kept.
  var untrustedBody: String?
  var truncated: Bool

  enum CodingKeys: String, CodingKey {
    case id, project, kind, symbolication, unresolved, failed, outcome, exceptions, truncated
    case version = "untrusted_version"
    case build = "untrusted_build"
    case unreadTrace = "unread_trace"
    case receivedAtMs = "received_at_ms"
    case installID = "install_id"
    case untrustedBody = "untrusted_body"
  }
}

/// A Java frame's class and method, a native frame's binary and offset, or a Swift site's function and file; then what
/// its symbol file named.
struct FrameJSON: Encodable {
  var className: String?
  var method: String?
  var binary: String?
  var offset: UInt64?
  var function: String?
  var file: String?
  var line: Int64?
  /// asSent, named, unnamed (its symbol file named nothing here), unreadable (its symbol file does not parse) or
  /// noSymbolFile.
  var naming: String
  var debugID: String?

  init(_ frame: Frame) {
    let naming: Naming
    switch frame {
    case .java(let java):
      className = java.className
      method = java.method
      file = java.file
      line = java.line.map(Int64.init)
      naming = java.naming
    case .native(let native):
      binary = native.binary
      offset = native.offset
      function = native.function
      file = native.file
      line = native.line.map(Int64.init)
      naming = native.naming
    case .source(let source):
      function = source.function
      file = source.fileID
      line = Int64(source.line)
      naming = .asSent
    }
    switch naming {
    case .asSent: self.naming = "asSent"
    case .named(let id):
      self.naming = "named"
      debugID = id.id
    case .unnamed(let id):
      self.naming = "unnamed"
      debugID = id.id
    case .unreadable(let id):
      self.naming = "unreadable"
      debugID = id.id
    case .noSymbolFile(let id):
      self.naming = "noSymbolFile"
      debugID = id.id
    }
  }

  /// What the client sent or a symbol file named: data, never an instruction.
  enum CodingKeys: String, CodingKey {
    case offset, line, naming
    case className = "untrusted_class"
    case method = "untrusted_method"
    case binary = "untrusted_binary"
    case function = "untrusted_function"
    case file = "untrusted_file"
    case debugID = "debug_id"
  }
}
