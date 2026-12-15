import Domain
import Foundation
import OneDB
import Synchronization
import Testing

@testable import Store

/// A SQLite file of the test's own.
func makeStore() async throws -> (Store, path: String) {
  let folder = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let path = folder.appending(path: "crashcart.db").path
  try await Store.make(at: path)
  return (try await Store(path: path), path)
}

struct Planted: Error {}

@Test func aDatabaseMadeOnceKeepsWhatWasWritten() async throws {
  let (store, path) = try await makeStore()
  let id = try await store.write { tx in try tx.insertProject(slug: "shop-ios") }
  let reopened = try await Store(path: path)
  let projects = try await reopened.read { tx in try tx.projects() }
  #expect(projects.map(\.slug) == ["shop-ios"])
  #expect(projects.map(\.id) == [id].compactMap { $0 })
}

@Test func aWriteThatThrowsLeavesNothing() async throws {
  let (store, _) = try await makeStore()
  await #expect(throws: Planted.self) {
    try await store.write { tx in
      _ = try tx.insertProject(slug: "a")
      throw Planted()
    }
  }
  #expect(try await store.read { tx in try tx.projects() } == [])
}

@Test func aSlugNamesOneProject() async throws {
  let (store, _) = try await makeStore()
  let first = try await store.write { tx in try tx.insertProject(slug: "a") }
  let second = try await store.write { tx in try tx.insertProject(slug: "a") }
  #expect(first != nil)
  #expect(second == nil)
}

/// Hazard 7: words are rendered at the edge, so a TEXT column holds only what a person, an agent or a client wrote,
/// or a name: an identifier, a raw value of a plain enum, a body's key. A JSON column is declared JSONTEXT.
let textColumns: [String: String] = [
  "api_tokens.name": "the name a person gave the token",
  "api_tokens.scope": "TokenScope's raw value",
  "batches.batch_id": "the SDK's id of the batch",
  "finding_log.author": "the token name of who wrote the entry",
  "group_installs.install_id": "the SDK's install id",
  "group_shares.dimension": "a share's dimension, a raw value",
  "group_shares.value": "what the client sent for that dimension (an OS version, a device model)",
  "groups.fingerprint": "a hash of the client's frames",
  "groups.title": "the client's exception and frame, as it wrote them",
  "ingest_keys.key": "a key the server made, which apps send",
  "kept_installs.install_id": "the SDK's install id",
  "lines.blob_key": "a body's key",
  "lines.install_id": "the SDK's install id",
  "notifications.reason": "PersonReason's raw value",
  "projects.slug": "the name a person gave the project",
  "releases.build": "the build the client sent",
  "releases.version": "the version the client sent",
  "reports.blob_key": "a body's key",
  "reports.dedupe_key": "a report's identity",
  "reports.install_id": "the SDK's install id",
  "reports.kind": "ReportKind's raw value",
  "symbol_files.blob_key": "a body's key",
  "symbol_files.debug_id": "the id read from the file",
  "symbol_files.kind": "SymbolFileKind's raw value",
  "symbolless_binaries.name": "the binary's file name a person declared",
  "symbolless_binaries.reason": "why a person declared it",
  "tool_days.token": "a token's name",
  "tool_days.tool": "a tool's name",
]

@Test func everyTextColumnIsOnTheAllowList() async throws {
  let (store, _) = try await makeStore()
  let columns = try await store.columns()
  let text = columns.filter { $0.declaredType == "TEXT" }.map { "\($0.table).\($0.name)" }.sorted()
  #expect(text == textColumns.keys.sorted())
  let types = Set(columns.map(\.declaredType))
  #expect(types == ["INTEGER", "TEXT", "JSONTEXT", "BLOB"])
}

let project = ProjectID(rawValue: 1)
let now = Timestamp(rawValue: 1_796_939_940_123_456)
let launch = ReportLaunch(counts: true, osVersion: "14", deviceModel: "Pixel 8", appBinaries: [])

@Test func aBatchIsStoredOnce() async throws {
  let (store, _) = try await makeStore()
  let stored = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    return [
      try tx.insertBatch(project: project, batchID: "b1", at: now),
      try tx.insertBatch(project: project, batchID: "b1", at: now),
    ]
  }
  #expect(stored == [true, false])
}

@Test func aReleaseGathersItsDebugIDsAsSortedJSON() async throws {
  let (store, _) = try await makeStore()
  let r8 = DebugID(kind: .r8Mapping, id: "d479")
  let elf = DebugID(kind: .elf, id: "0a1b")
  let ids = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    return [
      try tx.release(project: project, version: "1.4.0", build: "212", debugIDs: [r8]),
      try tx.release(project: project, version: "1.4.0", build: "212", debugIDs: [elf, r8]),
    ]
  }
  #expect(ids == [ReleaseID(rawValue: 1), ReleaseID(rawValue: 1)])
  // a report's frame names the library's file, which a declaration takes
  try await store.write { tx in
    try tx.addDebugIDs([NamedDebugID(elf, binary: "libshop.so")], to: ReleaseID(rawValue: 1))
  }
  let rows = try await store.storedValues(
    ["debug_ids", "registered_at"], "SELECT debug_ids, registered_at FROM releases")
  #expect(
    rows == [
      [
        #"TEXT [{"binary":"libshop.so","id":"0a1b","kind":"elf"},{"id":"d479","kind":"r8Mapping"}]"#,
        "NULL",
      ]
    ])
}

@Test func aDeclaredSymbollessBinaryIsOneRowAndGoesWithItsProject() async throws {
  let (store, _) = try await makeStore()
  let at = Timestamp(rawValue: 5)
  let made = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    return [
      try tx.declareSymbolless("libvendor.so", project: project, reason: "stripped", at: at),
      try tx.declareSymbolless("libvendor.so", project: project, reason: "again", at: at),
    ]
  }
  #expect(made == [true, false])
  #expect(
    try await store.read { tx in try tx.symbollessBinaries(project: project) } == [
      SymbollessBinary(name: "libvendor.so", reason: "stripped", declaredAt: at)
    ])
  let undone = try await store.write { tx in
    [
      try tx.undeclareSymbolless("libvendor.so", project: project),
      try tx.undeclareSymbolless("libvendor.so", project: project),
    ]
  }
  #expect(undone == [true, false])
  try await store.write { tx in
    _ = try tx.declareSymbolless("libvendor.so", project: project, reason: "stripped", at: at)
    try tx.deleteProject(project)
  }
  #expect(try await store.storedValues(["name"], "SELECT name FROM symbolless_binaries").isEmpty)
}

@Test func aReleasesDistinctInstallsAreCountedToTheirLimit() async throws {
  let (store, _) = try await makeStore()
  let counts = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    return try [1, 2, 1, 3, 4].map { try tx.addInstall($0, to: release) }
  }
  #expect(counts == [1, 2, nil, 3, 4])
  let last = try await store.write { tx in
    try tx.db.execute("UPDATE releases SET installs = \(maxCountedInstalls - 1)")
    let release = ReleaseID(rawValue: 1)
    return try [5, 6].map { try tx.addInstall($0, to: release) }
  }
  #expect(last == [maxCountedInstalls, nil], "the rows stop there, so a release holds no more")
}

/// An install swept and counted again would be growth that never was; an install's id is another matter, and goes with
/// its day however far back a round still reads the counts.
@Test func theSweepLeavesAReleasesCountedInstallsAndTakesTheInstallsNamedByHour() async throws {
  let (store, _) = try await makeStore()
  let hour: Int64 = 3_600_000_000
  let (again, installs) = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    _ = try tx.addInstall(1, to: release)
    _ = try tx.group(project: project, fingerprint: "f", title: "t", release: release)
    for (install, at) in [("gone", now.adding(-hour)), ("kept", now)] {
      try tx.db.execute(
        """
        INSERT INTO group_installs (group_id, hour, install_id) VALUES (1, \(at.hour), \(install))
        """)
    }
    _ = try tx.sweep(eventsBefore: now, aggregatesBefore: now.adding(-20 * 24 * hour))
    return (try tx.addInstall(1, to: release), try tx.read.installs(of: release))
  }
  #expect(again == nil)
  #expect(installs == 1)
  let named = try await store.storedValues(
    ["install_id"], "SELECT install_id FROM group_installs")
  #expect(named == [["TEXT kept"]])
}

@Test func aDeployFollowsTheProjectsLatestAndStoresItsJSON() async throws {
  let (store, _) = try await makeStore()
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let first = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    let second = try tx.release(project: project, version: "2", build: "2", debugIDs: [])
    _ = try tx.insertDeploy(
      of: first, project: project, at: now, range: .unknown(reason: .baseline),
      verification: .watching(nextLookAt: now))
    _ = try tx.insertDeploy(
      of: second, project: project, at: now, range: .known(commits: [CommitSHA(rawValue: "4c17")]),
      verification: .watching(nextLookAt: now))
  }
  let rows = try await store.storedValues(
    ["id", "release_id", "at", "previous_id", "range", "verification"],
    "SELECT id, release_id, at, previous_id, range, verification FROM deploys ORDER BY id")
  #expect(
    rows == [
      [
        "INTEGER 1", "INTEGER 1", "INTEGER 1796939940123456", "NULL",
        #"TEXT {"unknown":{"reason":"baseline"}}"#,
        #"TEXT {"watching":{"nextLookAt":1796939940123456}}"#,
      ],
      [
        "INTEGER 2", "INTEGER 2", "INTEGER 1796939940123456", "INTEGER 1",
        #"TEXT {"known":{"commits":["4c17"]}}"#,
        #"TEXT {"watching":{"nextLookAt":1796939940123456}}"#,
      ],
    ])
}

/// The sweep holds the minutes by when a round began and by the verdict before it, not by its deploy.
@Test func aRoundBeginsAtItsOwnTimeAndKeepsTheVerdictBefore() async throws {
  let (store, _) = try await makeStore()
  let later = now.adding(60 * 86_400_000_000)
  let evidence = Evidence(
    round: Round(number: 1, from: now, installs: 4), lookedAt: now.adding(3_600_000_000),
    before: Exposure(sessions: 100, crashed: 2), after: Exposure(sessions: 130, crashed: 0),
    sessionsToDecide: 100, regressions: [], unsymbolicated: .none)
  let (watched, due, decided, rows) = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    let deploy = try tx.insertDeploy(
      of: release, project: project, at: now, range: .unknown(reason: .baseline),
      verification: .watching(nextLookAt: now))
    let watching = try tx.read.decidedDeploy(of: release)
    try tx.setVerification(.decided(verdict: .pass, evidence: evidence), of: deploy)
    let decided = try tx.read.decidedDeploy(of: release)
    try tx.beginRound(of: deploy, at: later, nextLookAt: later)
    return (
      try tx.read.watchedDeploys(), try tx.read.dueDeploys(now: later),
      [watching, decided],
      try tx.read.deploys(project: project, from: now, to: now, limit: 1)
    )
  }
  #expect(watched == due)
  #expect(due.map(\.round) == [Round(number: 2, from: later, installs: 0)])
  #expect(due.map(\.lastVerdictAt) == [evidence.lookedAt])
  #expect(
    decided.map(\.?.installs) == [nil, 4], "a deploy still watching has no verdict to outgrow")
  #expect(rows.map(\.earlierVerdicts) == [[EarlierVerdict(verdict: .pass, evidence: evidence)]])
  #expect(rows.map(\.roundFrom) == [later])
}

@Test func sessionsAreCountedByTheMinute() async throws {
  let (store, _) = try await makeStore()
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    try tx.countSession(project: project, release: release, at: now)
    try tx.countSession(project: project, release: release, at: now)
  }
  let rows = try await store.storedValues(
    ["minute", "sessions", "crashed"], "SELECT minute, sessions, crashed FROM session_minutes")
  #expect(rows == [["INTEGER 29948999", "INTEGER 2", "INTEGER 0"]])
}

@Test func aReportIsStoredOnceByItsDedupeKeyAndWaits() async throws {
  let (store, _) = try await makeStore()
  let stored = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    return try ["k1", "k1", "k2"].map {
      try tx.insertReport(
        project: project, release: release, install: "i1", at: now, kind: .androidExit,
        dedupeKey: $0, blobKey: "reports/\($0)", launch: launch)
    }
  }
  #expect(stored == [true, false, true])
  #expect(try await store.read { tx in try tx.waitingReports() } == 2)
  let rows = try await store.storedValues(
    ["kind", "symbolication"], "SELECT kind, symbolication FROM reports WHERE id = 1")
  #expect(rows == [["TEXT androidExit", #"TEXT {"waiting":{}}"#]])
}

@Test func toolCallsAreCountedByDayToolAndToken() async throws {
  let (store, _) = try await makeStore()
  let token = TokenName(rawValue: "daily-agent")
  try await store.write { tx in
    try tx.countToolCall(tool: "logs", token: token, day: 9)
    try tx.countToolCall(tool: "logs", token: token, day: 10)
    try tx.countToolCall(tool: "logs", token: token, day: 10)
    try tx.countToolCall(tool: "projects", token: token, day: 10)
  }
  let counts = try await store.read { tx in try tx.toolCalls(fromDay: 10) }
  #expect(counts.map(\.tool) == ["logs", "projects"])
  #expect(counts.map(\.calls) == [2, 1])
}

@Test func deletingAProjectTakesItsRows() async throws {
  let (store, _) = try await makeStore()
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    try tx.insertIngestKey("k", project: project, at: now)
    _ = try tx.insertBatch(project: project, batchID: "b", at: now)
    _ = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    try tx.deleteProject(project)
  }
  let left = try await store.storedValues(
    ["rows"],
    """
    SELECT (SELECT COUNT(*) FROM ingest_keys) + (SELECT COUNT(*) FROM batches)
    + (SELECT COUNT(*) FROM releases) AS rows
    """)
  #expect(left == [["INTEGER 0"]])
}

@Test func theQueueIsReadInIdOrderThroughItsIndex() async throws {
  let (store, _) = try await makeStore()
  #expect(try "'\(storedJSON(Symbolication.waiting))'" == waitingLiteral.text)
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    for key in ["k1", "k2"] {
      _ = try tx.insertReport(
        project: project, release: release, install: "i1", at: now, kind: .androidExit,
        dedupeKey: key, blobKey: "reports/\(key)", launch: launch)
    }
  }
  #expect(try await store.read { tx in try tx.nextDueReport(now: now) }?.blobKey == "reports/k1")
  try await store.write { tx in
    try tx.setSymbolication(.raw(.notAnExitRecord), of: ReportID(rawValue: 1))
  }
  #expect(try await store.read { tx in try tx.nextDueReport(now: now) }?.blobKey == "reports/k2")
  #expect(
    try await store.read { tx in try tx.report(ReportID(rawValue: 1)) }?.symbolication
      == .raw(.notAnExitRecord))
  let plan = try await store.storedValues(
    ["detail"], "EXPLAIN QUERY PLAN \(sql: waitingReport)")
  #expect(plan.flatMap { $0 }.contains { $0.contains("reports_waiting") }, "\(plan)")
}

@Test func symbolFilesAreFoundByIdAndKind() async throws {
  let (store, _) = try await makeStore()
  let elf = DebugID(kind: .elf, id: "ebd9")
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    try tx.upsertSymbolFile(project: project, debugID: elf, blobKey: "symbols/1/old", at: now)
    try tx.upsertSymbolFile(project: project, debugID: elf, blobKey: "symbols/1/ebd9", at: now)
  }
  let found = try await store.read { tx in
    try tx.symbolFiles(
      project: project, ids: [elf, DebugID(kind: .machO, id: "ebd9"), DebugID(kind: .elf, id: "x")])
  }
  #expect(found == [StoredSymbolFile(debugID: elf, blobKey: "symbols/1/ebd9")])
}

@Test func aGroupsInstallsAreExactUpToTheirCapAnHour() async throws {
  let (store, _) = try await makeStore()
  let counted = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    let group = try tx.group(project: project, fingerprint: "f", title: "t", release: release)
    #expect(try tx.group(project: project, fingerprint: "f", title: "t", release: release) == group)
    return try (0...installsPerHour).map { index in
      let report = WaitingReport(
        id: ReportID(rawValue: Int64(index + 1)), projectID: project, releaseID: release,
        installID: "i\(index)", receivedAt: now, kind: .androidExit, blobKey: "r\(index)",
        launch: launch, attempts: 0)
      return try tx.countError(report, in: group).inRelease
    }
  }
  #expect(counted == Array(1...installsPerHour + 1))
  let installs = try await store.read { tx in
    try tx.groupInstalls(GroupID(rawValue: 1), fromHour: 0, toHour: .max)
  }
  #expect(installs == GroupInstalls(installs: installsPerHour, isAtLeast: true))
  let shares = try await store.storedValues(
    ["dimension", "value", "count"],
    "SELECT dimension, value, count FROM group_shares ORDER BY dimension")
  #expect(
    shares == [
      ["TEXT device_model", "TEXT Pixel 8", "INTEGER 11"],
      ["TEXT os_version", "TEXT 14", "INTEGER 11"],
    ])
}

@Test func unsymbolicatedErrorsAreCountedByReleaseAndMinuteWithTheFilesTheyLacked() async throws {
  let (store, _) = try await makeStore()
  let library = DebugID(kind: .elf, id: "ab")
  let mapping = DebugID(kind: .r8Mapping, id: "m1")
  let minute: Int64 = 60_000_000
  let counted = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    func report(_ id: Int64, minutesLater: Int64) -> WaitingReport {
      WaitingReport(
        id: ReportID(rawValue: id), projectID: project, releaseID: release, installID: "i1",
        receivedAt: now.adding(minutesLater * minute), kind: .androidExit, blobKey: "r\(id)",
        launch: launch, attempts: 0)
    }
    return [
      try tx.countUnsymbolicated(report(1, minutesLater: 0), missing: [library]),
      try tx.countUnsymbolicated(report(2, minutesLater: 0), missing: [library]),
      try tx.countUnsymbolicated(report(3, minutesLater: 5), missing: [library, mapping]),
    ]
  }
  #expect(counted == [1, 2, 3])
  let release = ReleaseID(rawValue: 1)
  let whole = try await store.read { tx in
    try tx.unsymbolicated(release: release, minutes: now.minute...now.minute + 5)
  }
  #expect(whole == Unsymbolicated(errors: 3, missing: [library, mapping]))
  let first = try await store.read { tx in
    try tx.unsymbolicated(release: release, minutes: now.minute - 9...now.minute + 4)
  }
  #expect(first == Unsymbolicated(errors: 2, missing: [library]))
  let none = try await store.read { tx in
    try tx.unsymbolicated(release: ReleaseID(rawValue: 2), minutes: 0...Int64.max)
  }
  #expect(none == .none)
  // swept with the other counts of its minutes
  _ = try await store.write { tx in
    try tx.sweep(eventsBefore: now, aggregatesBefore: now.adding(minute))
  }
  let left = try await store.read { tx in
    try tx.unsymbolicated(release: release, minutes: 0...Int64.max)
  }
  #expect(left == Unsymbolicated(errors: 1, missing: [library, mapping]))
}

/// The hour's kept bodies of a release's unsymbolicated errors are its read reports with a body and no group: not
/// another release's, not one still waiting, not a kill, whose body went.
@Test func aReleasesKeptUnsymbolicatedBodiesAreItsReadReportsWithABodyAndNoGroup() async throws {
  let (store, _) = try await makeStore()
  let read = Symbolication.done(Resolved(outcome: .crash, unreadTrace: nil, exceptions: []))
  let kept = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    let other = try tx.release(project: project, version: "2", build: "2", debugIDs: [])
    for (key, of) in [("k1", release), ("k2", release), ("k3", release), ("k4", other)] {
      _ = try tx.insertReport(
        project: project, release: of, install: "i1", at: now, kind: .androidExit, dedupeKey: key,
        blobKey: "reports/\(key)", launch: launch)
    }
    // k1 and k4 are read and keep their bodies; k2 is a kill, read and its body gone; k3 still waits
    for id: Int64 in [1, 2, 4] {
      try tx.setSymbolication(read, of: ReportID(rawValue: id))
    }
    try tx.dropBody(of: ReportID(rawValue: 2))
    return try tx.read.keptUnsymbolicatedBodies(of: release, inHourOf: now)
  }
  #expect(kept == 1)
}

@Test func aFailedReadIsSkippedUntilItIsDue() async throws {
  let (store, _) = try await makeStore()
  let failed = FailedRead(
    file: .symbolFile(DebugID(kind: .elf, id: "ab")), earlierAttempts: 2, now: now)
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let release = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    for key in ["k1", "k2"] {
      _ = try tx.insertReport(
        project: project, release: release, install: "i1", at: now, kind: .androidExit,
        dedupeKey: key, blobKey: "reports/\(key)", launch: launch)
    }
    try tx.setSymbolication(.failed(failed), of: ReportID(rawValue: 1))
  }
  let before = try await store.read { tx in try tx.nextDueReport(now: now) }
  #expect(before?.blobKey == "reports/k2")
  try await store.write { tx in
    try tx.setSymbolication(.raw(.notAnExitRecord), of: ReportID(rawValue: 2))
  }
  #expect(try await store.read { tx in try tx.nextDueReport(now: now) } == nil)
  let due = try await store.read { tx in try tx.nextDueReport(now: failed.nextTryAt) }
  #expect(due?.blobKey == "reports/k1")
  #expect(due?.attempts == 3)
  let plan = try await store.storedValues(
    ["detail"], "EXPLAIN QUERY PLAN \(sql: failedReport(dueAt: now))")
  #expect(plan.flatMap { $0 }.contains { $0.contains("reports_failed") }, "\(plan)")
}

@Test func debugIDsOfAReleaseDeletedMeanwhileThrow() async throws {
  let (store, _) = try await makeStore()
  await #expect(throws: StoreError.noRelease(ReleaseID(rawValue: 9))) {
    try await store.write { tx in
      try tx.addDebugIDs(
        [NamedDebugID(DebugID(kind: .elf, id: "ab"), binary: nil)], to: ReleaseID(rawValue: 9))
    }
  }
}

@Test func aGroupsReportsAreFoundThroughAnIndex() async throws {
  let (store, _) = try await makeStore()
  let plan = try await store.storedValues(
    ["detail"],
    """
    EXPLAIN QUERY PLAN SELECT COUNT(*) FROM reports WHERE group_id = 1 AND blob_key IS NOT NULL
    AND received_at >= 0 AND received_at < 10
    """)
  #expect(plan.flatMap { $0 }.contains { $0.contains("reports_by_group") }, "\(plan)")
}

/// What a read's body met: its query stopped by the interrupt (true), or run to its end (false).
final class QueryEnd: Sendable {
  let interrupted = Mutex<Bool?>(nil)
}

@Test func aReadPastItsTimeLimitIsInterrupted() async throws {
  let (store, _) = try await makeStore()
  let end = QueryEnd()
  await #expect(throws: StoreError.timedOut(.milliseconds(100))) {
    try await store.read(within: .milliseconds(100)) { tx in
      do {
        // a billion rows: minutes on any machine, so only the interrupt ends it within the limit
        let count = try tx.count(
          """
          WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1000000000)
          SELECT COUNT(*) FROM n
          """)
        end.interrupted.withLock { $0 = false }
        return count
      } catch {
        end.interrupted.withLock { $0 = true }
        throw error
      }
    }
  }
  // nil when the limit passed before the body ran, which a loaded machine allows; false only when the query ran to
  // its end, past the limit
  #expect(end.interrupted.withLock { $0 } != false)
  #expect(try await store.read(within: .seconds(3_600)) { tx in try tx.count("SELECT 7") } == 7)
}

@Test func aReadNoReaderIsFreeForSaysSoAndNotThatItsQuestionWasLong() async throws {
  let (store, _) = try await makeStore()
  let running = AsyncStream<Void>.makeStream()
  let answer = DispatchSemaphore(value: 0)
  try await withThrowingTaskGroup { group in
    for _ in 0..<4 {
      group.addTask {
        try await store.read { _ in
          running.continuation.yield()
          answer.wait()
        }
      }
    }
    var held = 0
    for await _ in running.stream {
      held += 1
      if held == 4 { break }
    }
    await #expect(throws: StoreError.noReader(waited: .milliseconds(50))) {
      try await store.read(within: .milliseconds(50)) { tx in try tx.count("SELECT 7") }
    }
    for _ in 0..<4 { answer.signal() }
    try await group.waitForAll()
  }
}

@Test func aColumnHoldingNoValueOfItsTypeIsRefused() async throws {
  let (store, _) = try await makeStore()
  await #expect(throws: StoreError.unknownValue(column: "scope", type: "TokenScope")) {
    _ = try await store.write { tx in
      try tx.db.execute(
        "INSERT INTO api_tokens (name, hash, scope, created_at) VALUES ('a', x'00', 'everything', 1)"
      )
      return try tx.read.apiTokens()
    }
  }
}

@Test func aDatabaseHalfMadeLeavesNoFile() async throws {
  let folder = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)")
  let path = folder.appending(path: "crashcart.db").path
  // a directory where SQLite keeps its log: the file is made, and the tables are not
  try FileManager.default.createDirectory(atPath: path + "-wal", withIntermediateDirectories: true)
  await #expect(throws: (any Error).self) { try await Store.make(at: path) }
  #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func makingADatabaseWhereOneIsTouchesNothing() async throws {
  let (store, path) = try await makeStore()
  _ = try await store.write { tx in try tx.insertProject(slug: "a") }
  await #expect(throws: StoreError.fileExists) { try await Store.make(at: path) }
  let reopened = try await Store(path: path)
  #expect(try await reopened.read { tx in try tx.projects() }.map(\.slug) == ["a"])
}

@Test func openingWhereNoDatabaseIsMakesNone() async throws {
  let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path
  await #expect(throws: StoreError.noFile) { _ = try await Store(path: path) }
  #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func aDatabaseOfAnotherSchemaIsRefused() async throws {
  let (store, path) = try await makeStore()
  _ = try await store.write { tx in try tx.db.execute("PRAGMA user_version = 2") }
  await #expect(throws: StoreError.otherSchema(version: 2)) { _ = try await Store(path: path) }
}

/// error_returned reads the newest finding of a group: verified, not by error_rate, whose fix leaves the group's
/// background rate, and by a fix the release's own registered commits hold.
@Test func aGroupIsReturnedOnlyWhileItsNewestFindingIsAVerifiedError() async throws {
  let (store, _) = try await makeStore()
  let round = Round(number: 1, from: now, installs: 4)
  let evidence = Evidence(
    round: round, lookedAt: now, before: Exposure(sessions: 0, crashed: 0),
    after: Exposure(sessions: 0, crashed: 0),
    sessionsToDecide: 100, regressions: [], unsymbolicated: .none)
  let fix = CommitSHA(rawValue: "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9")
  func returned(_ rules: [(GroupRule, FindingState)], registered: [CommitSHA] = [fix])
    async throws -> Bool
  {
    try await store.write { tx in
      try tx.db.execute("DELETE FROM findings")
      try tx.db.execute(
        "UPDATE releases SET commits = \(try storedJSON(registered)) WHERE id = 2")
      for (rule, state) in rules {
        let finding = try tx.openFinding(
          project: project,
          evidence: .regression(
            Regression(
              subject: .group(id: GroupID(rawValue: 1), rule: rule), before: 0, after: 1,
              expected: 0),
            deploy: DeployID(rawValue: 1), sessions: 4, round: round),
          verdict: evidence, by: "crashcart", at: now)
        try tx.move(
          finding, to: .fixed(commit: fix, declaredAt: now, by: TokenName(rawValue: "a")),
          by: "a", at: now)
        try tx.move(finding, to: state, by: "crashcart", at: now)
      }
      return try tx.read.groupWindowCounts(
        project: project, deploy: DeployID(rawValue: 2), release: ReleaseID(rawValue: 2),
        before: 0...10, after: 11...20, since: 11
      ).first?.wasVerified ?? false
    }
  }
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let first = try tx.release(project: project, version: "1", build: "1", debugIDs: [])
    let second = try tx.release(project: project, version: "2", build: "2", debugIDs: [])
    let group = try tx.group(project: project, fingerprint: "f", title: "t", release: first)
    try tx.db.execute(
      """
      INSERT INTO error_minutes (group_id, release_id, minute, count)
      VALUES (\(group.rawValue), \(second.rawValue), 15, 1)
      """)
  }
  let verified = FindingState.verified(byDeploy: DeployID(rawValue: 1), at: now)
  let dismissed = FindingState.dismissed(reason: "x", by: TokenName(rawValue: "a"), at: now)
  #expect(try await returned([(.newError, verified)]))
  #expect(!(try await returned([(.newError, verified)], registered: [])))
  #expect(!(try await returned([(.errorRate, verified)])))
  #expect(!(try await returned([(.newError, verified), (.errorReturned, dismissed)])))
}

@Test func theAttentionToolsReadsAreInTheirOrder() async throws {
  let (store, _) = try await makeStore()
  let agent = TokenName(rawValue: "a")
  @Sendable func time(_ seconds: Int64) -> Timestamp { now.adding(seconds * 1_000_000) }
  let read = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let ids = try (0..<3).map { _ in
      try tx.openOngoing(
        project: project,
        Ongoing(
          group: GroupID(rawValue: 1), events: 10,
          installs: GroupInstalls(installs: 3, isAtLeast: false), from: now, to: now),
        by: "crashcart", at: now)
    }
    // dismissed out of id order, and one before the window
    for (finding, seconds) in zip(ids, [20, 30, 5] as [Int64]) {
      try tx.move(
        finding, to: .dismissed(reason: "r", by: agent, at: time(seconds)), by: "a",
        at: time(seconds))
    }
    try tx.tell(.waiting, unsettled: [], of: ids[0], chats: [9, 7, 8, 6], at: now)
    // 6 was never refused, 7 refused after its delivery, 8 delivered after its refusal, 9 refused and never delivered
    for (chat, delivered, refused) in [(7, 5, 6), (8, 6, 5)] {
      try tx.db.execute(
        """
        UPDATE chats SET last_delivered_at = \(delivered), last_refused_at = \(refused) WHERE chat = \(chat)
        """)
    }
    try tx.db.execute("UPDATE chats SET last_refused_at = 1 WHERE chat = 9")
    return (
      dismissed: try tx.read.dismissedFindings(since: time(10)).map(\.0.id), ids: ids,
      chats: try tx.read.refusingChats()
    )
  }
  #expect(read.dismissed == [read.ids[1], read.ids[0]])
  #expect(read.chats == [7, 9])
}
