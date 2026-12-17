import Foundation
import Testing

@testable import SwiftDemangle

@Test(arguments: ["manglings.txt", "simplified-manglings.txt"])
func demanglerAcceptsWhatSwiftAccepts(file: String) async throws {
  let ms = try readManglings(file)
  let outcome = await onCooperativePool(within: .seconds(60)) {
    ms.compactMap { m -> String? in
      let bytes = Array(m.input.utf8)
      guard findMaybeMangled(bytes) == 0..<bytes.count else {
        return nil
      }
      // as swift-demangle does
      let name = m.input.hasPrefix("__") ? String(m.input.dropFirst()) : m.input
      var expected = Substring(m.expected)
      if expected.hasPrefix("{"), let classified = expected.range(of: "} ") {
        expected = expected[classified.upperBound...]
      }
      let hasTree = (try? demangleTree(name)) != nil
      let swiftPrints = expected != name
      return hasTree == swiftPrints
        ? nil : "\(file):\(m.lineNo) \(name): tree \(hasTree), Swift prints \(m.expected)"
    }
  }
  let mismatches = try #require(outcome, "\(file) did not demangle within a minute")
  #expect(mismatches == [])
}

/// swift-demangle sums a number's digits in a wrapping 32-bit int, so a number past Int32.max that wraps to a larger
/// one is answered, not refused; the answers are swift-demangle 6.4.3's.
@Test func aNumberPastInt32MaxWrapsAsSwiftDemangleDoes() throws {
  let answers = [
    ("$s$5000000000_", "705032705"),
    ("$s4main3fooL5000000000_yyF", "foo #705032706 () -> () in main"),
    (
      "$s1a4mainyyFTf0C5000000000_n",
      "function signature specialization <Arg[0] = [Same As Argument 705032704]> of a.main() -> ()"
    ),
  ]
  for (name, answer) in answers {
    #expect(try demangle(name, options: swiftDemangleOptions()) == answer, "\(name)")
  }
  #expect(throws: DemangleError.self) {
    try demangle("$s$2147483648_", options: swiftDemangleOptions())
  }
}

/// swift-demangle 6.4.3 matches a pack marker's parameter by its depth against the index and its index against the
/// depth, so a pack at depth 0, index 1 prints with no `each`; the answers are its own.
@Test func aMarkerIsMatchedAsSwiftDemangleMatchesIt() throws {
  #expect(
    try demangle("$s4main1fyyx_q_tRvzr0_lF", options: swiftDemangleOptions())
      == "main.f<each A, B>(A, B) -> ()")
  #expect(
    try demangle("$s4main1fyyx_q_tRv_r0_lF", options: swiftDemangleOptions())
      == "main.f<A, B>(A, B) -> ()")
}
