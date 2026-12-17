import Budget
import CraftedInputs
import Testing

@testable import Tombstone

/// 100,000 frames and 100,000 mappings of other build ids: a scan of the mappings for each frame would draw a
/// step for each mapping it passes.
@Test func aFramesBiasIsFoundWithoutAScanOfTheMappings() throws {
  let trace = Crafted.tombstone(frames: 100_000, mappings: 100_000)
  var budget = WorkBudget(reading: trace.count)
  #expect(try readTombstone(trace, budget: &budget).frames.count == 100_000)
  // a field a step (the frames', their fields', the mappings' and theirs): a scan would be 10^10
  #expect(budget.stepsSpent < 1_000_000)
}
