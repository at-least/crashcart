import Budget
import DebugInfo
import Testing

/// `SymbolFile.slices` within the budget of the file's size, as the upload reads it.
func slices(of bytes: [UInt8]) throws(SymbolFileError) -> [SymbolFileSlice]? {
  var budget = WorkBudget(reading: bytes.count)
  return try SymbolFile.slices(of: bytes, budget: &budget)
}

@Test func aSymbolFileIsNamedByTheIDsInside() throws {
  #expect(
    try slices(of: read("libnames.so")) == [
      SymbolFileSlice(
        format: .elf, debugID: "349faef48235161e0e12c85e4af35a66877e8485", hasDebugInfo: true)
    ])
  #expect(
    try slices(of: read("names.dSYM")) == [
      SymbolFileSlice(
        format: .machO, debugID: "11f321a8-6fcc-3320-9dc6-537298528d52", hasDebugInfo: true),
      SymbolFileSlice(
        format: .machO, debugID: "7810f301-da4e-3100-8220-8b0b7c9a51d0", hasDebugInfo: true),
    ])
  let noDebug = try #require(try slices(of: read("SwiftAppNoDebug")))
  #expect(noDebug.map(\.hasDebugInfo) == [false])
  #expect(noDebug.map(\.format) == [.machO])
}

@Test func anObjectFileWithoutABuildIDHasNoID() throws {
  #expect(try slices(of: read("relocated-arm64.o")).map { $0.map(\.debugID) } == [nil])
}

@Test func bytesOfNeitherFormatAreNoObject() throws {
  #expect(try slices(of: Array("# compiler: R8\n".utf8)) == nil)
  #expect(try slices(of: []) == nil)
}

@Test func aCutObjectIsRefused() throws {
  let cut = Array(try read("libnames.so").prefix(100))
  #expect(throws: SymbolFileError.self) { try slices(of: cut) }
}
