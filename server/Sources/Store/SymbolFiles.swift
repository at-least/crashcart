public import Domain
import OneSQLite

extension WriteTx {
  /// Stores where a symbol file's body is, replacing an earlier upload of the same id.
  public func upsertSymbolFile(
    project: ProjectID, debugID: DebugID, blobKey: String, at now: Timestamp
  ) throws {
    try db.execute(
      """
      INSERT INTO symbol_files (project_id, debug_id, kind, blob_key, uploaded_at)
      VALUES (\(project.rawValue), \(debugID.id), \(debugID.kind.rawValue), \(blobKey), \(now.rawValue))
      ON CONFLICT DO UPDATE SET
      blob_key = excluded.blob_key, uploaded_at = excluded.uploaded_at
      """)
  }
}
