import Blobs
public import Domain
import Foundation
import Store

extension Service {
  public func project(slug: String) async throws -> Project? {
    try await store.read { tx in try tx.project(slug: slug) }
  }

  /// Deletes what an upload killed midway left on the disk, answering how many files; only `serve` calls it, at its
  /// start, as an admin command runs beside a serve whose upload may be in flight.
  public func deleteInterruptedUploads() throws -> Int {
    try blobs.deleteInterruptedSymbolFileWrites()
  }

  /// Stores a symbol file under each id read from inside it, replacing an earlier upload of that id. The bodies are
  /// written before the rows, so a row never names a body that is not whole.
  public func storeSymbolFile(_ data: [UInt8], ids: [DebugID], project: ProjectID, now: Timestamp)
    async throws
  {
    for id in ids {
      try blobs.write(data, to: .symbolFile(id, project: project))
    }
    try await store.write { tx in
      for id in ids {
        try tx.upsertSymbolFile(
          project: project, debugID: id, blobKey: BlobKey.symbolFile(id, project: project).rawValue,
          at: now)
      }
    }
  }
}
