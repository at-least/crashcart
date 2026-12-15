import CrashcartWire
import Domain
import Foundation
import Testing

func json(_ value: some Encodable) throws -> String {
  String(decoding: try OneRPCWire.encoder.encode(value), as: UTF8.self)
}

let sha = CommitSHA(rawValue: "4c17d73f")
let token = TokenName(rawValue: "daily-agent")
let at = Timestamp(rawValue: 1_765_400_000_000_000)

/// A finding's subject and state are columns of Codable JSON (server/SPEC.md section 4): their words are the stored format.
@Test func aFindingsSubjectAndStateAreStoredAsThisJSON() throws {
  #expect(
    try json(FindingSubject.group(id: GroupID(rawValue: 7), rule: .newError))
      == #"{"group":{"id":7,"rule":"newError"}}"#)
  #expect(try json(FindingSubject.crashRate) == #"{"crashRate":{}}"#)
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
