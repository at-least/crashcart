import Domain
import Foundation
import Testing

@testable import Blobs

func makeRoot() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: "blobs-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  return root
}

@Test func aDatedKeyNamesItsHourInUTC() {
  // 2026-12-10T21:59:00.123456Z
  let at = Timestamp(rawValue: 1_796_939_940_123_456)
  let key = BlobKey.dated(.reports, project: ProjectID(rawValue: 7), at: at, name: "b1")
  #expect(key.rawValue == "reports/7/2026/12/10/21/b1")
  let leapDay = BlobKey.dated(
    .reports, project: ProjectID(rawValue: 1), at: Timestamp(rawValue: 951_782_400_000_000),
    name: "r")
  #expect(leapDay.rawValue == "reports/1/2000/02/29/00/r")
}

@Test func theCivilDateOfEachDayMatchesFoundations() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = .gmt
  for day in stride(from: Int64(-800), to: 40_000, by: 37) {
    let date = Date(timeIntervalSince1970: Double(day * 86_400))
    let want = calendar.dateComponents([.year, .month, .day], from: date)
    let got = civilDate(daysSinceEpoch: day)
    #expect(
      [got.year, got.month, got.day] == [want.year, want.month, want.day].map { Int64($0 ?? -1) })
  }
}

@Test func aBodyIsReadAsWrittenAndLeavesNoTemporaryFile() throws {
  let blobs = Blobs(root: try makeRoot())
  let key = BlobKey(rawValue: "reports/1/2026/12/10/21/b1")
  try blobs.write(Data("first".utf8), to: key)
  try blobs.write(Data("second, longer".utf8), to: key)
  #expect(try blobs.read(key) == Data("second, longer".utf8))
  let folder = blobs.url(of: key).deletingLastPathComponent().path
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["b1"])
}

@Test func aMissingBodyThrows() throws {
  let blobs = Blobs(root: try makeRoot())
  #expect(throws: (any Error).self) { try blobs.read(BlobKey(rawValue: "reports/none")) }
}

@Test func eachDateIsTheDayItsCivilDateNames() {
  for day in stride(from: Int64(-800), to: 40_000, by: 37) {
    let date = civilDate(daysSinceEpoch: day)
    #expect(daysSinceEpoch(year: date.year, month: date.month, day: date.day) == day)
  }
}

@Test func theDaysBeforeOneAreDeletedWithEveryBodyInThem() throws {
  let blobs = Blobs(root: try makeRoot())
  let day: Int64 = 86_400_000_000
  let monday = Timestamp(rawValue: 20_000 * day + 5)
  for (at, name) in [(monday.rawValue - day, "old"), (monday.rawValue, "kept")] {
    try blobs.write(
      Data(name.utf8),
      to: .dated(.reports, project: ProjectID(rawValue: 1), at: Timestamp(rawValue: at), name: name)
    )
  }
  try blobs.write(Data(), to: BlobKey(rawValue: "reports/1/notes/x"))
  try blobs.write(Data(), to: BlobKey(rawValue: "symbols/1/elf/abc"))
  #expect(try blobs.deleteDays(before: monday.day) == 1)
  #expect(
    !blobs.exists(
      .dated(
        .reports, project: ProjectID(rawValue: 1), at: Timestamp(rawValue: monday.rawValue - day),
        name: "old")))
  #expect(blobs.exists(.dated(.reports, project: ProjectID(rawValue: 1), at: monday, name: "kept")))
  #expect(blobs.exists(BlobKey(rawValue: "reports/1/notes/x")))
  #expect(blobs.exists(BlobKey(rawValue: "symbols/1/elf/abc")))
}

@Test func aWriteThatFailsLeavesNoTemporaryFile() throws {
  let blobs = Blobs(root: try makeRoot())
  let key = BlobKey(rawValue: "symbols/1/elf/abc")
  // a folder with a file in it stands where the body goes, so the rename over it fails
  try blobs.write(Data(), to: BlobKey(rawValue: "symbols/1/elf/abc/inside"))
  #expect(throws: RenameFailed.self) { try blobs.write(Data("a symbol file".utf8), to: key) }
  let folder = blobs.url(of: key).deletingLastPathComponent().path
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder) == ["abc"])
}

@Test func theTemporaryFilesAKilledUploadLeftAreDeleted() throws {
  let blobs = Blobs(root: try makeRoot())
  try blobs.write(Data(), to: BlobKey(rawValue: "symbols/1/elf/abc"))
  try blobs.write(Data(), to: BlobKey(rawValue: "symbols/1/elf/.abc.6F1C"))
  try blobs.write(Data(), to: BlobKey(rawValue: "symbols/2/r8Mapping/.abcd1234.77AA"))
  try blobs.write(Data(), to: BlobKey(rawValue: "reports/1/2026/12/10/21/.b1.6F1C"))
  #expect(try blobs.deleteInterruptedSymbolFileWrites() == 2)
  #expect(blobs.exists(BlobKey(rawValue: "symbols/1/elf/abc")))
  #expect(!blobs.exists(BlobKey(rawValue: "symbols/1/elf/.abc.6F1C")))
  #expect(!blobs.exists(BlobKey(rawValue: "symbols/2/r8Mapping/.abcd1234.77AA")))
  // a dated body's goes with its day
  #expect(blobs.exists(BlobKey(rawValue: "reports/1/2026/12/10/21/.b1.6F1C")))
  #expect(try Blobs(root: try makeRoot()).deleteInterruptedSymbolFileWrites() == 0)
}

@Test func theSweepLeavesNoEmptyMonthOrYear() throws {
  let blobs = Blobs(root: try makeRoot())
  let day: Int64 = 86_400_000_000
  let project = ProjectID(rawValue: 1)
  // 2024-10-04: the last day of November 2024, and the first two of December, come 57, 58 and 59 days later
  let start = 20_000 * day
  for (offset, name) in [(-400, "last-year"), (57, "november"), (58, "december"), (59, "kept")] {
    try blobs.write(
      Data(),
      to: .dated(
        .reports, project: project, at: Timestamp(rawValue: start + Int64(offset) * day), name: name
      ))
  }
  #expect(try blobs.deleteDays(before: 20_059) == 3)
  let folder = blobs.root.appending(path: "reports/1")
  #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["2024"])
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "2024").path) == [
      "12"
    ])
}

@Test func aTimeBeforeTheEpochIsDatedTheHourItFallsIn() {
  // 1969-12-31T23:59:59.999999Z, the day `Timestamp.day` names -1
  let key = BlobKey.dated(
    .reports, project: ProjectID(rawValue: 7), at: Timestamp(rawValue: -1), name: "b1")
  #expect(key.rawValue == "reports/7/1969/12/31/23/b1")
}
