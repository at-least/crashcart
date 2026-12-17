import Budget
import Domain
import Foundation
import Reports
import Testing
import VigilWire

@testable import Symbolicate

let crasher = DebugID(kind: .elf, id: "ebd996d6f8168c0919d9d8c41867b9bf28f72a65")
let mxProbe = DebugID(kind: .machO, id: "3aa44474-dc71-3f3c-aded-94c8db9fbbbb")

/// `Reports.read` within the budget of the body's size, as the worker reads it.
func readReport(_ kind: ReportKind, body: Data) throws(Unresolved) -> SentReport {
  var budget = WorkBudget(reading: body.count)
  return try Reports.read(kind, body: body, budget: &budget)
}

/// `symbolicate` within a budget a small report has, as the worker reads it.
func resolve(_ report: SentReport, files: [DebugID: [UInt8]]) throws(Unresolved) -> Resolved {
  var budget = WorkBudget(reading: 0)
  return try symbolicate(report, files: files, budget: &budget, sharing: maxBytes)
}

func diagnostic() throws -> SentReport {
  try readReport(.metricKitDiagnostic, body: Data(read("ios/crash-diagnostic.json")))
}

func exitBody(reason: Int32, trace: [UInt8]? = nil, javaStackTrace: String? = nil) throws -> Data {
  try OneRPCWire.encoder.encode(
    AndroidExit(
      releaseVersion: nil, releaseBuild: nil, reason: reason, status: 0, importance: 100,
      pssKB: 0, rssKB: 0, atMilliseconds: 0, description: nil, processName: "app", pid: 1,
      trace: trace.map { Data($0) }, javaStackTrace: javaStackTrace))
}

func nativeFrames(_ resolved: Resolved) -> [NativeFrame] {
  resolved.exceptions.flatMap(\.frames).compactMap {
    if case .native(let frame) = $0 { frame } else { nil }
  }
}

@Test func aDiagnosticsAppFramesAreNamedByItsDSYM() throws {
  let report = try diagnostic()
  #expect(debugIDs(of: report) { $0 == "MXProbe" } == [mxProbe])
  // a platform's binary is no file to read, whatever was uploaded under its id
  #expect(debugIDs(of: report) { _ in false } == [])
  let resolved = try resolve(report, files: [mxProbe: try read("ios/MXProbe.dwarf")])
  let frames = nativeFrames(resolved).filter { $0.binary == "MXProbe" }
  #expect(frames.first?.function == "writeThroughNull()")
  #expect(frames.last?.function == "main")
  #expect(frames.first?.file?.hasSuffix("main.swift") == true)
  #expect(frames.first?.line == 17)
  #expect(frames.allSatisfy { $0.naming == .named(by: mxProbe) })
  let namings = Namings(resolved)
  #expect(namings.unnamed == 0)
  #expect(namings.noSymbolFile == nativeFrames(resolved).count - frames.count)
}

/// A report's symbol files and their parsing share one allowance of bytes, so a report naming many large files cannot
/// hold more than it: a file parsed once the others spent it names no frame.
@Test func aReportsSymbolFilesShareOneAllowanceOfBytes() throws {
  let report = try readReport(
    .androidExit, body: exitBody(reason: 5, trace: read("android/tombstone.pb")))
  let library = try read("symbolicate/libcrasher.so")
  func named(sharing: Int) throws -> Int {
    var budget = WorkBudget(reading: 0)
    let resolved = try symbolicate(
      report, files: [crasher: library], budget: &budget, sharing: sharing)
    return Namings(resolved).named
  }
  #expect(try named(sharing: maxBytes) == 2)
  // the file alone, with nothing left to parse it with
  #expect(try named(sharing: library.count) == 0)
}

/// Symbol files that hold more bytes together than the report's allowance leave it tooMuchWork, as files past
/// `maxBytes` (1.5 GiB) do in the worker: the allowance is the entry's parameter, so a byte past it is a small test.
@Test func symbolFilesPastTheAllowanceTogetherLeaveTheReportTooMuchWork() throws {
  let report = try readReport(
    .androidExit, body: exitBody(reason: 5, trace: read("android/tombstone.pb")))
  let library = try read("symbolicate/libcrasher.so")
  let other = DebugID(kind: .elf, id: "00112233445566778899aabbccddeeff00112233")
  let files = [crasher: library, other: [UInt8](repeating: 0, count: 10)]
  var budget = WorkBudget(reading: 0)
  #expect(throws: Unresolved.tooMuchWork) {
    _ = try symbolicate(
      report, files: files, budget: &budget, sharing: library.count + 9)
  }
  var within = WorkBudget(reading: 0)
  let resolved = try symbolicate(
    report, files: files, budget: &within, sharing: library.count + 10)
  #expect(Namings(resolved).named == 0)
}

@Test func aFrameWhoseFileNamesNothingIsUnnamed() throws {
  let resolved = try resolve(
    try diagnostic(), files: [mxProbe: try read("symbolicate/libcrasher.so")])
  #expect(Namings(resolved).named == 0)
  #expect(Namings(resolved).unnamed == 3)
  #expect(nativeFrames(resolved).first?.naming == .unnamed(mxProbe))
}

@Test func aTombstonesLibraryFramesAreNamedByItsLibrary() throws {
  let report = try readReport(
    .androidExit, body: exitBody(reason: 5, trace: read("android/tombstone.pb")))
  let resolved = try resolve(report, files: [crasher: try read("symbolicate/libcrasher.so")])
  let frames = nativeFrames(resolved).filter { $0.naming == .named(by: crasher) }
  #expect(
    frames.map(\.function) == [
      "write_through_null", "Java_app_crashcart_e2e_MainActivity_crashNative",
    ])
  #expect(frames.map(\.line) == [6, 10])
  #expect(frames.first?.file?.hasSuffix("jni/crasher.c") == true)
  #expect(
    nativeFrames(resolved).last?.naming
      == .noSymbolFile(
        DebugID(kind: .elf, id: "e4c2202f7e80276bcdbfa046249d896342205aa9")))
  #expect(nativeFrames(resolved)[4].naming == .asSent)
  #expect(nativeFrames(resolved)[4].function == "app.crashcart.e2e.MainActivity.onCreate")
}

@Test func aJavaStackIsRetracedByTheMappingItsFramesName() throws {
  let id = "5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5"
  let mapping = Array("# pg_map_id: \(id)\n".utf8) + (try read("symbolicate/mapping.txt"))
  let stack = """
    a.b.e: empty
    \tat a.b.c.b(r8-map-id-\(id):13)
    \tat a.d.x(r8-map-id-\(id):5)
    \tat java.lang.Thread.run(Thread.java:1012)
    \tat a.b.z.q(r8-map-id-\(id):1)

    """
  let report = try readReport(.androidExit, body: exitBody(reason: 4, javaStackTrace: stack))
  let r8 = DebugID(kind: .r8Mapping, id: id)
  #expect(debugIDs(of: report) { _ in false } == [r8])
  let resolved = try resolve(report, files: [r8: mapping])
  #expect(
    resolved.exceptions.first?.frames == [
      .java(
        JavaFrame(
          className: "com.example.CartFragment", method: "loadCart", file: "CartFragment.java",
          line: 46,
          naming: .named(by: r8))),
      .java(
        JavaFrame(
          className: "com.example.Api", method: "fetch", file: "Api.java", line: 5,
          naming: .named(by: r8))),
      .java(
        JavaFrame(
          className: "java.lang.Thread", method: "run", file: "Thread.java", line: 1012,
          naming: .asSent)),
      .java(
        JavaFrame(
          className: "a.b.z", method: "q", file: "r8-map-id-\(id)", line: 1, naming: .unnamed(r8))),
    ])
  let missing = try resolve(report, files: [:])
  #expect(Namings(missing).noSymbolFile == 3)
}

@Test func anExceptionIsSymbolicatedUpToItsBoundOfFrames() throws {
  let id = "5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5"
  let members = String(repeating: "    void m():1:600 -> m\n", count: 2)
  let mapping = Array("# pg_map_id: \(id)\na.A -> a:\n\(members)".utf8)
  let stack =
    "java.lang.Error: x\n" + String(repeating: "\tat a.m(r8-map-id-\(id):5)\n", count: 3)
  let report = try readReport(.androidExit, body: exitBody(reason: 4, javaStackTrace: stack))
  let resolved = try resolve(report, files: [DebugID(kind: .r8Mapping, id: id): mapping])
  #expect(resolved.exceptions.map(\.frames.count) == [maxFramesPerException])
}

@Test func theNamingsNameEachUnreadableFileOnce() {
  let broken = DebugID(kind: .elf, id: "ab12")
  let other = DebugID(kind: .r8Mapping, id: "cd34")
  func frame(_ naming: Naming) -> Frame {
    .native(
      NativeFrame(
        binary: "libshop.so", offset: 8, function: nil, file: nil, line: nil, naming: naming))
  }
  let resolved = Resolved(
    outcome: .crash, unreadTrace: nil,
    exceptions: [
      Thrown(
        type: "SIGSEGV", message: nil,
        frames: [
          frame(.unreadable(broken)), frame(.asSent), frame(.unreadable(other)),
          frame(.unreadable(broken)),
        ])
    ])
  let namings = Namings(resolved)
  #expect(namings.unreadable == 3)
  #expect(namings.unreadableFiles == [broken, other])
}
