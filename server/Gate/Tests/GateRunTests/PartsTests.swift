import Foundation
import Testing

@testable import GateRun

private let broken = Part("two", holds: "two") { steps in
  steps.step("unit") { throw Refused("unit broke") }
  steps.step("slow") {}
  steps.step("fuzz") { throw Refused("fuzz broke") }
}
private let one = Part("one", holds: "one") { $0.step("unit") { throw Refused("broke") } }
private let check = Part("check", holds: "check") { steps in
  steps.step("early") { throw Refused("broke") }
  throw Refused("the layout is another")
}
private let clean = Part("clean", holds: "its tests") { $0.step("unit") {} }

private func gate(_ parts: [Part]) -> (status: Int32, said: [Line]) {
  var said: [Line] = []
  let status = runGate(parts) { said.append($0) }
  return (status, said)
}

@Test func everyFailingStepOfEveryPartIsNamedInOneRun() {
  let (status, said) = gate([broken, one, clean])
  #expect(status == 1)
  #expect(
    said == [
      .failed("two: unit failed: unit broke"), .failed("two: fuzz failed: fuzz broke"),
      .failed("one: unit failed: broke"), .passed("clean: its tests clean"),
      .failed("gate: failed at two/unit two/fuzz one/unit"),
    ])
}

@Test func aFailingCheckEndsTheGateWhereItIs() {
  let (status, said) = gate([one, check, clean])
  #expect(status == 1)
  #expect(said.last == .failed("gate: stopped at a check of check; failed at one/unit check/early"))
  #expect(said.contains(.failed("check: the layout is another")))
  #expect(!said.contains(.passed("clean: its tests clean")))
}

@Test func aGateOfCleanPartsPasses() {
  let (status, said) = gate([clean])
  #expect(status == 0)
  #expect(said == [.passed("clean: its tests clean"), .passed("gate: every part passed: clean")])
}

@Test func aProgramThatDoesNotEndWithZeroIsRefused() throws {
  #expect(throws: Refused.self) { try run(["false"]) }
  #expect(throws: Refused.self) { try run(["no-such-program-of-the-gate"]) }
  #expect(throws: Refused.self) { _ = try answer(["sh", "-c", "echo half; exit 3"]) }
  try run(["true"])
  #expect(try answer(["sh", "-c", "echo a; echo \"$B\""], environment: ["B": "b"]) == "a\nb")
}

@Test func aProgramsEndAndBothItsOutputsAreAnswered() throws {
  let failed = try attempt(["sh", "-c", "echo out; echo err >&2; exit 3"])
  #expect(failed.end == .exited(3))
  #expect(failed.text == "out\nerr")
  #expect(try attempt(["sh", "-c", "kill -9 $$"]).end == .signaled(9))
}

@Test func aProgramStillRunningAfterItsTimeHasNoEnd() throws {
  #expect(try Running(["sleep", "1"]).wait(upTo: 0.1) == nil)
  #expect(try Running(["sh", "-c", "exit 4"]).wait(upTo: 10) == .exited(4))
}

@Test func aWaitTheSystemRefusesIsNoEnd() {
  // this process's own pid is no child of it
  #expect(throws: Refused.self) { try Running.ended(getpid(), options: 0) }
}
