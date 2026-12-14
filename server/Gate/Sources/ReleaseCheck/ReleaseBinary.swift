import Foundation
import GateRun

// What is read of the release binary and of its server's journal, from what the tools and the server print.

/// The paths of the libraries `ldd` found for a binary; a library it did not find is refused.
public func libraries(inLdd text: String) throws -> [String] {
  if text.contains("not found") {
    throw Refused("the binary needs a library this machine lacks:\n\(text)")
  }
  return text.matches(of: /=> (\/\S+)/).map { String($0.1) }
}

/// Refuses a binary whose `objdump -T` names a glibc symbol newer than Debian 13's glibc, the box's: one built where
/// glibc is newer may need a symbol the box lacks.
public func refuseNewerGlibc(inObjdump text: String) throws {
  let debian13 = [2, 41]
  let needed = text.matches(of: /GLIBC_([0-9.]+)/).map {
    $0.1.split(separator: ".").compactMap { Int($0) }
  }
  guard let newest = needed.max(by: { $0.lexicographicallyPrecedes($1) }) else {
    throw Refused("objdump -T names no glibc symbol: it read no binary")
  }
  guard !debian13.lexicographicallyPrecedes(newest) else {
    throw Refused(
      "the binary needs GLIBC_\(newest.map(String.init).joined(separator: ".")), newer than Debian 13's 2.41"
    )
  }
}

/// A line the server wrote to its standard output, a JSON object.
public struct JournalLine: Decodable {
  public var level: String
  public var msg: String
  public var version: String?
  public var port: Int?
  public var reports: Int?
}

/// The whole lines of a journal's text: what follows its last newline is still being written.
public func journalLines(_ text: String) throws -> [JournalLine] {
  try text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { line in
    do {
      return try JSONDecoder().decode(JournalLine.self, from: Data(line.utf8))
    } catch {
      throw Refused("the journal holds a line that is no JSON line of the server's: \(line)")
    }
  }
}

/// Refuses a journal with an error line, but for the getMe that got no answer: the smoke run gives Telegram none.
public func refuseErrors(inJournal text: String) throws {
  let errors = try journalLines(text).filter {
    $0.level == "error" && $0.msg != "telegram: getMe failed"
  }
  guard errors.isEmpty else {
    throw Refused("the journal has an error line, \(errors.map(\.msg)):\n\(text)")
  }
}
