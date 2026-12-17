import Testing

@testable import SwiftDemangle

@Test func decodePunycodeUTF8Decodes() {
  let cases = [
    ("foospace_liaADEDGcja", "`foo\u{00A0}space`"),
    ("caf_dma", "café"),
  ]
  for (input, want) in cases {
    let got = try? String(decoding: decodePunycodeUTF8(Array(input.utf8)), as: UTF8.self)
    #expect(got == want, "decodePunycodeUTF8(\(input))")
  }
}

/// The last two decode to the surrogate U+D900 and to U+110000, past Unicode, which swift-demangle 6.4.3 refuses too
/// (`$s4main006a_erEgyyF`, `$s4main007a_jACDpyyF`).
@Test(arguments: [
  [UInt8]("foo_9".utf8), [UInt8]("foo_a".utf8) + [0x80], [UInt8]("foo_b".utf8),
  [UInt8]("a_erEg".utf8),
  [UInt8]("a_jACDp".utf8),
])
func decodePunycodeUTF8Fails(input: [UInt8]) {
  #expect(throws: Failure.self) { try decodePunycodeUTF8(input) }
}
