import Budget
import CraftedInputs
import Domain
import Foundation
import Reports
import Retrace
import Symbolicate
import Testing

let craftedID = String(repeating: "ab", count: 32)

/// A stack's frames each name a method that 200,000 methods of a mapping share.
@Test func anExceptionsFramesAreRetracedUpToItsBound() throws {
  let stack =
    "java.lang.Error: x\n"
    + String(repeating: "\tat a.a(r8-map-id-\(craftedID))\n", count: maxFramesPerException)
  let report = try readReport(.androidExit, body: exitBody(reason: 4, javaStackTrace: stack))
  let mapping = Crafted.mappingOfOneName(count: 200_000, mapID: craftedID)
  let resolved = try resolve(report, files: [DebugID(kind: .r8Mapping, id: craftedID): mapping])
  #expect(resolved.exceptions.map(\.frames.count) == [maxFramesPerException])
}

/// The processor's time `body` takes of its thread, which neither the machine's other work nor a wait adds to.
private func processorTime(_ body: () throws -> Void) rethrows -> Duration {
  func now() -> Duration {
    var time = timespec()
    unsafe clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
  }
  let start = now()
  try body()
  return now() - start
}

/// 64 causes name one mapping, whose parse is nearly all the work: a parse of it for each would take 65 times the one
/// measured here, on a slow machine as on a fast one.
@Test func aMappingIsParsedOnceForAReport() throws {
  let stack = Crafted.stackOfCauses(64, mapID: craftedID)
  let report = try readReport(.androidExit, body: exitBody(reason: 4, javaStackTrace: stack))
  let mapping = Crafted.largeMapping(classes: 5, members: 4_000, mapID: craftedID)
  let oneParse = try processorTime {
    var budget = WorkBudget(reading: mapping.count)
    _ = try Mapping(parsing: mapping, budget: &budget)
  }
  let whole = try processorTime {
    let resolved = try resolve(report, files: [DebugID(kind: .r8Mapping, id: craftedID): mapping])
    #expect(resolved.exceptions.count == 65)
  }
  #expect(whole < oneParse * 10, "\(whole) for the report, \(oneParse) for one parse")
}
