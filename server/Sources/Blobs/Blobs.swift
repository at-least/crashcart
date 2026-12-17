public import Domain
public import Foundation

/// Where a body lives, relative to `BLOB_DIR`.
public struct BlobKey: RawRepresentable, Hashable, Sendable, Codable {
  public var rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  /// `<kind>/<project>/YYYY/MM/DD/HH/<name>` in UTC, so the sweep deletes a day as one directory.
  public static func dated(_ kind: DatedBody, project: ProjectID, at time: Timestamp, name: String)
    -> BlobKey
  {
    let seconds = time.rawValue.floorDivided(by: 1_000_000)
    let (year, month, day) = civilDate(daysSinceEpoch: seconds.floorDivided(by: 86_400))
    let hour = seconds.floorModulo(86_400) / 3_600
    let path = "\(year)/\(twoDigits(month))/\(twoDigits(day))/\(twoDigits(hour))"
    return BlobKey(rawValue: "\(kind.rawValue)/\(project.rawValue)/\(path)/\(name)")
  }

  public static func symbolFile(_ debugID: DebugID, project: ProjectID) -> BlobKey {
    BlobKey(rawValue: "symbols/\(project.rawValue)/\(debugID.kind.rawValue)/\(debugID.id)")
  }
}

private func twoDigits(_ value: Int64) -> String {
  value < 10 ? "0\(value)" : "\(value)"
}

/// The proleptic Gregorian date of a day counted from 1970-01-01 (Howard Hinnant's `civil_from_days`).
func civilDate(daysSinceEpoch days: Int64) -> (year: Int64, month: Int64, day: Int64) {
  let shifted = days + 719_468
  let era = shifted.floorDivided(by: 146_097)
  let dayOfEra = shifted - era * 146_097
  let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
  let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
  let monthIndex = (5 * dayOfYear + 2) / 153
  let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
  let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
  return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
}

/// The day counted from 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's `days_from_civil`).
func daysSinceEpoch(year: Int64, month: Int64, day: Int64) -> Int64 {
  let shiftedYear = month <= 2 ? year - 1 : year
  let era = shiftedYear.floorDivided(by: 400)
  let yearOfEra = shiftedYear - era * 400
  let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
  return era * 146_097 + dayOfEra - 719_468
}

extension Int64 {
  fileprivate func floorModulo(_ divisor: Int64) -> Int64 {
    self - floorDivided(by: divisor) * divisor
  }
}

/// The bodies kept by the hour.
public enum DatedBody: String, Sendable, CaseIterable {
  case reports
}

public struct RenameFailed: Error {
  public var path: String
  public var errno: Int32
}

/// The files under `BLOB_DIR`.
public struct Blobs: Sendable {
  public let root: URL

  public init(root: URL) {
    self.root = root
  }

  func url(of key: BlobKey) -> URL {
    root.appending(path: key.rawValue)
  }

  /// Writes a temporary file, flushes it to the disk and renames it over the key, so a crash never leaves a short
  /// body under it.
  public func write(_ bytes: some DataProtocol, to key: BlobKey) throws {
    let target = url(of: key)
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    let temporary = target.deletingLastPathComponent().appending(
      path: ".\(target.lastPathComponent).\(UUID().uuidString)")
    try Data().write(to: temporary)
    do {
      // written from the caller's bytes as they are: a symbol file of 500 MiB is not copied into a Data first
      let handle = try FileHandle(forWritingTo: temporary)
      try handle.write(contentsOf: bytes)
      try handle.synchronize()
      try handle.close()
      guard unsafe rename(temporary.path, target.path) == 0 else {
        throw RenameFailed(path: target.path, errno: errno)
      }
    } catch {
      // a full disk stays full while a body that never got its name lies there
      try? FileManager.default.removeItem(at: temporary)
      throw error
    }
  }

  /// Writes and deletes a file in the root, throwing where a body could not be written: a root that does not exist
  /// is one.
  public func checkWritable() throws {
    let probe = root.appending(path: ".writable.\(UUID().uuidString)")
    try Data().write(to: probe)
    try FileManager.default.removeItem(at: probe)
  }

  /// Deletes the temporary files a write killed midway left under `symbols/`, answering how many: nothing else
  /// deletes there, where a dated body's goes with its day. Only `serve` at its start may call it, as another
  /// process's upload in flight has one.
  public func deleteInterruptedSymbolFileWrites() throws -> Int {
    var deleted = 0
    let symbols = root.appending(path: "symbols")
    for project in try names(in: symbols) {
      for kind in try names(in: symbols.appending(path: project)) {
        let folder = symbols.appending(path: "\(project)/\(kind)")
        for name in try names(in: folder) where name.hasPrefix(".") {
          try FileManager.default.removeItem(at: folder.appending(path: name))
          deleted += 1
        }
      }
    }
    return deleted
  }

  public func read(_ key: BlobKey) throws -> Data {
    try Data(contentsOf: url(of: key))
  }

  public func exists(_ key: BlobKey) -> Bool {
    FileManager.default.fileExists(atPath: url(of: key).path)
  }

  public func delete(_ key: BlobKey) throws {
    try FileManager.default.removeItem(at: url(of: key))
  }

  /// Deletes the dated bodies' directories (`<kind>/<project>/YYYY/MM/DD`) of the days before `day`, days since the
  /// epoch in UTC, answering how many it deleted; a name that is no date is left alone.
  public func deleteDays(before day: Int64) throws -> Int {
    var deleted = 0
    for kind in DatedBody.allCases {
      for project in try names(in: root.appending(path: kind.rawValue)) {
        let projectFolder = root.appending(path: "\(kind.rawValue)/\(project)")
        for year in try names(in: projectFolder) {
          var deletedOfYear = 0
          for month in try names(in: projectFolder.appending(path: year)) {
            var deletedOfMonth = 0
            for date in try names(in: projectFolder.appending(path: "\(year)/\(month)")) {
              guard let y = Int64(year), let m = Int64(month), let d = Int64(date),
                (1...12).contains(m), (1...31).contains(d), (0...9_999).contains(y),
                daysSinceEpoch(year: y, month: m, day: d) < day
              else { continue }
              try FileManager.default.removeItem(
                at: projectFolder.appending(path: "\(year)/\(month)/\(date)"))
              deletedOfMonth += 1
            }
            deleted += deletedOfMonth
            deletedOfYear += deletedOfMonth
            if deletedOfMonth > 0 {
              try removeIfEmpty(projectFolder.appending(path: "\(year)/\(month)"))
            }
          }
          if deletedOfYear > 0 {
            try removeIfEmpty(projectFolder.appending(path: year))
          }
        }
      }
    }
    return deleted
  }

  /// Removes a month's or a year's folder the sweep emptied, so the folders do not outnumber the days kept.
  private func removeIfEmpty(_ folder: URL) throws {
    if try names(in: folder).isEmpty {
      try FileManager.default.removeItem(at: folder)
    }
  }

  /// The names in a folder, sorted; none when it does not exist.
  private func names(in folder: URL) throws -> [String] {
    var isFolder: ObjCBool = false
    guard unsafe FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder),
      isFolder.boolValue
    else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
  }
}
