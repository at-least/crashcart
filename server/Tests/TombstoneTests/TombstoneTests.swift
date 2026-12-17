import Budget
import CraftedInputs
import Foundation
import Testing

@testable import Tombstone

let recorded = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata/android/tombstone.pb")

/// `readTombstone` within the budget of the trace's size, as the worker reads it.
func read(_ trace: [UInt8]) throws(TombstoneError) -> NativeCrash {
  var budget = WorkBudget(reading: trace.count)
  return try readTombstone(trace, budget: &budget)
}

/// `keptTombstone` within the budget of the trace's size, as ingest keeps it.
func kept(_ trace: [UInt8]) -> [UInt8]? {
  var budget = WorkBudget(reading: trace.count)
  return keptTombstone(trace, budget: &budget)
}

@Test func theRecordedTombstoneIsItsSignalAndCrashingThread() throws {
  let crash = try read(Array(Data(contentsOf: recorded)))
  #expect(crash.signal == "SIGSEGV")
  #expect(crash.code == "SEGV_MAPERR")
  #expect(crash.abortMessage == nil)
  let apk =
    "/data/app/~~qqb-6og7rRr9WjN_xim7RQ==/app.crashcart.e2e-eIQzAcdG0cIpgk_L1b-lbw==/base.apk!libcrasher.so"
  let crasher = "ebd996d6f8168c0919d9d8c41867b9bf28f72a65"
  #expect(
    Array(crash.frames.prefix(3)) == [
      NativeCrashFrame(file: apk, buildID: crasher, offset: 0x66a, function: nil),
      NativeCrashFrame(
        file: apk, buildID: crasher, offset: 0x658,
        function: "Java_app_crashcart_e2e_MainActivity_crashNative"),
      NativeCrashFrame(
        file: "/apex/com.android.art/lib64/libart.so", buildID: "b6dc79e02101ea00827a35a55ab6597a",
        offset: 0x391a4b - 0x200000, function: "art_quick_generic_jni_trampoline"),
    ])
  #expect(crash.frames.count == 6)
  #expect(crash.frames[4].buildID == nil)
}

let signal = Protobuf.message(
  10, Protobuf.message(2, Array("SIGSEGV".utf8)) + Protobuf.message(4, Array("SEGV_MAPERR".utf8)))

/// A thread of `tid` with one frame at `pc` and what else it holds, as the `threads` map's entry writes it.
func thread(_ tid: UInt64, pc: UInt64 = 0x10, holding more: [UInt8] = []) -> [UInt8] {
  Protobuf.message(
    16,
    Protobuf.varint(1, tid)
      + Protobuf.message(
        2, Protobuf.varint(1, tid) + Protobuf.message(4, Protobuf.varint(1, pc)) + more))
}

/// tombstone.proto is proto3, which has no group, and debuggerd writes none: a group is refused where it starts, at any
/// depth, so no reading nests with it.
@Test func aGroupIsRefused() throws {
  func nesting(_ depth: Int) -> [UInt8] {
    let groups =
      Array(repeating: Protobuf.encodeVarint(99 << 3 | 3), count: depth).flatMap { $0 }
      + Array(repeating: Protobuf.encodeVarint(99 << 3 | 4), count: depth).flatMap { $0 }
    return Protobuf.varint(6, 7) + signal
      + Protobuf.message(
        16,
        Protobuf.varint(1, 7)
          + Protobuf.message(2, Protobuf.message(4, Protobuf.varint(1, 0x10) + groups)))
  }
  #expect(try read(nesting(0)).frames.map(\.offset) == [0x10])
  for depth in [1, 1_000_000] {
    #expect(throws: TombstoneError.self) { try read(nesting(depth)) }
  }
}

/// A string the reader reads that is no UTF-8, a varint past 10 bytes, a length past its message's end and a field
/// numbered 0 are each no tombstone; a field held as another wire type than tombstone.proto gives it is stepped over,
/// as protobuf's readers do, so a tid held as bytes is tid 0's, and finds no crashing thread here.
@Test func aMalformedFieldIsRefused() throws {
  let malformed: [(String, [UInt8])] = [
    (
      "a signal name of no UTF-8",
      Protobuf.varint(6, 7) + Protobuf.message(10, Protobuf.message(2, [0xff, 0xfe])) + thread(7)
    ),
    (
      "an 11-byte varint",
      Protobuf.varint(6, 7) + signal + thread(7) + [6 << 3] + Array(repeating: 0x80, count: 10) + [
        0
      ]
    ),
    (
      "a length past the end",
      Protobuf.varint(6, 7) + signal + Protobuf.encodeVarint(16 << 3 | 2)
        + Protobuf.encodeVarint(1_000)
    ),
    ("a field numbered 0", [0, 1] + Protobuf.varint(6, 7) + signal + thread(7)),
  ]
  for (what, bytes) in malformed {
    let error = #expect(throws: TombstoneError.self, "\(what)") { try read(bytes) }
    guard case .notATombstone = error else {
      Issue.record("\(what): \(String(describing: error)), where notATombstone was wanted")
      continue
    }
  }
  #expect(try read(Protobuf.varint(6, 7) + signal + thread(7)).frames.count == 1)
  #expect(throws: TombstoneError.noCrashingThread) {
    try read(Protobuf.message(6, [7]) + signal + thread(7))
  }
}

/// A frame's offset is from its ELF file's start: its rel_pc less the load bias of the first mapping of its build id,
/// as an ELF's later segments map with other biases; a tid's threads entry written twice is read as its last.
@Test func aFramesBiasIsItsBuildIDsFirstMappingsAndATidsLastThreadIsRead() throws {
  func mapping(_ buildID: String, bias: UInt64) -> [UInt8] {
    Protobuf.message(17, Protobuf.message(8, Array(buildID.utf8)) + Protobuf.varint(9, bias))
  }
  let frame = Protobuf.message(
    4, Protobuf.varint(1, 0x5000) + Protobuf.message(8, Array("lib".utf8)))
  let crash =
    Protobuf.varint(6, 7) + signal + mapping("lib", bias: 0x1000) + mapping("lib", bias: 0x3000)
    + Protobuf.message(16, Protobuf.varint(1, 7) + Protobuf.message(2, frame))
    + Protobuf.message(16, Protobuf.varint(1, 7) + Protobuf.message(2, frame + frame))
  #expect(try read(crash).frames.map(\.offset) == [0x4000, 0x4000])
}

@Test func bytesThatAreNoTombstoneAreRefused() {
  #expect(throws: TombstoneError.self) { try read(Array("Subject: Input".utf8)) }
  #expect(throws: TombstoneError.noCrashingThread) { try read([]) }
  #expect(throws: TombstoneError.noCrashingThread) { try read(Protobuf.varint(6, 7) + thread(7)) }
  #expect(throws: TombstoneError.noCrashingThread) {
    try read(Protobuf.varint(6, 8) + signal + thread(7))
  }
}

/// The server keeps of a tombstone what reads its crash, and not the process's command line, logcat tail, open files
/// or the memory beside its registers, which debuggerd writes into one: the rest is kept as it came, and reads as the
/// same crash.
@Test func aKeptTombstoneHoldsTheCrashAndNotTheProcesssLogsFilesOrMemory() throws {
  let memory = Protobuf.message(
    5,
    Protobuf.message(1, Array("x0".utf8))
      + Protobuf.message(4, Array("a card number near the crash".utf8)))
  let crashing = Protobuf.varint(6, 7) + signal
  let process =
    Protobuf.message(9, Array("--token=secret".utf8))
    + Protobuf.message(
      18,
      Protobuf.message(1, Array("main".utf8))
        + Protobuf.message(2, Protobuf.message(7, Array("password hunter2".utf8))))
    + Protobuf.message(
      19,
      Protobuf.varint(1, 3) + Protobuf.message(2, Array("/data/user/0/app/files/diary.txt".utf8)))
  let whole =
    crashing + process + thread(7, holding: memory) + Protobuf.message(14, Array("abort".utf8))
  let keptBytes = try #require(kept(whole))
  #expect(keptBytes == crashing + thread(7) + Protobuf.message(14, Array("abort".utf8)))
  #expect(try read(keptBytes) == read(whole))

  let recordedBytes = Array(try Data(contentsOf: recorded))
  #expect(try read(try #require(kept(recordedBytes))) == read(recordedBytes))
  #expect(kept(Array("----- pid 4242 at 2026-01-01 -----\n".utf8)) == nil)
}

/// A tombstone the worker reads is kept stripped, never as it came: a thread other than the crashing one that is no
/// message is left out, where it once made the whole trace be kept as it came; so is a signal that is no message, which
/// the worker refuses.
@Test func aTombstoneThatReadsIsKeptStrippedWhateverItsOtherThreadsHold() throws {
  let secret = Protobuf.message(9, Array("--token=secret".utf8))
  let unreadable: [(String, [UInt8])] = [
    (
      "another thread holding a group",
      Protobuf.message(
        16, Protobuf.varint(1, 8) + Protobuf.message(2, Protobuf.encodeVarint(99 << 3 | 3)))
    ),
    (
      "another thread's frame past its end",
      Protobuf.message(
        16, Protobuf.varint(1, 8) + Protobuf.message(2, Protobuf.encodeVarint(4 << 3 | 2) + [50]))
    ),
  ]
  for (what, part) in unreadable {
    let whole = Protobuf.varint(6, 7) + signal + secret + thread(7) + part
    #expect(try read(whole).frames.count == 1, "\(what)")
    let keptBytes = try #require(kept(whole), "\(what)")
    #expect(keptBytes == Protobuf.varint(6, 7) + signal + thread(7), "\(what)")
  }
  let badSignal =
    Protobuf.varint(6, 7) + signal + secret
    + Protobuf.message(10, Protobuf.encodeVarint(99 << 3 | 3)) + thread(7)
  #expect(throws: TombstoneError.self) { try read(badSignal) }
  #expect(kept(badSignal) == Protobuf.varint(6, 7) + signal + thread(7))
}

/// Of the fields tombstone.proto (Android 14) gives a tombstone, a signal and a thread, the kept one holds those
/// `KeptFields` names: a field a later Android adds, or the signal's fault-adjacent memory, is left out.
@Test func aKeptTombstoneHoldsOnlyTheFieldsItNames() throws {
  let laterAndroid =
    Protobuf.message(21, Array("crash details".utf8))
    + Protobuf.message(25, Array("a guest thread".utf8))
  let signalWithMemory = Protobuf.message(
    10,
    Protobuf.message(2, Array("SIGSEGV".utf8)) + Protobuf.varint(9, 0xdead)
      + Protobuf.message(10, Protobuf.message(4, Array("near the fault".utf8))))
  let threadOfALaterAndroid = Protobuf.message(
    16,
    Protobuf.varint(1, 7)
      + Protobuf.message(
        2,
        Protobuf.varint(1, 7) + Protobuf.message(4, Protobuf.varint(1, 0x10))
          + Protobuf.message(12, [1])))
  let whole =
    Protobuf.varint(6, 7) + signalWithMemory + threadOfALaterAndroid + laterAndroid
    + Protobuf.varint(20, 3)
  #expect(
    kept(whole)
      == Protobuf.varint(6, 7)
      + Protobuf.message(
        10, Protobuf.message(2, Array("SIGSEGV".utf8)) + Protobuf.varint(9, 0xdead)) + thread(7)
      + Protobuf.varint(20, 3))
}

/// A message field written twice is the two merged, as protobuf reads it: a thread's value written twice holds the
/// frames of both, kept as one, and a signal written twice holds the name of the first and the code of the second.
@Test func aMessageWrittenTwiceIsTheTwoMerged() throws {
  let twoValues =
    Protobuf.varint(6, 7) + signal
    + Protobuf.message(
      16,
      Protobuf.varint(1, 7) + Protobuf.message(2, Protobuf.message(4, Protobuf.varint(1, 0x10)))
        + Protobuf.message(2, Protobuf.message(4, Protobuf.varint(1, 0x20))))
  #expect(try read(twoValues).frames.map(\.offset) == [0x10, 0x20])
  let keptBytes = try #require(kept(twoValues))
  #expect(
    keptBytes
      == Protobuf.varint(6, 7) + signal
      + Protobuf.message(
        16,
        Protobuf.varint(1, 7)
          + Protobuf.message(
            2,
            Protobuf.message(4, Protobuf.varint(1, 0x10))
              + Protobuf.message(4, Protobuf.varint(1, 0x20)))))
  let signals =
    Protobuf.varint(6, 7) + Protobuf.message(10, Protobuf.message(2, Array("SIGABRT".utf8)))
    + Protobuf.message(10, Protobuf.message(4, Array("SI_TKILL".utf8))) + thread(7)
  let crash = try read(signals)
  #expect(crash.signal == "SIGABRT")
  #expect(crash.code == "SI_TKILL")
}

/// A kept tombstone is the same bytes however its writer ordered its threads' map, written by tid where the first
/// thread came, and a tid written twice is kept once, its last, as the reader reads it.
@Test func aKeptTombstoneWritesItsThreadsInOneOrder() throws {
  let tids = Array(UInt64(1)...64)
  let written = [tids, tids.reversed(), tids.shuffled()].map {
    kept(Protobuf.varint(6, 1) + signal + $0.flatMap { thread($0) })
  }
  #expect(written[0] != nil)
  #expect(written[0] == written[1])
  #expect(written[0] == written[2])
  let twice = Protobuf.varint(6, 1) + signal + thread(1, pc: 0x10) + thread(2) + thread(1, pc: 0x20)
  #expect(kept(twice) == Protobuf.varint(6, 1) + signal + thread(1, pc: 0x20) + thread(2))
  #expect(try read(twice).frames.map(\.offset) == [0x20])
}
