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
