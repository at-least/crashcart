import Foundation
import Testing

@testable import SwiftDemangle

private func demangled(_ name: String, _ options: DemangleOptions, onAStackOf bytes: Int) async
  -> Result<String, DemangleError>
{
  await withCheckedContinuation { continuation in
    let thread = Thread {
      continuation.resume(
        returning: Result { () throws(DemangleError) in try demangle(name, options: options) })
    }
    thread.stackSize = bytes
    thread.start()
  }
}

/// The deepest names the bounds accept, in each form the tests print, which a crash on the small stack would end the
/// run on.
@Test func theDeepestNamesDemangleOnA384KiBStack() async {
  for name in [nestedTuples(1364), nestedGenerics(768)] {
    for options in [DemangleOptions(), .simplifiedUI, swiftDemangleOptions()] {
      let got = await demangled(name, options, onAStackOf: 384 << 10)
      #expect((try? got.get()) != nil, "\(name.prefix(24))…: \(got)")
    }
  }
}

/// Each level is three nodes deep.
private func nestedTuples(_ levels: Int) -> String {
  "$sBf32_" + String(repeating: "_t", count: levels) + "N"
}

private func nestedGenerics(_ levels: Int) -> String {
  "$s4main" + String(repeating: "1AV", count: levels) + "y"
    + String(repeating: "_", count: levels - 1)
    + "G"
}

private func isRefusal(_ outcome: Result<String, DemangleError>?, _ want: (DemangleError) -> Bool)
  -> Bool
{
  guard case .failure(let error) = outcome else {
    return false
  }
  return want(error)
}

private func tooDeep(_ e: DemangleError) -> Bool {
  if case .tooDeep = e { true } else { false }
}

private func tooLong(_ e: DemangleError) -> Bool {
  if case .tooLong = e { true } else { false }
}

@Test func aTreePastItsDepthIsTooDeep() async throws {
  let atBound = try #require(await demangleWithin(nestedTuples(1364), DemangleOptions()))
  #expect(try atBound.get().contains("<<too complex>>"))
  let past = await demangleWithin(nestedTuples(1365), DemangleOptions())
  #expect(isRefusal(past, tooDeep), "\(String(describing: past).prefix(200))")
}

@Test func genericsPastTheirDepthAreTooDeep() async throws {
  let atBound = try #require(await demangleWithin(nestedGenerics(768), DemangleOptions()))
  #expect(throws: Never.self) { try atBound.get() }
  let past = await demangleWithin(nestedGenerics(769), DemangleOptions())
  #expect(isRefusal(past, tooDeep), "\(String(describing: past).prefix(200))")
}

@Test func aNamePastItsLengthIsTooLong() async throws {
  let identifier = String(repeating: "a", count: maxNameBytes - 11)
  let atBound = "$s4main\(identifier.count)" + identifier
  try #require(atBound.utf8.count == maxNameBytes)
  #expect(!isRefusal(await demangleWithin(atBound, DemangleOptions()), tooLong))
  let past = await demangleWithin(atBound + "V", DemangleOptions())
  #expect(isRefusal(past, tooLong), "\(String(describing: past).prefix(200))")
}

@Test func aTreeIsRefusedAsItGrowsPastItsDepth() throws {
  var chain = Node(.type)
  for _ in 1..<maxTreeDepth {
    chain = try Node(.type, children: [chain])
  }
  #expect(chain.height == maxTreeDepth)
  #expect(throws: Failure.tooDeep) { try Node(.type, children: [chain]) }

  var parent = try Node(.global, children: [Node(.type)])
  #expect(throws: Failure.tooDeep) {
    try parent.updateChild(at: 0) { (child) throws(Failure) in child = chain }
  }
}
