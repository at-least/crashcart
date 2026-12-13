public import Foundation

/// The one JSONEncoder of the SDK and the server: keys sorted, so output never follows a Dictionary's seeded order, and
/// `/` written bare, so a path or a URL the server stores reads as it was written.
public func makeJSONEncoder() -> JSONEncoder {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return encoder
}

/// The most bytes a batch holds: the SDKs delete their oldest batches past it before sending, and ingest refuses a
/// body past it.
public let batchLimitBytes = 5 << 20
