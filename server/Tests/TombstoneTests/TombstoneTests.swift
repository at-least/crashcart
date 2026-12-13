import Budget
import Foundation
import SwiftProtobuf
import Testing

@testable import Tombstone

let recorded = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata/android/tombstone.pb")

/// `readTombstone` within the budget of the trace's size, as the worker reads it.
func read(_ trace: [UInt8]) throws(TombstoneError) -> NativeCrash {
  var budget = WorkBudget(reading: trace.count)
  return try readTombstone(trace, budget: &budget)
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

/// A varint field: its tag, then its value.
func varint(_ field: UInt64, _ value: UInt64) -> [UInt8] {
  encodeVarint(field << 3) + encodeVarint(value)
}

func message(_ field: UInt64, _ body: [UInt8]) -> [UInt8] {
  encodeVarint(field << 3 | 2) + encodeVarint(UInt64(body.count)) + body
}

func encodeVarint(_ value: UInt64) -> [UInt8] {
  var value = value
  var bytes: [UInt8] = []
  while value >= 0x80 {
    bytes.append(UInt8(value & 0x7f) | 0x80)
    value >>= 7
  }
  return bytes + [UInt8(value)]
}

/// A tombstone whose crashing thread's frame carries `depth` nested unknown groups.
func tombstone(nestingGroups depth: Int) -> [UInt8] {
  let groups =
    Array(repeating: encodeVarint(99 << 3 | 3), count: depth).flatMap { $0 }
    + Array(repeating: encodeVarint(99 << 3 | 4), count: depth).flatMap { $0 }
  let frame = varint(1, 0x10) + groups
  let thread = varint(1, 7) + message(4, frame)
  return varint(6, 7) + message(10, message(2, Array("SIGSEGV".utf8)))
    + message(16, varint(1, 7) + message(2, thread))
}

/// The frame is 3 messages below the tombstone (the threads map's entry, the thread, the frame), and each group one
/// more, so the deepest a tombstone with no group reaches leaves `messageDepthLimit - 3` groups.
@Test func aTombstoneNestedPastItsDepthIsRefused() async throws {
  let deepest = messageDepthLimit - 3
  let accepted = try await Task.detached { try read(tombstone(nestingGroups: deepest)) }
    .value
  #expect(accepted.frames.map(\.offset) == [0x10])
  for depth in [deepest + 1, 1_000_000] {
    await #expect(throws: TombstoneError.self) {
      try await Task.detached { try read(tombstone(nestingGroups: depth)) }.value
    }
  }
}

@Test func bytesThatAreNoTombstoneAreRefused() {
  #expect(throws: TombstoneError.self) { try read(Array("Subject: Input".utf8)) }
  #expect(throws: TombstoneError.noCrashingThread) { try read([]) }
}

/// The server keeps of a tombstone what reads its crash, and not the process's logcat tail, open files, command line
/// or the memory beside its registers, which debuggerd writes into one: the kept tombstone reads as the same crash.
@Test func aKeptTombstoneHoldsTheCrashAndNotTheProcesssLogsFilesOrMemory() throws {
  let recordedBytes = Array(try Data(contentsOf: recorded))
  var whole = try Tombstone(serializedBytes: recordedBytes)
  var log = LogMessage()
  log.message = "user 42 signed in with password hunter2"
  var buffer = LogBuffer()
  buffer.name = "main"
  buffer.logs = [log]
  whole.logBuffers = [buffer]
  var fd = FD()
  fd.path = "/data/user/0/app.crashcart.e2e/files/diary.txt"
  whole.openFds = [fd]
  whole.commandLine = ["app.crashcart.e2e", "--token=secret"]
  var dump = MemoryDump()
  dump.registerName = "x0"
  dump.memory = Data("a card number near the crash".utf8)
  whole.threads[whole.tid]?.memoryDump = [dump]
  let bytes: [UInt8] = try whole.serializedBytes()

  let keptBytes = try #require(keptTombstone(bytes))
  let kept = try Tombstone(serializedBytes: keptBytes)
  #expect(kept.logBuffers.isEmpty)
  #expect(kept.openFds.isEmpty)
  #expect(kept.commandLine.isEmpty)
  #expect(kept.threads[kept.tid]?.memoryDump.isEmpty == true)
  #expect(try read(keptBytes) == read(recordedBytes))
  #expect(keptTombstone(Array("----- pid 4242 at 2026-01-01 -----\n".utf8)) == nil)
}

/// A kept tombstone is the same bytes however its threads' map was built: a Dictionary's order differs between
/// processes, and the stored body is the same report's.
@Test func aKeptTombstoneWritesItsThreadsInOneOrder() throws {
  func tombstone(_ tids: [UInt32]) throws -> [UInt8] {
    var built = Tombstone()
    for tid in tids {
      built.threads[tid] = .init()
      built.threads[tid]?.id = Int32(tid)
      built.threads[tid]?.name = "thread \(tid)"
    }
    return try built.serializedBytes()
  }
  let tids = Array(UInt32(1)...64)
  let kept = try [tids, tids.reversed(), tids.shuffled()].map {
    try #require(keptTombstone(try tombstone($0)))
  }
  #expect(kept[0] == kept[1])
  #expect(kept[0] == kept[2])
}
