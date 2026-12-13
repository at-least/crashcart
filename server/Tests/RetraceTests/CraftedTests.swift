import CraftedInputs
import Testing

@testable import Retrace

/// A frame with no line, whose name 200,000 methods share.
@Test func aFrameWithoutALineBecomesAtMostItsBoundOfFrames() throws {
  let mapping = try parse(Crafted.mappingOfOneName(count: 200_000, mapID: "ab"))
  let got = try remapAll(
    [ObfuscatedFrame(className: "a", method: "a", line: nil)], thrown: nil, using: [mapping])
  guard case .known(let frames)? = got.first else {
    Issue.record("a.a is not known: \(got)")
    return
  }
  #expect(frames.count == maxFramesPerFrame)
}
