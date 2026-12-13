public import Blobs
import Crypto
import Domain
import Foundation
public import Store

/// What the surfaces call: HTTP's routes and the CLI's admin commands, each with values in and values out.
public struct Service: Sendable {
  let store: Store
  let blobs: Blobs

  public init(store: Store, blobs: Blobs) {
    self.store = store
    self.blobs = blobs
  }

  /// Ends the use of the database: its file alone then holds every write.
  public func close() async {
    await store.close()
  }

  /// The reports waiting for the worker, and those whose read failed, read in a write transaction that writes
  /// nothing: `/health` answers only when the writer does, which a reader's snapshot would not show.
  public func backlog() async throws -> (waiting: Int, failed: Int) {
    try await store.write { tx in (try tx.read.waitingReports(), try tx.read.failedReports()) }
  }
}

/// 32 random bytes as lowercase hex: an ingest key or an API token.
func makeSecret() -> String {
  var generator = SystemRandomNumberGenerator()
  return lowercaseHex((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
}

/// A token is stored by its SHA-256, so the database never holds one that works.
func tokenHash(_ secret: String) -> Data {
  Data(SHA256.hash(data: Data(secret.utf8)))
}
