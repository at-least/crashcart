import Budget
import Domain
import Foundation
import Symbolicate
import Testing

let testdata = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata")

func read(_ path: String) throws -> [UInt8] {
  Array(try Data(contentsOf: testdata.appending(path: path)))
}

/// `identify` within the budget of the file's size, as the upload reads it.
func identified(_ data: [UInt8]) throws(UploadRefusal) -> [DebugID] {
  var budget = WorkBudget(reading: data.count)
  return try identify(data, budget: &budget)
}

let mapID = "5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5"

@Test func eachKindIsFoundByTheIDInside() throws {
  let mapping =
    Array("# compiler: R8\n# pg_map_id: \(mapID)\n".utf8) + (try read("symbolicate/mapping.txt"))
  #expect(try identified(mapping) == [DebugID(kind: .r8Mapping, id: mapID)])
  #expect(
    try identified(read("symbolicate/libcrasher.so")) == [
      DebugID(kind: .elf, id: "ebd996d6f8168c0919d9d8c41867b9bf28f72a65")
    ])
  #expect(
    try identified(read("ios/MXProbe.dwarf")) == [
      DebugID(kind: .machO, id: "3aa44474-dc71-3f3c-aded-94c8db9fbbbb")
    ])
  #expect(
    try identified(read("debuginfo/names.dSYM")).map(\.id) == [
      "11f321a8-6fcc-3320-9dc6-537298528d52", "7810f301-da4e-3100-8220-8b0b7c9a51d0",
    ])
}

@Test func aFileNothingInAnAppWouldNameIsRefused() throws {
  #expect(throws: UploadRefusal.noMapID) { try identified(read("symbolicate/mapping.txt")) }
  #expect(throws: UploadRefusal.noMapID) { try identified([]) }
  #expect(throws: UploadRefusal.noBuildID) { try identified(read("debuginfo/relocated-x86.o")) }
  #expect(
    throws: UploadRefusal.strippedMachO(uuid: "591ffc3f-d090-3dbd-84b3-6b0fd9dbbb11")
  ) { try identified(read("debuginfo/SwiftAppNoDebug")) }
  #expect {
    try identified(Array(try read("symbolicate/libcrasher.so").prefix(64)))
  } throws: { error in
    if case .malformed = error as? UploadRefusal { true } else { false }
  }
}

/// A universal header naming no slice answers for no id: storing it would answer 200 for a file that names nothing.
@Test func aUniversalFileOfNoSliceIsRefused() throws {
  #expect {
    try identified([0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x00])
  } throws: { error in
    if case .malformed = error as? UploadRefusal { true } else { false }
  }
}

@Test func aStrippedLibraryIsRefused() throws {
  var library = try read("symbolicate/libcrasher.so")
  let name = Array(".debug_info".utf8)
  let at = try #require(
    library.indices.first { library[$0...].starts(with: name) },
    "libcrasher.so names no .debug_info")
  library[at + 1] = UInt8(ascii: "x")
  #expect(throws: UploadRefusal.strippedELF(buildID: "ebd996d6f8168c0919d9d8c41867b9bf28f72a65")) {
    try identified(library)
  }
}

@Test func aFileCostingMoreThanItsBudgetIsRefused() throws {
  for file in ["symbolicate/libcrasher.so", "ios/MXProbe.dwarf", "symbolicate/mapping.txt"] {
    var budget = WorkBudget(bytes: 0, steps: 0)
    let bytes = try read(file)
    #expect("\(file)") {
      try identify(bytes, budget: &budget)
    } throws: { error in
      if case .tooMuchWork = error as? UploadRefusal { true } else { false }
    }
  }
}
