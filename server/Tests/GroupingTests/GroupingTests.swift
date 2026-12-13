import Domain
import Grouping
import Testing

/// A native frame: one with a function is named by its binary's symbol file, one without was read with none.
func native(_ binary: String, _ function: String?, offset: UInt64 = 1, line: UInt32? = nil) -> Frame
{
  let id = DebugID(kind: .machO, id: binary)
  return .native(
    NativeFrame(
      binary: binary, offset: offset, function: function, file: nil, line: line,
      naming: function == nil ? .noSymbolFile(id) : .named(by: id)))
}

/// The key of a report that makes a group, nil for any other.
func groupKey(of resolved: Resolved, appBinaries: [String], symbolless: [String] = []) -> GroupKey?
{
  guard case .group(let key) = grouped(resolved, appBinaries: appBinaries, symbolless: symbolless)
  else { return nil }
  return key
}

func java(_ className: String, _ method: String, line: Int? = nil) -> Frame {
  .java(JavaFrame(className: className, method: method, file: nil, line: line, naming: .asSent))
}

func crash(_ type: String, _ message: String?, _ frames: [Frame], outcome: Outcome = .crash)
  -> Resolved
{
  Resolved(
    outcome: outcome, unreadTrace: nil,
    exceptions: [Thrown(type: type, message: message, frames: frames)])
}

@Test func anIOSCrashIsGroupedByItsAppsOwnFrames() throws {
  let app = ["Shop", "ShopKit.framework"]
  let a = crash(
    "EXC_BAD_ACCESS", "SIGSEGV",
    [native("libsystem_kernel.dylib", nil, offset: 7), native("Shop", "load()", line: 12)])
  let b = crash(
    "EXC_BAD_ACCESS", "SIGSEGV",
    [native("libsystem_kernel.dylib", nil, offset: 9), native("Shop", "load()", line: 30)])
  let c = crash("EXC_BAD_ACCESS", "SIGSEGV", [native("Shop", "save()")])
  let key = try #require(groupKey(of: a, appBinaries: app))
  #expect(groupKey(of: b, appBinaries: app)?.fingerprint == key.fingerprint)
  #expect(groupKey(of: c, appBinaries: app)?.fingerprint != key.fingerprint)
  #expect(key.title == "EXC_BAD_ACCESS: SIGSEGV")
  #expect(key.fingerprint.count == 64)
}

@Test func aJavaCrashIsGroupedByItsStackAndNotItsMessage() throws {
  let frames = (0..<7).map { java("app.Cart", "step\($0)") }
  let a = crash("java.lang.IllegalStateException", "cart 1 is empty\nsecond line", frames)
  let b = crash(
    "java.lang.IllegalStateException", "cart 2 is empty",
    Array(frames.prefix(5)) + [java("app.Other", "x")])
  let c = crash("java.lang.IllegalStateException", nil, Array(frames.dropFirst()))
  let key = try #require(groupKey(of: a, appBinaries: []))
  #expect(key.title == "java.lang.IllegalStateException: cart 1 is empty")
  #expect(groupKey(of: b, appBinaries: [])?.fingerprint == key.fingerprint)
  #expect(groupKey(of: c, appBinaries: [])?.fingerprint != key.fingerprint)
  #expect(groupKey(of: c, appBinaries: [])?.title == "java.lang.IllegalStateException")
}

@Test func aTombstoneIsGroupedByItsFramesInTheAppsLibraries() {
  let library = "/data/app/~~x/base.apk!libshop.so"
  let a = crash(
    "SIGSEGV", "SEGV_MAPERR", [native("/apex/libc.so", "abort"), native(library, "load")])
  let b = crash(
    "SIGSEGV", "SEGV_MAPERR", [native("/apex/libc.so", "raise"), native(library, "load")])
  let c = crash(
    "SIGSEGV", "SEGV_MAPERR", [native("/apex/libc.so", "raise"), native(library, "save")])
  let key = groupKey(of: a, appBinaries: [])?.fingerprint
  #expect(groupKey(of: b, appBinaries: [])?.fingerprint == key)
  #expect(groupKey(of: c, appBinaries: [])?.fingerprint != key)
}

@Test func aHangIsNotGroupedWithACrashOfItsFrames() {
  let frames = [java("android.os.MessageQueue", "next")]
  #expect(
    groupKey(of: crash("ANR", nil, frames, outcome: .hang), appBinaries: [])?.fingerprint
      != groupKey(of: crash("ANR", nil, frames), appBinaries: [])?.fingerprint)
}

@Test func aReportThatIsNoErrorHasNoGroup() {
  #expect(
    grouped(crash("x", nil, [], outcome: .visibleKill), appBinaries: [], symbolless: []) == .noError
  )
  #expect(
    grouped(crash("x", nil, [], outcome: .other), appBinaries: [], symbolless: []) == .noError)
}

let shopLibrary = "/data/app/~~x/base.apk!libshop.so"

func unnamed(_ binary: String, _ naming: (DebugID) -> Naming, function: String? = nil) -> Frame {
  .native(
    NativeFrame(
      binary: binary, offset: 64, function: function, file: nil, line: nil,
      naming: naming(DebugID(kind: .elf, id: binary))))
}

@Test func anErrorWhoseDecidingFramesLackTheirSymbolFileMakesNoGroup() {
  let missing = DebugID(kind: .elf, id: shopLibrary)
  // the unwinder's name is not the file's: the frame would be told otherwise once the file arrives
  let crashed = crash(
    "SIGSEGV", nil,
    [
      native("/apex/libc.so", "abort"),
      unnamed(shopLibrary, Naming.noSymbolFile, function: "JNI_x"),
    ])
  #expect(grouped(crashed, appBinaries: [], symbolless: []) == .unsymbolicated(missing: [missing]))
  // a file that was there and could not be read depends on the report's other files
  let unreadable = crash("SIGSEGV", nil, [unnamed(shopLibrary, Naming.unreadable)])
  #expect(
    grouped(unreadable, appBinaries: [], symbolless: []) == .unsymbolicated(missing: [missing]))
  let hang = crash("ANR", nil, [unnamed(shopLibrary, Naming.noSymbolFile)], outcome: .hang)
  #expect(grouped(hang, appBinaries: [], symbolless: []) == .unsymbolicated(missing: [missing]))
  // a cause's frames decide the group too
  let caused = Resolved(
    outcome: .crash, unreadTrace: nil,
    exceptions: [
      Thrown(type: "A", message: nil, frames: [native(shopLibrary, "load")]),
      Thrown(type: "B", message: nil, frames: [unnamed(shopLibrary, Naming.noSymbolFile)]),
    ])
  #expect(grouped(caused, appBinaries: [], symbolless: []) == .unsymbolicated(missing: [missing]))
}

@Test func aFrameTheFingerprintDoesNotReadMayLackItsFile() throws {
  // the sixth frame of the app's own is past the five that decide
  let named = (0..<5).map { native(shopLibrary, "step\($0)") }
  let deep = crash(
    "SIGSEGV", nil, named + [unnamed("/data/app/~~x/libother.so", Naming.noSymbolFile)])
  let whole = crash("SIGSEGV", nil, named + [native("/data/app/~~x/libother.so", "other")])
  let key = try #require(groupKey(of: deep, appBinaries: []))
  #expect(groupKey(of: whole, appBinaries: [])?.fingerprint == key.fingerprint)
  // a file that names nothing at the frame is there: the frame stays its binary and offset
  let silent = crash("SIGSEGV", nil, [unnamed(shopLibrary, Naming.unnamed)])
  #expect(groupKey(of: silent, appBinaries: []) != nil)
}

@Test func aCrashWithNoFrameOfTheAppsOwnIsGroupedByThePlatformsFrames() throws {
  // no upload answers the platform's binaries, so their frames never lack a file
  let a = crash(
    "EXC_BAD_ACCESS", nil,
    [native("UIKitCore", nil, offset: 7), native("CoreFoundation", nil, offset: 9)])
  let key = try #require(groupKey(of: a, appBinaries: ["Shop"]))
  #expect(groupKey(of: a, appBinaries: ["Shop"])?.fingerprint == key.fingerprint)
}

@Test func aJavaStackWhoseMappingIsMissingMakesNoGroupWhereverTheFrameIs() {
  let mapping = DebugID(kind: .r8Mapping, id: "m1")
  let obfuscated = Frame.java(
    JavaFrame(className: "a.b", method: "c", file: nil, line: 1, naming: .noSymbolFile(mapping)))
  // the mapping names the exception's class too, so a frame past the five that decide still holds the group back
  let frames = (0..<6).map { java("android.os.Handler", "step\($0)") } + [obfuscated]
  #expect(
    grouped(crash("a.b.E", nil, frames), appBinaries: [], symbolless: [])
      == .unsymbolicated(missing: [mapping]))
  #expect(groupKey(of: crash("a.b.E", nil, Array(frames.dropLast())), appBinaries: []) != nil)
}

@Test func theAppsOwnDebugIDsAreItsFramesInItsBinaries() {
  let report = crash(
    "SIGSEGV", nil,
    [
      native("/data/app/x/base.apk!libshop.so", "f"), native("/apex/lib64/libart.so", "g"),
      native("Shop", "h"),
    ])
  #expect(
    appDebugIDs(of: report, appBinaries: ["Shop"], symbolless: []) == [
      NamedDebugID(
        DebugID(kind: .machO, id: "/data/app/x/base.apk!libshop.so"), binary: "libshop.so"),
      NamedDebugID(DebugID(kind: .machO, id: "Shop"), binary: "Shop"),
    ])
  #expect(
    appDebugIDs(of: report, appBinaries: ["Shop"], symbolless: ["libshop.so"]) == [
      NamedDebugID(DebugID(kind: .machO, id: "Shop"), binary: "Shop")
    ])
}

@Test func aCrashInADeclaredSymbollessBinaryIsGroupedByItsNameAndOffsets() throws {
  let vendor = "/data/app/~~x/lib/arm64/libvendor.so"
  let a = crash(
    "SIGSEGV", nil, [native(vendor, nil, offset: 0x10), native(vendor, nil, offset: 0x20)])
  let moved = crash(
    "SIGSEGV", nil,
    [
      native("/data/app/~~y/lib/arm64/libvendor.so", nil, offset: 0x10),
      native("/data/app/~~y/lib/arm64/libvendor.so", nil, offset: 0x20),
    ])
  let elsewhere = crash(
    "SIGSEGV", nil, [native(vendor, nil, offset: 0x11), native(vendor, nil, offset: 0x20)])
  #expect(
    grouped(a, appBinaries: [], symbolless: [])
      == .unsymbolicated(missing: [DebugID(kind: .machO, id: vendor)]))
  let key = try #require(groupKey(of: a, appBinaries: [], symbolless: ["libvendor.so"]))
  // the install's folder is no part of the name
  #expect(groupKey(of: moved, appBinaries: [], symbolless: ["libvendor.so"]) == key)
  #expect(
    groupKey(of: elsewhere, appBinaries: [], symbolless: ["libvendor.so"])?.fingerprint
      != key.fingerprint)
}

@Test func aDeclaredBinaryBesideOneThatLacksItsFileStillMakesNoGroup() {
  let report = crash(
    "SIGSEGV", nil,
    [native("/data/app/x/libvendor.so", nil), native("/data/app/x/libshop.so", nil)])
  #expect(
    grouped(report, appBinaries: [], symbolless: ["libvendor.so"])
      == .unsymbolicated(missing: [DebugID(kind: .machO, id: "/data/app/x/libshop.so")]))
}

@Test func aBinarysNameIsItsFileNameWithoutItsPath() {
  #expect(binaryName("/data/app/~~x/base.apk!libshop.so") == "libshop.so")
  #expect(binaryName("VendorKit") == "VendorKit")
  #expect(isBinaryName("libvendor.so"))
  for bad in ["", "a/b", "lib vendor.so", "..", "base.apk!lib.so", "lib\u{202E}.so"] {
    #expect(!isBinaryName(bad), "\(bad)")
  }
}
