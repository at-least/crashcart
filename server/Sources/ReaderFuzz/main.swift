// Runs the crafted inputs, then random mutations of server/testdata's fixtures for a given number of seconds, through
// the reader entries the worker and the symbol upload call, each within its budget.
// A watchdog ends the run with a failure when one input takes more than its processor time or the process past its memory, and the
// input is left in the output folder. Usage: ReaderFuzz <seconds> <seed> <testdata folder> <output folder>
import Budget
import CraftedInputs
import DebugInfo
import Domain
import Foundation
import Reports
import Retrace
import Symbolicate
import Synchronization
import Tombstone
import VigilWire

/// One input may take this much processor time: a spent budget of the largest fixture takes well under it in a debug
/// build. The clock's time would also count what other programs of a busy machine run meanwhile; an input that waits
/// for ever is ended by the gate's bound of the whole run.
let secondsPerInput: Double = 20
/// The process may grow this far: a budget's bytes, and room for what the readers keep beside them.
let maxResidentBytes = maxBytes + 512 << 20

/// Ends the process at once, the watchdog's thread not waiting for the input the main thread is reading.
@Sendable func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("ReaderFuzz: \(message)\n".utf8))
  _exit(1)
}

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 4, let seconds = Double(arguments[arguments.startIndex]),
  let seed = UInt64(arguments[arguments.startIndex + 1])
else {
  fail("usage: ReaderFuzz <seconds> <seed> <testdata folder> <output folder>")
}
let testdata = URL(filePath: arguments[arguments.startIndex + 2])
let output = URL(filePath: arguments[arguments.startIndex + 3])

/// What an input is read as.
enum Kind: String {
  case symbolFile, mapping, tombstone, metricKit, javaStack
}

struct Input {
  var kind: Kind
  var name: String
  var bytes: [UInt8]
}

/// splitmix64: the same seed gives the same inputs on every machine.
struct Random {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  mutating func below(_ bound: Int) -> Int {
    Int(next() % UInt64(max(bound, 1)))
  }
}

func fixture(_ path: String) -> [UInt8] {
  guard let data = try? Data(contentsOf: testdata.appending(path: path)) else {
    fail("no fixture \(path) under \(testdata.path)")
  }
  return Array(data)
}

/// An exit record's body holding `javaStackTrace`, as ingest keeps a crash the SDK sent.
func exitBody(javaStackTrace: String) -> Data? {
  let exit = AndroidExit(
    releaseVersion: nil, releaseBuild: nil, reason: 4, status: 0, importance: 100, pssKB: 0,
    rssKB: 0, atMilliseconds: 0, description: nil, processName: "app", pid: 1, trace: nil,
    javaStackTrace: javaStackTrace)
  return try? OneRPCWire.encoder.encode(exit)
}

/// Each read as the worker or the upload reads it; a refusal is an answer like any other.
func read(_ input: Input) {
  switch input.kind {
  case .symbolFile:
    var upload = WorkBudget(reading: input.bytes.count)
    _ = try? identify(input.bytes, budget: &upload)
    var budget = WorkBudget(reading: input.bytes.count)
    // a universal file is read for its first slice
    let slice = (try? SymbolFile.slices(of: input.bytes, budget: &budget))??.first
    guard let file = try? SymbolFile(input.bytes, debugID: slice?.debugID ?? "", budget: &budget),
      let table = try? file.makeTable(budget: &budget)
    else { return }
    var lookups = WorkBudget(reading: 0)
    for offset: UInt64 in [0, 0x1000, 0x5370, 0x6000, 0xffff_ffff] {
      _ = try? table.locations(at: offset, budget: &lookups)
      _ = try? table.locations(ofCallReturningTo: offset, budget: &lookups)
    }
  case .mapping:
    var upload = WorkBudget(reading: input.bytes.count)
    _ = try? identify(input.bytes, budget: &upload)
    var budget = WorkBudget(reading: input.bytes.count)
    guard let mapping = try? Mapping(parsing: input.bytes, budget: &budget) else { return }
    var lookups = WorkBudget(reading: 0)
    guard var remapper = try? Remapper(thrown: "a", using: [mapping], budget: &lookups) else {
      return
    }
    for className in ["a", "b", "c", "a.a", "a.b.c"] {
      for (method, line) in [("a", nil), ("b", nil), ("c", nil), ("m", nil), ("a", 1)]
        as [(String, Int?)]
      {
        _ = try? remapper.remap(
          ObfuscatedFrame(className: className, method: method, line: line), budget: &lookups)
      }
    }
    // a report of 64 causes, each a frame of the mapping, symbolicated as the worker does
    guard let id = try? MapID(mapping: input.bytes, budget: &upload),
      let body = exitBody(javaStackTrace: Crafted.stackOfCauses(64, mapID: id.rawValue))
    else { return }
    var report = WorkBudget(reading: body.count)
    guard let sent = try? Reports.read(.androidExit, body: body, budget: &report) else { return }
    // lookup: the mapping's bytes, found by its id
    _ = try? symbolicate(
      sent, files: [DebugID(kind: .r8Mapping, id: id.rawValue): input.bytes], budget: &report,
      sharing: maxBytes)
  case .tombstone:
    var budget = WorkBudget(reading: input.bytes.count)
    let crash = try? readTombstone(input.bytes, budget: &budget)
    // a tombstone the worker reads is kept stripped, never stored as it came
    var keeping = WorkBudget(reading: input.bytes.count)
    let kept = keptTombstone(input.bytes, budget: &keeping)
    if crash != nil && kept == nil {
      fail(
        "keptTombstone refused a tombstone readTombstone read, which would be stored as it came; the input is in \(output.path)"
      )
    }
  case .metricKit:
    var budget = WorkBudget(reading: input.bytes.count)
    _ = try? Reports.read(.metricKitDiagnostic, body: Data(input.bytes), budget: &budget)
  case .javaStack:
    guard let body = exitBody(javaStackTrace: String(decoding: input.bytes, as: UTF8.self)) else {
      return
    }
    var budget = WorkBudget(reading: body.count)
    _ = try? Reports.read(.androidExit, body: body, budget: &budget)
  }
}

/// Each crafted input, read by the reader it was crafted for.
func crafted() -> [Input] {
  let mapID = String(repeating: "ab", count: 32)
  return [
    Input(
      kind: .symbolFile, name: "machO-symbol-names",
      bytes: Crafted.machOSymbolNames(count: 20_000, length: 20_000)),
    Input(
      kind: .symbolFile, name: "elf-section-names",
      bytes: Crafted.elfSectionNames(count: 70_000, length: 20_000)),
    Input(
      kind: .symbolFile, name: "elf-debug-section-names",
      bytes: Crafted.elfSectionNames(count: 20_000, length: 20_000, debug: true)),
    Input(
      kind: .symbolFile, name: "elf-symbol-names",
      bytes: Crafted.elfSymbolNames(count: 20_000, length: 20_000)),
    Input(
      kind: .symbolFile, name: "elf-symbol-names-at-one-address",
      bytes: Crafted.elfSymbolNames(count: 20_000, length: 20_000, atOneAddress: true)),
    Input(
      kind: .symbolFile, name: "elf-shared-line",
      bytes: Crafted.elfSharedLineProgram(units: 5_000, rows: 20_000)),
    Input(
      kind: .symbolFile, name: "elf-compressed-symtab",
      bytes: Crafted.elfCompressedRelocations(count: 1, claim: 240_000_000)),
    Input(
      kind: .symbolFile, name: "elf-relocations",
      bytes: Crafted.elfRelocations(count: 3_000, symbols: 3_000)),
    Input(
      kind: .symbolFile, name: "elf-compressed-relocations",
      bytes: Crafted.elfCompressedRelocations(count: 500, claim: 2_400_000)),
    Input(
      kind: .symbolFile, name: "elf-duplicate-debug",
      bytes: Crafted.elfDuplicateDebugSections(count: 2_000, size: 1_000_000)),
    Input(
      kind: .symbolFile, name: "machO-duplicate-debug",
      bytes: Crafted.machODuplicateDebugSections(count: 2_000, size: 1_000_000)),
    Input(
      kind: .mapping, name: "mapping-of-one-name",
      bytes: Crafted.mappingOfOneName(count: 50_000, mapID: mapID)),
    Input(
      kind: .mapping, name: "large-mapping",
      bytes: Crafted.largeMapping(classes: 5, members: 2_000, mapID: mapID)),
    Input(
      kind: .tombstone, name: "tombstone-frames-mappings",
      bytes: Crafted.tombstone(frames: 20_000, mappings: 20_000)),
    Input(
      kind: .javaStack, name: "stack-of-causes",
      bytes: Array(Crafted.stackOfCauses(64, mapID: mapID).utf8)),
  ]
}

let fixtures: [Input] = [
  ("debuginfo/libnames.so", Kind.symbolFile), ("debuginfo/libnames-zlib.so", .symbolFile),
  ("debuginfo/libnames-zstd.so", .symbolFile), ("debuginfo/relocated-arm64.o", .symbolFile),
  ("debuginfo/relocated-arm.o", .symbolFile), ("debuginfo/relocated-x86.o", .symbolFile),
  ("debuginfo/relocated-x86_64.o", .symbolFile), ("debuginfo/libshapes-dwarf4.so", .symbolFile),
  ("debuginfo/libshapes-dwarf5.so", .symbolFile), ("debuginfo/names.dSYM", .symbolFile),
  ("debuginfo/SwiftApp.dSYM", .symbolFile), ("debuginfo/SwiftShapes.dSYM", .symbolFile),
  ("symbolicate/libcrasher.so", .symbolFile), ("symbolicate/app-arm64.dwarf", .symbolFile),
  ("symbolicate/mapping.txt", .mapping), ("retrace/two-mappings/first.txt", .mapping),
  ("android/tombstone.pb", .tombstone), ("ios/crash-diagnostic.json", .metricKit),
].map { Input(kind: $1, name: $0, bytes: fixture($0)) }

/// The values that most often reach past a check: all ones, a sign bit, a page past a 32-bit size.
let large: [UInt64] = [
  .max, 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, 0xffff_ffff, 0x7fff_ffff, 0x8000_0000,
  0x1_0000_0000, 0x4000_0000, 0x10000, 0,
]

/// A few of the edits a corrupt or crafted file holds: a bit, a byte, a large integer, an inflated LEB128, a cut, a
/// repeated run.
func mutated(_ input: Input, random: inout Random) -> Input {
  var bytes = input.bytes
  if bytes.isEmpty || random.below(12) == 0 {
    return Input(
      kind: input.kind, name: input.name + " cut",
      bytes: Array(bytes.prefix(random.below(bytes.count + 1))))
  }
  for _ in 0..<(1 + random.below(6)) {
    let at = random.below(bytes.count)
    switch random.below(6) {
    case 0:
      bytes[at] ^= 1 << UInt8(random.below(8))
    case 1:
      bytes[at] = UInt8(truncatingIfNeeded: random.next())
    case 2:
      let value = large[random.below(large.count)]
      let width = [2, 4, 8][random.below(3)]
      for i in 0..<min(width, bytes.count - at) {
        bytes[at + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(i)))
      }
    case 3:
      bytes[at] |= 0x80
      bytes.insert(
        contentsOf: [UInt8](repeating: 0xff, count: 1 + random.below(12)) + [0x7f], at: at + 1)
    case 4:
      let length = min(1 + random.below(256), bytes.count - at)
      let run = Array(bytes[at..<(at + length)])
      bytes.insert(
        contentsOf: Array([[UInt8]](repeating: run, count: 1 + random.below(64)).joined()), at: at)
    default:
      bytes.remove(at: at)
    }
    if bytes.isEmpty { break }
  }
  return Input(kind: input.kind, name: input.name + " mutated", bytes: bytes)
}

/// The processor time the process has taken, in seconds.
@Sendable func processorSeconds() -> Double {
  Double(clock()) / Double(CLOCKS_PER_SEC)
}

/// The input being read and the processor time taken when it began, which the watchdog reads.
final class Running: Sendable {
  private let input = Mutex((name: "", began: processorSeconds()))

  func start(_ name: String) {
    input.withLock { $0 = (name, processorSeconds()) }
  }

  var current: (name: String, seconds: Double) {
    input.withLock { ($0.name, processorSeconds() - $0.began) }
  }
}

/// The process's peak resident size: getrusage counts it in KiB on Linux and in bytes on macOS.
@Sendable func residentBytes() -> Int {
  var usage = rusage()
  #if os(Linux)
    unsafe getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
    return usage.ru_maxrss * 1024
  #else
    unsafe getrusage(RUSAGE_SELF, &usage)
    return usage.ru_maxrss
  #endif
}

try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let pending = output.appending(path: "input")
let running = Running()
let watchdog = Thread {
  while true {
    Thread.sleep(forTimeInterval: 0.1)
    let (name, seconds) = running.current
    if seconds > secondsPerInput {
      fail(
        "\(name) took more than \(Int(secondsPerInput)) s of processor time; the input is \(pending.path)"
      )
    }
    if residentBytes() > maxResidentBytes {
      fail(
        "\(name) grew the process past \(maxResidentBytes >> 20) MiB; the input is \(pending.path)")
    }
  }
}
watchdog.start()

func run(_ input: Input) {
  do {
    try Data(input.bytes).write(to: pending)
  } catch {
    fail("cannot write \(pending.path): \(error)")
  }
  let name = "\(input.kind.rawValue) \(input.name)"
  running.start(name)
  read(input)
  // the watchdog looks every 0.1 s: an input whose peak passed in between is named here, with its bytes still kept
  if residentBytes() > maxResidentBytes {
    fail(
      "\(name) grew the process past \(maxResidentBytes >> 20) MiB; the input is \(pending.path)")
  }
}

var random = Random(state: seed)
var count = 0
for input in crafted() {
  run(input)
  count += 1
}
let deadline = Date().addingTimeInterval(seconds)
while Date() < deadline {
  run(mutated(fixtures[random.below(fixtures.count)], random: &random))
  count += 1
}
try? FileManager.default.removeItem(at: pending)
print("ReaderFuzz: \(count) inputs, seed \(seed): none aborted, hung or grew past its bounds")
