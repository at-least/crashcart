import Domain
import Foundation
import OneDB
import Synchronization

/// The SQLite file, the one way to it: a write is one transaction (`write`), a read one snapshot (`read`).
public final class Store: Sendable {
  private let database: SQLiteDatabase
  /// The tests' lever on a database that fails under a running server: while a file is at this path, every write
  /// throws `StoreError.failingByLever` before it reaches SQLite, and every read too unless the file's text is
  /// `writes`, a writer that fails beside readers that answer.
  private let failingWhileFileAt: String?
  private let writesBegun = Mutex(0)

  /// Opens the database `make` made at `path`.
  public init(path: String, failingWhileFileAt: String? = nil) async throws {
    self.failingWhileFileAt = failingWhileFileAt
    do {
      database = try SQLiteDatabase(path: path)
    } catch .cannotOpen(_, let failure) where failure.code == notADatabaseCode {
      throw StoreError.notADatabase
    }
    do {
      let version = try await database.read { tx in try tx.value("PRAGMA user_version") ?? 0 }
      guard version == schemaVersion else { throw StoreError.otherSchema(version: version) }
    } catch {
      await database.close()
      throw error
    }
  }

  /// Makes a database at `path`, where no file is; one that fails leaves no file, and a file already there is never
  /// touched, so of two processes making one the second is refused.
  public static func make(at path: String) async throws {
    let made = open(path, O_CREAT | O_EXCL | O_RDWR, 0o640)
    guard made >= 0 else {
      throw StoreError.fileNotMade(String(cString: strerror(errno)))
    }
    _ = Foundation.close(made)
    do {
      let database = try SQLiteDatabase(path: path)
      do {
        try await database.write { tx in
          for statement in schema {
            try tx.execute(statement)
          }
          try tx.execute("PRAGMA user_version = \(literal: schemaVersion)")
        }
      } catch {
        await database.close()
        throw error
      }
      await database.close()
    } catch {
      for file in [path, path + "-wal", path + "-shm"] {
        unlink(file)
      }
      throw error
    }
  }

  /// Returns once the calls already made have run and the file alone is the whole database: without it the last writes
  /// are left in the `-wal` file beside it, for the next open to read.
  public func close() async {
    await database.close()
  }

  /// Runs `body` in one write transaction, committed when it returns and rolled back when it throws. Its closure is
  /// synchronous, so nothing in it waits on the network while it holds the writer.
  public func write<T: Sendable>(_ body: @Sendable (WriteTx) throws -> T) async throws -> T {
    try await waitWhileHeld()
    try failByLever(reading: false)
    return try await database.write { tx in try body(WriteTx(db: tx)) }
  }

  /// What DATABASE_FAILS_WHILE's file says while it is there: `writes` fails the writes alone, `late` no read or
  /// write but answers a read with a time limit as one that ran past it, `crowded` the same as one no reader was free
  /// for, `held <n>` none but keeps each write after
  /// the store's first n waiting until the file says otherwise or its task is cancelled, and any other text fails
  /// every one.
  private var leverText: String? {
    guard let failingWhileFileAt,
      let text = try? String(contentsOfFile: failingWhileFileAt, encoding: .utf8)
    else { return nil }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func waitWhileHeld() async throws {
    let write = writesBegun.withLock { begun in
      begun += 1
      return begun
    }
    while let text = leverText, text.hasPrefix("held "), let free = Int(text.dropFirst(5)),
      write > free
    {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func failByLever(reading: Bool) throws {
    guard let failingWhileFileAt, let text = leverText, !["late", "crowded"].contains(text),
      !text.hasPrefix("held ")
    else { return }
    if !reading || text != "writes" {
      throw StoreError.failingByLever(path: failingWhileFileAt)
    }
  }

  /// Runs `body` on a snapshot, beside the writer.
  public func read<T: Sendable>(_ body: @Sendable (ReadTx) throws -> T) async throws -> T {
    try failByLever(reading: true)
    return try await database.read { tx in try body(ReadTx(db: tx)) }
  }

  /// Runs `body` on a snapshot, interrupted past `limit`, counted from the call: an agent's question that would hold a
  /// reader for long is refused with `StoreError.timedOut`, and one no reader was free for with `.noReader`.
  public func read<T: Sendable>(
    within limit: Duration, _ body: @Sendable (ReadTx) throws -> T
  ) async throws -> T {
    switch leverText {
    case "late": throw StoreError.timedOut(limit)
    case "crowded": throw StoreError.noReader(waited: limit)
    default: break
    }
    try failByLever(reading: true)
    do {
      return try await database.read(within: limit) { tx in try body(ReadTx(db: tx)) }
    } catch SQLiteError.timedOut(let sql, _) {
      throw sql == nil ? StoreError.noReader(waited: limit) : .timedOut(limit)
    }
  }

  /// The `columns` of each row of a query, each value as its storage class and its text (`INTEGER 7`), for tests that
  /// pin the stored format.
  func storedValues(_ columns: [String], _ sql: SQL) async throws -> [[String]] {
    try await database.read { tx in
      try tx.rows(sql).map { row in
        try columns.map { column in
          switch try row[column] as SQLiteValue {
          case .null: "NULL"
          case .integer(let number): "INTEGER \(number)"
          case .real(let number): "REAL \(number)"
          case .text(let text): "TEXT \(text)"
          case .blob(let bytes): "BLOB \(bytes.count) bytes"
          }
        }
      }
    }
  }

  /// Every column of every table, for the test that holds hazard 7's allow-list.
  public func columns() async throws -> [SchemaColumn] {
    try await database.read { tx in
      try tx.rows(
        """
        SELECT made.name AS "table", held.name, held.type
        FROM sqlite_schema AS made, pragma_table_info(made.name) AS held
        WHERE made.type = 'table' AND made.name NOT LIKE 'sqlite_%' ORDER BY made.name, held.cid
        """
      ).map {
        SchemaColumn(table: try $0["table"], name: try $0["name"], declaredType: try $0["type"])
      }
    }
  }
}

/// SQLITE_NOTADB.
private let notADatabaseCode: Int32 = 26

public struct SchemaColumn: Hashable, Sendable {
  public var table: String
  public var name: String
  public var declaredType: String
}

/// A write transaction: only `Store.write` makes one, and it is not Sendable, so it stays in its closure.
public struct WriteTx {
  let db: SQLiteWriteTx

  /// The reads, inside this transaction.
  public var read: ReadTx { ReadTx(db: db) }
}

/// A read on one snapshot: only `Store.read` and a `WriteTx` make one.
public struct ReadTx {
  let db: SQLiteReadTx

  /// The one integer a query answers, for tests.
  func count(_ sql: SQL) throws -> Int {
    try db.value(sql) ?? 0
  }
}
