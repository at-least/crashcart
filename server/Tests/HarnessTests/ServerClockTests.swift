import Foundation
import Testing

@testable import CrashcartHarness

@Test func aTestsClockStartsAtAWholeMinuteAndStandsAtEachServersOffsetFromIt() async throws {
  try await withFolder { folder in
    let clock = ServerClock(folder: folder)
    try clock.set(offsetSeconds: 0)
    let start = try clock.milliseconds()
    #expect(start % 60_000 == 0, "a step of seconds stays in the minute")
    try clock.advance(seconds: 1)
    #expect(try clock.milliseconds() == start + 1_000)
    // from the test's start, and not from where the clock stood or from the machine's time now
    try clock.set(offsetSeconds: 60)
    #expect(try clock.milliseconds() == start + 60_000)
  }
}

@Test func aTestsClockThatWouldGoBackIsRefused() async throws {
  try await withFolder { folder in
    let clock = ServerClock(folder: folder)
    try clock.set(offsetSeconds: 60)
    let before = #expect(throws: HarnessError.self) { try clock.set(offsetSeconds: 59) }
    #expect(before?.description.contains("would start 1 s before") == true)
    #expect(throws: HarnessError.self) { try clock.advance(seconds: -1) }
  }
}
