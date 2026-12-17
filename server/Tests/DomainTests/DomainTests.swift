import Domain
import Foundation
import Testing
import VigilWire

func json(_ value: some Encodable) throws -> String {
  String(decoding: try OneRPCWire.encoder.encode(value), as: UTF8.self)
}

let sha = CommitSHA(rawValue: "4c17d73f")
let token = TokenName(rawValue: "daily-agent")
let at = Timestamp(rawValue: 1_765_400_000_000_000)

/// An exposure is stored inside a deploy's verification and a finding's evidence: each count a number, beside its
/// estimate.
@Test func anExposureIsStoredAsThisJSON() throws {
  let exposure = Exposure(
    sessions: Counted(sampled: Sampled(records: 2), estimated: Estimated(weight: 5.5)),
    crashed: Counted(sampled: Sampled(records: 1), estimated: Estimated(weight: 4)))
  #expect(
    try json(exposure)
      == #"{"crashed":{"estimated":4,"sampled":1},"sessions":{"estimated":5.5,"sampled":2}}"#)
}

/// A finding's subject and state are columns of Codable JSON (server/SPEC.md section 4): their words are the stored format.
@Test func aFindingsSubjectAndStateAreStoredAsThisJSON() throws {
  #expect(
    try json(FindingSubject.group(id: GroupID(rawValue: 7), rule: .newError))
      == #"{"group":{"id":7,"rule":"newError"}}"#)
  #expect(
    try json(FindingSubject.crashRate(service: ServiceID(rawValue: 2)))
      == #"{"crashRate":{"service":2}}"#)
  #expect(try json(FindingState.open) == #"{"open":{}}"#)
  #expect(
    try json(FindingState.fixed(commit: sha, declaredAt: at, by: token))
      == #"{"fixed":{"by":"daily-agent","commit":"4c17d73f","declaredAt":1765400000000000}}"#)
  #expect(
    try json(FindingState.verified(byDeploy: DeployID(rawValue: 3), at: at))
      == #"{"verified":{"at":1765400000000000,"byDeploy":3}}"#)
  #expect(
    try json(FindingState.dismissed(reason: "a test device", by: token, at: at))
      == #"{"dismissed":{"at":1765400000000000,"by":"daily-agent","reason":"a test device"}}"#)
  #expect(
    try json(Verdict.inconclusive(reason: .baseline)) == #"{"inconclusive":{"reason":"baseline"}}"#)
}

@Test func aStoredStateReadsBackAsItWasWritten() throws {
  let states: [FindingState] = [
    .open, .fixed(commit: sha, declaredAt: at, by: token),
    .verified(byDeploy: DeployID(rawValue: 3), at: at),
    .dismissed(reason: "a test device", by: token, at: at),
  ]
  let read = try JSONDecoder().decode(
    [FindingState].self, from: try OneRPCWire.encoder.encode(states))
  #expect(read == states)
}

@Test func timestampsOrderByTheirMicroseconds() {
  #expect(Timestamp(rawValue: 1) < Timestamp(rawValue: 2))
  #expect(!(Timestamp(rawValue: 2) < Timestamp(rawValue: 1)))
}

@Test func aFailedReadWaitsTwiceAsLongEachTimeUpToADay() {
  let now = Timestamp(rawValue: 1_000)
  let minute: Int64 = 60_000_000
  let waits = [0, 1, 2, 10, 11, 1_000].map {
    FailedRead(file: .body, earlierAttempts: $0, now: now).nextTryAt.rawValue - now.rawValue
  }
  #expect(
    waits == [minute, 2 * minute, 4 * minute, 1_024 * minute, 1_440 * minute, 1_440 * minute])
  #expect(FailedRead(file: .body, earlierAttempts: 0, now: now).attempts == 1)
  let late = Timestamp(rawValue: .max - 5)
  #expect(
    FailedRead(file: .body, earlierAttempts: 0, now: late).nextTryAt == Timestamp(rawValue: .max))
}

@Test func aSessionEndsCrashedByACrashAHangOrAVisibleKill() {
  #expect(Outcome.allCases.filter(\.crashesItsSession) == [.crash, .hang, .visibleKill])
}

@Test func aRateSetAgainKeepsTheOneBeforeWithWhenItChanged() throws {
  let half = try #require(SamplingRate(rawValue: 0.5))
  let changedAt = Timestamp(rawValue: 1_000_000_000)
  let settings = ServiceSettings.initial.settingRate(half, at: changedAt)
  #expect(settings.rate == half)
  #expect(settings.previousRate == PreviousRate(rate: .whole, changedAt: changedAt))
  // the same rate set again changes nothing, so the one before keeps its time
  #expect(settings.settingRate(half, at: changedAt.adding(1)) == settings)
  #expect([0, -0.5, 1.5, Double.nan].allSatisfy { SamplingRate(rawValue: $0) == nil })
}

@Test func aServicesKindIsToldByItsName() {
  #expect(ServiceKind(named: "ios") == .app)
  #expect(ServiceKind(named: "android") == .app)
  // a server's SDK is configured with any other name, letter case included
  #expect(ServiceKind(named: "iOS") == .server)
  #expect(ServiceKind(named: "api") == .server)
}

/// An expectation taken to another window is multiplied before it is divided, so a whole ratio stays whole: 7 over 100
/// sessions is 21 over 300, which `rose` compares 42 events with at its edge (42 ≥ 2 × 21). Divided first it is
/// 21.000000000000004, and 42 would no longer be a rise.
@Test func anExpectationRescaledByAWholeRatioStaysWhole() {
  let expected = Expected<Estimated>(count: 7)
    .rescaled(from: Estimated(weight: 100), to: Estimated(weight: 300))
  #expect(expected.count == 21)
  #expect(rose(WholeCount(problems: 42), expected: expected))
}

/// The crash rate's expectation is multiplied before it is divided too: 6 crashed of 100 sessions before predict
/// (6 + 1) × 300 / 100 = 21 of 300 after, which 42 crashes rose over at `rose`'s edge.
@Test func aCrashExpectationOverAWholeRatioStaysWhole() {
  let expected = smoothedExpectation(
    crashed: Sampled(records: 6), before: Sampled(records: 100), after: Sampled(records: 300))
  #expect(expected.count == 21)
  #expect(rose(Sampled(records: 42), expected: expected))
}
