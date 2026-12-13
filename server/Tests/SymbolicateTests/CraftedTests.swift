import CraftedInputs
import Domain
import Reports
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

/// 64 causes name one 10 MB mapping: a parse of it for each takes minutes.
@Test(.timeLimit(.minutes(1)))
func aMappingIsParsedOnceForAReport() throws {
  let stack = Crafted.stackOfCauses(64, mapID: craftedID)
  let report = try readReport(.androidExit, body: exitBody(reason: 4, javaStackTrace: stack))
  let mapping = Crafted.largeMapping(classes: 40, members: 4_000, mapID: craftedID)
  let resolved = try resolve(report, files: [DebugID(kind: .r8Mapping, id: craftedID): mapping])
  #expect(resolved.exceptions.count == 65)
}
