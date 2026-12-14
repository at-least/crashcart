import OneGate
import ReleaseCheck
import Testing

@Test func aBinaryThatNeedsANewerGlibcThanTheBoxsIsRefused() throws {
  try refuseNewerGlibc(
    inObjdump: "0 DF *UND* (GLIBC_2.9) a\n0 DF *UND* (GLIBC_2.41) b\n(GLIBC_2.2.5) c")
  for newer in ["2.42", "2.41.1", "3.0"] {
    #expect(throws: Refused.self) {
      try refuseNewerGlibc(inObjdump: "(GLIBC_2.9) a\n(GLIBC_\(newer)) b")
    }
  }
  #expect(throws: Refused.self) { try refuseNewerGlibc(inObjdump: "") }
}

@Test func aLibraryThisMachineLacksIsRefused() throws {
  let text =
    "\tlinux-vdso.so.1 (0x1)\n\tlibz.so.1 => /lib/x86_64-linux-gnu/libz.so.1 (0x2)\n\t/lib64/ld.so (0x3)"
  #expect(try libraries(inLdd: text) == ["/lib/x86_64-linux-gnu/libz.so.1"])
  #expect(throws: Refused.self) { try libraries(inLdd: "\tlibcurl.so.4 => not found") }
}

@Test func aJournalsErrorLineIsRefusedButTheUnansweredGetMe() throws {
  let getMe = #"{"level":"error","msg":"telegram: getMe failed"}"# + "\n"
  try refuseErrors(inJournal: getMe + #"{"level":"info","msg":"sweep"}"# + "\n")
  #expect(throws: Refused.self) {
    try refuseErrors(inJournal: getMe + #"{"level":"error","msg":"worker: failed"}"# + "\n")
  }
  #expect(throws: Refused.self) { try refuseErrors(inJournal: "Fatal error: x\n") }
}

@Test func aHalfWrittenLastLineIsNotReadYet() throws {
  let text = #"{"level":"info","msg":"serve: listening","port":80}"# + "\n" + #"{"level":"in"#
  #expect(try journalLines(text).map(\.port) == [80])
}
