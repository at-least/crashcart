import Foundation
import OneSQLite

/// The columns of a type of ours: an id, a time or an enum by its raw value, anything else by its JSON.
extension SQLiteRow {
  func raw<T: RawRepresentable>(_ column: String) throws -> T where T.RawValue == Int64 {
    try known(T(rawValue: try self[column]), column)
  }

  func raw<T: RawRepresentable>(_ column: String) throws -> T where T.RawValue == String {
    try known(T(rawValue: try self[column]), column)
  }

  /// Nil for NULL.
  func rawIfAny<T: RawRepresentable>(_ column: String) throws -> T? where T.RawValue == Int64 {
    try (self[column] as Int64?) == nil ? nil : raw(column)
  }

  func json<T: Decodable>(_ column: String) throws -> T {
    try decoded(T.self, try self[column])
  }

  /// Nil for NULL.
  func jsonIfAny<T: Decodable>(_ column: String) throws -> T? {
    try (self[column] as String?).map { try decoded(T.self, $0) }
  }

  private func known<T>(_ value: T?, _ column: String) throws -> T {
    guard let value else {
      throw StoreError.unknownValue(column: column, type: "\(T.self)")
    }
    return value
  }
}

func decoded<T: Decodable>(_ type: T.Type, _ stored: String) throws -> T {
  try JSONDecoder().decode(type, from: Data(stored.utf8))
}
