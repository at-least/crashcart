import Foundation
import VigilWire

/// An operation's trace and span: 32 and 16 lowercase hex digits, never all zero (W3C).
struct SpanIDs: Equatable, Sendable {
  var traceID: String
  var spanID: String

  /// The W3C header: version 00, the ids, and the flags, `01` for a sampled launch.
  func traceparent(sampled: Bool) -> String {
    "00-\(traceID)-\(spanID)-\(sampled ? "01" : "00")"
  }

  static func random() -> SpanIDs {
    SpanIDs(traceID: hex(bytes: 16), spanID: hex(bytes: 8))
  }

  private static func hex(bytes count: Int) -> String {
    var bytes: [UInt8]
    repeat {
      bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max) }
    } while bytes.allSatisfy { $0 == 0 }
    return bytes.map { zeroPadded($0, to: 2, radix: 16) }.joined()
  }
}

/// vigil's `tracestate` entry for a launch sampled at `rate` by the settings vigil answered: the app's service, which
/// is its platform, and the rate as `Sampling.rateText` writes it.
func tracestate(rate: Double) -> String {
  "vigil=s:ios;r:\(Sampling.rateText(rate))"
}

/// An operation begun and not yet ended, as `operations.running` keeps it: a launch that dies before its end leaves it
/// there, and the next launch records it as `failed("not ended")`.
struct Begun: Codable, Equatable, Sendable {
  var name: String
  var traceID: String
  var spanID: String
  /// When it began, in milliseconds since 1970.
  var startMs: Int64
  var attributes: [API.Attribute]

  /// The record vigil takes: an app's operation is a root, as no request reaches an app.
  func record(_ outcome: Vigil.Outcome, durationMs: Int64, count: Int) -> API.Operation {
    let reason: String? =
      switch outcome {
      case .ok: nil
      case .failed(let reason): cutBytes(reason, to: maxValueBytes)
      }
    return API.Operation(
      name: name, traceID: traceID, spanID: spanID,
      start: Date(timeIntervalSince1970: Double(startMs) / 1000),
      // vigil refuses a negative duration
      durationMs: max(0, durationMs),
      outcome: reason == nil ? .ok : .failed, reason: reason, attributes: attributes, count: count)
  }
}

/// Whether `operation` is a problem, which a launch outside the sample sends: a failure, or a run past its name's
/// budget in `budgets` (vigil's test, `>`); with no settings, a failure alone.
func isProblem(_ operation: API.Operation, budgets: [String: Int64]?) -> Bool {
  if operation.outcome == .failed { return true }
  guard let budget = budgets?[operation.name] else { return false }
  return operation.durationMs > budget
}

/// The app's attributes, the first `maxAttributes` ordered by their keys' scalars as sent, unnormalized, as the Kotlin
/// SDK orders them (a Swift dictionary gives its pairs in another order in each process, and String's `<` orders
/// canonically equivalent keys alike), each key and value cut to the bytes vigil takes: a line or an operation stays
/// far under a batch's cap.
func attributes(of pairs: [String: String]) -> [API.Attribute] {
  pairs.sorted { $0.key.unicodeScalars.lexicographicallyPrecedes($1.key.unicodeScalars) }
    .prefix(maxAttributes).map {
      API.Attribute(
        key: cutBytes($0.key, to: maxNameBytes), value: cutBytes($0.value, to: maxValueBytes))
    }
}

/// `text` cut to at most `limit` bytes of UTF-8, at a code point's start, as the Kotlin SDK cuts: a cut at a
/// character's would leave "" of a name that is one long character, refused as empty.
func cutBytes(_ text: String, to limit: Int) -> String {
  guard text.utf8.count > limit else { return text }
  var bytes = 0
  var kept = String.UnicodeScalarView()
  for scalar in text.unicodeScalars {
    let size = String(scalar).utf8.count
    if bytes + size > limit { break }
    bytes += size
    kept.append(scalar)
  }
  return String(kept)
}

/// The most attributes a line or an operation keeps: a guess, measured on no app.
let maxAttributes = 32

/// The most bytes of an operation's name or an attribute's key: a guess, measured on no app.
let maxNameBytes = 128

/// The most bytes of an attribute's value or a failure's reason: a guess, measured on no app.
let maxValueBytes = 1_024
