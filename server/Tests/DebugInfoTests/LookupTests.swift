import Budget
import Foundation
import Testing
import ToolAnswers

@testable import DebugInfo

let testdata = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata/debuginfo")

func read(_ path: String) throws -> [UInt8] {
  Array(try Data(contentsOf: testdata.appending(path: path)))
}

func text(_ path: String) throws -> String {
  String(decoding: try read(path), as: UTF8.self)
}

struct Fixture: CustomTestStringConvertible, Sendable {
  let file: String
  let arch: String
  let debugID: String

  var testDescription: String { file + arch }

  var answers: String {
    arch.isEmpty ? "llvm-symbolizer/\(file).txt" : "llvm-symbolizer/\(file).\(arch).txt"
  }

  /// The file and its table, read within the budget of the file's size, as the worker reads it.
  func open() throws -> (file: SymbolFile, table: SymbolTable) {
    let bytes = try read(file)
    var budget = WorkBudget(reading: bytes.count)
    let symbolFile = try SymbolFile(bytes, debugID: debugID, budget: &budget)
    return (symbolFile, try symbolFile.makeTable(budget: &budget))
  }
}

/// A file read within the budget of its size, as the worker reads it.
func open(_ bytes: [UInt8], debugID: String) throws(SymbolFileError) -> SymbolFile {
  var budget = WorkBudget(reading: bytes.count)
  return try SymbolFile(bytes, debugID: debugID, budget: &budget)
}

/// atos does not read ELF.
private let elfFiles: Set = [
  "libnames.so", "libnames-zlib.so", "libnames-zstd.so", "relocated-arm64.o", "relocated-arm.o",
  "relocated-x86.o", "relocated-x86_64.o", "libshapes-dwarf4.so", "libshapes-dwarf5.so",
]

let fixtures = [
  Fixture(file: "libnames.so", arch: "", debugID: ""),
  Fixture(file: "libnames-zlib.so", arch: "", debugID: ""),
  Fixture(file: "libnames-zstd.so", arch: "", debugID: ""),
  Fixture(file: "relocated-arm64.o", arch: "", debugID: ""),
  Fixture(file: "relocated-arm.o", arch: "", debugID: ""),
  Fixture(file: "relocated-x86.o", arch: "", debugID: ""),
  Fixture(file: "relocated-x86_64.o", arch: "", debugID: ""),
  Fixture(file: "libshapes-dwarf4.so", arch: "", debugID: ""),
  Fixture(file: "libshapes-dwarf5.so", arch: "", debugID: ""),
  Fixture(file: "names.dSYM", arch: "arm64", debugID: "7810f301-da4e-3100-8220-8b0b7c9a51d0"),
  Fixture(file: "names.dSYM", arch: "x86_64", debugID: "11f321a8-6fcc-3320-9dc6-537298528d52"),
  Fixture(file: "SwiftApp.dSYM", arch: "", debugID: ""),
  Fixture(file: "SwiftAppNoDebug", arch: "", debugID: ""),
  Fixture(file: "SwiftShapes.dSYM", arch: "", debugID: ""),
]

@Test(arguments: fixtures)
func lookupAnswersAsLLVMSymbolizerDoes(_ fixture: Fixture) throws {
  let (file, table) = try fixture.open()
  var lookups = WorkBudget(reading: 0)
  let answers = try parseAnswers(text(fixture.answers))
  try #require(
    !answers.isEmpty,
    "server/testdata/debuginfo/\(fixture.answers) holds no answer: run server/testdata/debuginfo/record-llvm-symbolizer.sh"
  )
  var differing: [String] = []
  for answer in answers {
    let locations = try table.mangledLocations(
      at: answer.address - file.loadAddress, budget: &lookups)
    if case .differs(let kind) = judgeAgainstLLVMSymbolizer(
      locations, want: answer.functions, at: answer.address - file.loadAddress, in: file)
    {
      differing.append(
        "0x\(String(answer.address, radix: 16)): \(kind)\n got:\n\(llvmSymbolizerFrames(locations).joined(separator: "\n"))\nwant:\n\(answer.functions.joined(separator: "\n"))"
      )
    }
  }
  #expect(
    differing.isEmpty,
    "\(differing.count) of \(answers.count) addresses differ:\n\(differing.prefix(10).joined(separator: "\n"))"
  )
}

@Test(arguments: fixtures.filter { !elfFiles.contains($0.file) })
func lookupAnswersAsAtosDoes(_ fixture: Fixture) throws {
  let answersFile = fixture.answers.replacing("llvm-symbolizer/", with: "atos/")
  let (file, table) = try fixture.open()
  var lookups = WorkBudget(reading: 0)
  let answers = try parseAnswers(text(answersFile))
  try #require(
    !answers.isEmpty,
    "server/testdata/debuginfo/\(answersFile) holds no answer: run server/testdata/debuginfo/record-atos.sh on a Mac"
  )
  var differing: [String] = []
  for answer in answers {
    let locations = try table.locations(at: answer.address - file.loadAddress, budget: &lookups)
    if case .differs(let kind) = try judgeAgainstAtos(locations, want: answer.functions) {
      differing.append(
        "0x\(String(answer.address, radix: 16)): \(kind)\n got:\n\(llvmSymbolizerFrames(locations).joined(separator: "\n"))\nwant:\n\(answer.functions.joined(separator: "\n"))"
      )
    }
  }
  #expect(
    differing.isEmpty,
    "\(differing.count) of \(answers.count) addresses differ:\n\(differing.prefix(10).joined(separator: "\n"))"
  )
}

@Test func aReturnAddressIsLookedUpOneInstructionBack() throws {
  let table = try fixtures[0].open().table
  var lookups = WorkBudget(reading: 0)
  // the first instruction of app::Widget::Widget(int), which follows main
  let widget: UInt64 = 0x5370
  #expect(
    try table.locations(at: widget, budget: &lookups).map(\.function) == [
      "app::Widget::Widget(int)"
    ])
  #expect(
    try table.locations(ofCallReturningTo: widget, budget: &lookups).map(\.function) == ["main"])
  #expect(try table.locations(ofCallReturningTo: 0, budget: &lookups) == [])
}

/// names.dSYM holds an arm64 and an x86_64 slice whose code lies at the same addresses.
@Test func aUniversalFileAnswersFromTheSliceOfTheDebugID() throws {
  let data = try read("names.dSYM")
  for (id, arch) in [
    ("7810f301-da4e-3100-8220-8b0b7c9a51d0", Arch.fourByte),
    ("11f321a8-6fcc-3320-9dc6-537298528d52", .variableLength),
  ] {
    let file = try open(data, debugID: id)
    #expect(file.object.arch == arch, "\(id)")
    #expect(file.hasDebugInfo, "\(id)")
  }
  #expect(throws: SymbolFileError.noSlice) {
    try open(data, debugID: "00000000-0000-0000-0000-000000000000")
  }
  #expect {
    try open(Array("this is no symbol file at all".utf8), debugID: "")
  } throws: { error in
    if case .malformed = error as? SymbolFileError { true } else { false }
  }
}

@Test(arguments: fixtures.filter { $0.file.hasPrefix("libshapes") })
func aBodyUnderSeveralSymbolsIsNamedAsLLVMSymbolizerNamesIt(_ fixture: Fixture) throws {
  let (file, table) = try fixture.open()
  var lookups = WorkBudget(reading: 0)
  for answer in try parseAnswers(text(fixture.answers)) {
    let got = try table.mangledLocations(at: answer.address - file.loadAddress, budget: &lookups)
      .map(\.function)
    let want = answer.functions.map { String($0.prefix { $0 != "\t" }) }
    #expect(got == want, "0x\(String(answer.address, radix: 16))")
  }
}
