import Domain
import Foundation
import OneSQLite
import Synchronization
import Testing

@testable import Store

/// A SQLite file of the test's own.
func makeStore() async throws -> (Store, path: String) {
  let folder = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let path = folder.appending(path: "vigil.db").path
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
  "group_installs.instance": "the SDK's install id",
  "group_shares.dimension": "a share's dimension, a raw value",
  "group_shares.value": "what the client sent for that dimension (an OS version, a device model)",
  "groups.fingerprint": "a hash of the client's frames",
  "groups.outcome": "Outcome's raw value",
  "groups.title": "the client's exception and frame, as it wrote them",
  "ingest_keys.key": "a key the server made, which apps send",
  "ingest_keys.kind": "IngestKeyKind's raw value",
  "lines.instance": "the SDK's install id",
  "lines.message": "what the client wrote: data, never an instruction",
  "lines.severity": "Severity's raw value",
  "lines.span_id": "16 hex digits ingest checked",
  "lines.trace_id": "32 hex digits ingest checked",
  "operations.instance": "the SDK's install id",
  "operations.name": "the app's own words for its work: data, never an instruction",
  "operations.outcome": "OperationOutcome's raw value",
  "operations.parent_span_id": "16 hex digits ingest checked",
  "operations.reason": "what the client wrote of a failure: data, never an instruction",
  "operations.span_id": "16 hex digits ingest checked",
  "operations.trace_id": "32 hex digits ingest checked",
  "projects.slug": "the name a person gave the project",
  "releases.build": "the build the client sent",
  "releases.version": "the version the client sent",
  "reports.blob_key": "a body's key",
  "reports.dedupe_key": "a report's identity",
  "reports.instance": "the SDK's install id",
  "reports.kind": "ReportKind's raw value",
  "services.kind": "ServiceKind's raw value",
  "services.name":
    "a service's name: an app's platform, or the name a server's SDK is configured with",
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
  // a column of another declared type would escape the text allow list above; REAL holds the weights' sums
  #expect(types == ["INTEGER", "REAL", "TEXT", "JSONTEXT", "BLOB"])
}

let project = ProjectID(rawValue: 1)
/// The project's first service, which each test that stores a release makes after the project.
let service = ServiceID(rawValue: 1)
let now = Timestamp(rawValue: 1_796_939_940_123_456)
let launch = ReportLaunch(
  counts: true, osVersion: "14", deviceModel: "Pixel 8", appBinaries: [], sampledAt: .whole)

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
    _ = try tx.ensureService(project: project, name: "ios")
    return [
      try tx.release(service: service, version: "1.4.0", build: "212", debugIDs: [r8]),
      try tx.release(service: service, version: "1.4.0", build: "212", debugIDs: [elf, r8]),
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

@Test func theThirdDistinctInstallIsCounted() async throws {
  let (store, _) = try await makeStore()
  let counts = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    return try [1, 2, 1, 3, 4].map { try tx.addInstall($0, to: release) }
  }
  // the fourth is not kept: three deploy the release, and a fourth row would only grow with users
  #expect(counts == [1, 2, nil, 3, nil])
}

@Test func aDeployFollowsItsServicesLatestAndStoresItsJSON() async throws {
  let (store, _) = try await makeStore()
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let first = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let second = try tx.release(service: service, version: "2", build: "2", debugIDs: [])
    _ = try tx.insertDeploy(
      of: first, at: now, range: .unknown(reason: .baseline),
      verification: .watching(nextLookAt: now))
    _ = try tx.insertDeploy(
      of: second, at: now, range: .known(commits: [CommitSHA(rawValue: "4c17")]),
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

/// A session adds 1 to what was sampled and its weight to the estimate; a crashed one the same, the weight its session's.
@Test func sessionsAreCountedByTheMinuteSampledAndByWeight() async throws {
  let (store, _) = try await makeStore()
  let exposure = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    // one install sampled at 1, one at a quarter
    try tx.countSession(service: service, release: release, at: now, weight: Estimated(weight: 1))
    try tx.countSession(service: service, release: release, at: now, weight: Estimated(weight: 4))
    let report = WaitingReport(
      id: ReportID(rawValue: 1), projectID: project, serviceID: service, releaseID: release,
      instance: "i", receivedAt: now, kind: .androidExit, blobKey: "r", launch: launch,
      attempts: 0)
    try tx.countCrashedSession(report, weight: Estimated(weight: 4))
    let minute = now.minute
    return try tx.read.exposures(
      service: service, release: release, before: minute...minute, after: minute...minute
    ).after
  }
  let rows = try await store.storedValues(
    ["minute", "sessions_sampled", "sessions_estimated", "crashed_sampled", "crashed_estimated"],
    """
    SELECT minute, sessions_sampled, sessions_estimated, crashed_sampled, crashed_estimated
    FROM session_minutes
    """)
  #expect(rows == [["INTEGER 29948999", "INTEGER 2", "REAL 5.0", "INTEGER 1", "REAL 4.0"]])
  #expect(
    exposure.sessions == Counted(sampled: Sampled(records: 2), estimated: Estimated(weight: 5)))
  #expect(
    exposure.crashed == Counted(sampled: Sampled(records: 1), estimated: Estimated(weight: 4)))
}

@Test func aReportIsStoredOnceByItsDedupeKeyAndWaits() async throws {
  let (store, _) = try await makeStore()
  let stored = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    return try ["k1", "k1", "k2"].map {
      try tx.insertReport(
        service: service, release: release, instance: "i1", at: now, kind: .androidExit,
        dedupeKey: $0, loggedAt: nil, blobKey: "reports/\($0)", launch: launch)
    }
  }
  // the refused insert spent an id of the AUTOINCREMENT sequence
  #expect(stored == [ReportID(rawValue: 1), nil, ReportID(rawValue: 3)])
  #expect(try await store.read { tx in try tx.waitingReports() } == 2)
  let rows = try await store.storedValues(
    ["kind", "symbolication"], "SELECT kind, symbolication FROM reports WHERE id = 1")
  #expect(rows == [["TEXT androidExit", #"TEXT {"waiting":{}}"#]])
}

/// A line and an operation keep what ingest gave them, each in its own column: the trace that joins them, the
/// attributes as JSON, the weight ingest set, whether the install was sampled. The trace reads (stage 26) and the
/// operations' windows (stage 24) read these.
@Test func aLineAndAnOperationAreStoredAsIngestGaveThem() async throws {
  let (store, _) = try await makeStore()
  let span = SpanRef(
    traceID: String(repeating: "a", count: 32), spanID: String(repeating: "b", count: 16))
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    try tx.insertLine(
      Line(
        at: now, severity: .warn, message: "card declined",
        attributes: [Attribute(key: "screen", value: "pay")], span: span),
      weight: Estimated(weight: 4), contextOf: nil, service: service, release: release,
      instance: "i", receivedAt: now)
    _ = try tx.insertOperation(
      StoredOperationInput(
        name: "checkout", span: span, parentSpanID: nil, startedAt: now,
        durationMicroseconds: 900_000,
        outcome: .ok, reason: nil, attributes: [Attribute(key: "items", value: "2")], count: 1,
        weight: Estimated(weight: 1), sampled: false, origin: service, isRoot: true),
      service: service, release: release, instance: "i", receivedAt: now)
  }
  let line = try await store.storedValues(
    ["attributes", "trace_id", "span_id", "weight"],
    "SELECT attributes, trace_id, span_id, weight FROM lines")
  #expect(
    line == [
      [
        #"TEXT [{"key":"screen","value":"pay"}]"#, "TEXT \(span.traceID)", "TEXT \(span.spanID)",
        "REAL 4.0",
      ]
    ])
  let operation = try await store.storedValues(
    ["attributes", "weight", "sampled", "duration_us", "outcome"],
    "SELECT attributes, weight, sampled, duration_us, outcome FROM operations")
  #expect(
    operation == [
      [
        #"TEXT [{"key":"items","value":"2"}]"#, "REAL 1.0", "INTEGER 0", "INTEGER 900000",
        "TEXT ok",
      ]
    ])
}

/// A problem's context lines go with the row of their problem, whatever deletes it: a report or an operation
/// deleted by the sweep or with its project takes the lines sent as its context.
@Test func aContextLineGoesWithItsProblemsRow() async throws {
  let (store, _) = try await makeStore()
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let report = try #require(
      try tx.insertReport(
        service: service, release: release, instance: "i", at: now, kind: .androidExit,
        dedupeKey: "k", loggedAt: nil, blobKey: "reports/k", launch: launch))
    let operation = try #require(
      try tx.insertOperation(
        StoredOperationInput(
          name: "pay",
          span: SpanRef(
            traceID: String(repeating: "a", count: 32), spanID: String(repeating: "b", count: 16)),
          parentSpanID: nil, startedAt: now, durationMicroseconds: 1, outcome: .failed, reason: nil,
          attributes: [], count: 1, weight: Estimated(weight: 1), sampled: false, origin: service,
          isRoot: true),
        service: service, release: release, instance: "i", receivedAt: now))
    for (message, context) in [
      ("before the crash", StoredContext.report(report)), ("tapped pay", .operation(operation)),
      ("sent of itself", nil),
    ] as [(String, StoredContext?)] {
      try tx.insertLine(
        Line(at: now, severity: .info, message: message), weight: Estimated(weight: 0),
        contextOf: context, service: service, release: release, instance: "i", receivedAt: now)
    }
  }
  try await store.write { tx in
    try tx.db.execute("DELETE FROM reports")
    try tx.db.execute("DELETE FROM operations")
  }
  #expect(
    try await store.storedValues(["message"], "SELECT message FROM lines") == [
      ["TEXT sent of itself"]
    ])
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
    _ = try tx.ensureService(project: project, name: "ios")
    try tx.insertIngestKey("k", project: project, kind: .app, at: now)
    _ = try tx.insertBatch(project: project, batchID: "b", at: now)
    _ = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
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
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    for key in ["k1", "k2"] {
      _ = try tx.insertReport(
        service: service, release: release, instance: "i1", at: now, kind: .androidExit,
        dedupeKey: key, loggedAt: nil, blobKey: "reports/\(key)", launch: launch)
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
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let group = try tx.group(
      service: service, fingerprint: "f", title: "t", outcome: .crash, release: release)
    #expect(
      try tx.group(
        service: service, fingerprint: "f", title: "t", outcome: .crash, release: release) == group)
    return try (0...installsPerHour).map { index in
      let report = WaitingReport(
        id: ReportID(rawValue: Int64(index + 1)), projectID: project, serviceID: service,
        releaseID: release,
        instance: "i\(index)", receivedAt: now, kind: .androidExit, blobKey: "r\(index)",
        launch: launch, attempts: 0)
      return try tx.countError(report, in: group)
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
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    func report(_ id: Int64, minutesLater: Int64) -> WaitingReport {
      WaitingReport(
        id: ReportID(rawValue: id), projectID: project, serviceID: service, releaseID: release,
        instance: "i1",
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
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let other = try tx.release(service: service, version: "2", build: "2", debugIDs: [])
    for (key, of) in [("k1", release), ("k2", release), ("k3", release), ("k4", other)] {
      _ = try tx.insertReport(
        service: service, release: of, instance: "i1", at: now, kind: .androidExit, dedupeKey: key,
        loggedAt: nil, blobKey: "reports/\(key)", launch: launch)
    }
    // k1 and k4 are read and keep their bodies; k2 is a kill, read and its body gone; k3 still waits
    for id: Int64 in [1, 2, 4] {
      try tx.setSymbolication(read, of: ReportID(rawValue: id))
    }
    try tx.dropBodyAndContext(of: ReportID(rawValue: 2))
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
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    for key in ["k1", "k2"] {
      _ = try tx.insertReport(
        service: service, release: release, instance: "i1", at: now, kind: .androidExit,
        dedupeKey: key, loggedAt: nil, blobKey: "reports/\(key)", launch: launch)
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

/// A brief's sample reads its instance's last lines in its window, oldest first, two of one millisecond in the order
/// they came: none of another instance's, none before the window or after it.
@Test func anInstancesLastLinesAreReadInTheirWindowOldestFirst() async throws {
  let (store, _) = try await makeStore()
  @Sendable func at(_ seconds: Int64) -> Timestamp { Timestamp(rawValue: seconds * 1_000_000) }
  let lines = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let mine = [
      Line(at: at(99), severity: .info, message: "before the window"),
      Line(at: at(101), severity: .info, message: "first"),
      Line(at: at(102), severity: .info, message: "second"),
      Line(at: at(103), severity: .info, message: "third"),
      Line(at: at(103), severity: .warn, message: "fourth"),
      Line(at: at(111), severity: .info, message: "after the window"),
    ]
    for line in mine {
      try tx.insertLine(
        line, weight: Estimated(weight: 1), contextOf: nil, service: service, release: release,
        instance: "i",
        receivedAt: now)
    }
    try tx.insertLine(
      Line(at: at(102), severity: .info, message: "another instance's"),
      weight: Estimated(weight: 1),
      contextOf: nil, service: service, release: release, instance: "j", receivedAt: now)
    return try [3, 10].map {
      try tx.read.lastLines(project: project, instance: "i", from: at(100), to: at(110), limit: $0)
    }
  }
  #expect(
    lines.map { $0.map(\.message) } == [
      ["second", "third", "fourth"], ["first", "second", "third", "fourth"],
    ])
}

/// The logs tool's and the brief's reads of lines search the index over (service, time) first (SPEC section 4).
@Test func linesAreFoundThroughTheirServicesTimeIndex() async throws {
  let (store, _) = try await makeStore()
  let plan = try await store.storedValues(
    ["detail"],
    """
    EXPLAIN QUERY PLAN SELECT message FROM lines WHERE service_id IN (1, 2) AND at BETWEEN 0 AND 10
    AND instance = 'a' ORDER BY at, id
    """)
  #expect(
    plan.flatMap { $0 }.contains {
      $0.contains("USING INDEX lines_by_time (service_id=? AND at>? AND at<?)")
    },
    "\(plan)")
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
  let thrown = await #expect(throws: StoreError.self) {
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
  // the query interrupted at the limit; or, on a loaded machine, the limit passed before a reader took the body, which
  // then never ran: never a query run to its end, past the limit
  switch thrown {
  case .timedOut(.milliseconds(100)): #expect(end.interrupted.withLock { $0 } == true)
  case .noReader(waited: .milliseconds(100)): #expect(end.interrupted.withLock { $0 } == nil)
  default:
    Issue.record(
      "\(String(describing: thrown)): neither the interrupt nor a reader not free in time")
  }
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
  let path = folder.appending(path: "vigil.db").path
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
  let evidence = Evidence(
    lookedAt: now, before: Exposure(sessions: .whole(0), crashed: .whole(0)),
    after: Exposure(sessions: .whole(0), crashed: .whole(0)),
    sessionsToDecide: Sampled(records: 100), regressions: [], unsymbolicated: .none)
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
          regression: Regression(
            subject: .group(id: GroupID(rawValue: 1), rule: rule), before: 0, after: 1,
            expected: 0),
          deploy: DeployID(rawValue: 1), sessions: .whole(4),
          verdict: evidence, by: "vigil", at: now)
        try tx.move(
          finding, to: .fixed(commit: fix, declaredAt: now, by: TokenName(rawValue: "a")),
          by: "a", at: now)
        try tx.move(finding, to: state, by: "vigil", at: now)
      }
      return try tx.read.groupWindowCounts(
        deploy: DeployID(rawValue: 2), release: ReleaseID(rawValue: 2),
        before: 0...10, after: 11...20
      ).first?.wasVerified ?? false
    }
  }
  try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let first = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let second = try tx.release(service: service, version: "2", build: "2", debugIDs: [])
    let group = try tx.group(
      service: service, fingerprint: "f", title: "t", outcome: .crash, release: first)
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

@Test func theFixedFindingsAreReadByIdWithTheirCommits() async throws {
  let (store, _) = try await makeStore()
  let agent = TokenName(rawValue: "a")
  let commit = try #require(CommitSHA(sha: String(repeating: "c9", count: 20)))
  let read = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let group = try tx.group(
      service: service, fingerprint: "f", title: "t", outcome: .crash, release: release)
    let ids = try (0..<3).map { _ in
      try tx.openUntracked(
        project: project,
        Untracked(
          group: group, events: 10,
          installs: GroupInstalls(installs: 3, isAtLeast: false), from: now, to: now),
        by: "vigil", at: now)
    }
    // fixed out of id order; the one between them stays open
    for finding in [ids[2], ids[0]] {
      try tx.move(
        finding, to: .fixed(commit: commit, declaredAt: now, by: agent), by: "a", at: now)
    }
    return (fixed: try tx.read.fixedFindings(), ids: ids)
  }
  #expect(read.fixed.map(\.id) == [read.ids[0], read.ids[2]])
  #expect(read.fixed.map(\.commit) == [commit, commit])
  #expect(read.fixed.map(\.declaredAt) == [now, now])
  #expect(read.fixed.allSatisfy { $0.deploys.isEmpty })
}

/// A project's apps are one codebase and register the same commits, so a deploy reads its own service's sessions and
/// fixes, never another service's.
@Test func aServicesWindowsAndFixesAreItsOwn() async throws {
  let (store, _) = try await makeStore()
  let agent = TokenName(rawValue: "a")
  let commit = try #require(CommitSHA(sha: String(repeating: "c9", count: 20)))
  let evidence = Evidence(
    lookedAt: now, before: Exposure(sessions: .whole(0), crashed: .whole(0)),
    after: Exposure(sessions: .whole(0), crashed: .whole(0)),
    sessionsToDecide: Sampled(records: 100), regressions: [], unsymbolicated: .none)
  let read = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    let ios = try tx.ensureService(project: project, name: "ios").id
    let android = try tx.ensureService(project: project, name: "android").id
    #expect(try tx.ensureService(project: project, name: "ios").id == ios)
    var fixed: [ServiceID: [FindingID]] = [:]
    for service in [ios, android] {
      let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
      try tx.countSession(service: service, release: release, at: now, weight: Estimated(weight: 1))
      let group = try tx.group(
        service: service, fingerprint: "f", title: "t", outcome: .crash, release: release)
      let report = WaitingReport(
        id: ReportID(rawValue: service.rawValue), projectID: project, serviceID: service,
        releaseID: release, instance: "i", receivedAt: now, kind: .androidExit,
        blobKey: "r\(service.rawValue)", launch: launch, attempts: 0)
      _ = try tx.countError(report, in: group)
      let byGroup = try tx.openUntracked(
        project: project,
        Untracked(
          group: group, events: 1, installs: GroupInstalls(installs: 1, isAtLeast: false),
          from: now,
          to: now),
        by: "vigil", at: now)
      let byRate = try tx.openFinding(
        project: project,
        regression:
          Regression(subject: .crashRate(service: service), before: 0, after: 1, expected: 0),
        deploy: DeployID(rawValue: 1), sessions: .whole(4),
        verdict: evidence, by: "vigil", at: now)
      for finding in [byGroup, byRate] {
        try tx.move(
          finding, to: .fixed(commit: commit, declaredAt: now, by: agent), by: "a", at: now)
      }
      fixed[service] = [byGroup, byRate]
    }
    let minute = now.rawValue / 60_000_000
    let window = minute...minute
    return (
      fixed: try [ios, android].map { try tx.read.fixedFindings(service: $0).map(\.id) },
      expected: [fixed[ios] ?? [], fixed[android] ?? []],
      // another release of the same service would count before the deploy; the other service's does not
      before: try tx.read.exposures(
        service: ios, release: ReleaseID(rawValue: 99), before: window, after: window
      ).before.sessions
    )
  }
  #expect(read.fixed == read.expected)
  #expect(read.before == .whole(1))
}

/// A crash rate's brief lists the release's crash and hang groups: a logged error ends no session, and an app that
/// logs many would push the crashes out of the list.
@Test func aCrashRateBriefListsCrashesAlone() async throws {
  let (store, _) = try await makeStore()
  let listed = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    let outcomes: [Outcome] = [.loggedError, .crash, .hang]
    for (index, outcome) in outcomes.enumerated() {
      let group = try tx.group(
        service: service, fingerprint: "f\(index)", title: outcome.rawValue, outcome: outcome,
        release: release)
      let report = WaitingReport(
        id: ReportID(rawValue: Int64(index + 1)), projectID: project, serviceID: service,
        releaseID: release,
        instance: "i", receivedAt: now, kind: .androidExit, blobKey: "r\(index)", launch: launch,
        attempts: 0)
      _ = try tx.countError(report, in: group)
    }
    return try tx.read.crashGroupsOfRelease(release, limit: 10).map(\.title)
  }
  #expect(listed == ["crash", "hang"])
}

/// The deploy that opened a finding still settled it after another deploy's rate reopened it, which changed its
/// evidence: its looks see the finding as theirs.
@Test func aDeployThatOpenedAFindingStillSettledItAfterAnotherReopenedIt() async throws {
  let (store, _) = try await makeStore()
  let evidence = Evidence(
    lookedAt: now, before: Exposure(sessions: .whole(0), crashed: .whole(0)),
    after: Exposure(sessions: .whole(0), crashed: .whole(0)),
    sessionsToDecide: Sampled(records: 100), regressions: [], unsymbolicated: .none)
  let settled = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let group = GroupID(rawValue: 1)
    let finding = try tx.openFinding(
      project: project,
      regression: Regression(
        subject: .group(id: group, rule: .newError), before: 0, after: 1, expected: 0),
      deploy: DeployID(rawValue: 1), sessions: .whole(4), verdict: evidence, by: "vigil", at: now)
    try tx.standFor(
      .regression(
        Regression(subject: .group(id: group, rule: .errorRate), before: 0, after: 30, expected: 1),
        deploy: DeployID(rawValue: 2), sessions: .whole(100)),
      finding: finding)
    return try (1...3).map { try tx.read.hasSettled(finding, by: DeployID(rawValue: $0)) }
  }
  // the reopening deploy logs its recurrence where it reopens, which settles it then
  #expect(settled == [true, false, false])
}

/// A debug launch's report, still waiting for the worker, holds no production deploy's verdict back: it counts toward
/// no rule, and only a production launch's unread report is counted.
@Test func aWaitingDebugReportIsNoUnreadReportOfItsRelease() async throws {
  let (store, _) = try await makeStore()
  let unread = try await store.write { tx in
    _ = try tx.insertProject(slug: "a")
    _ = try tx.ensureService(project: project, name: "ios")
    let release = try tx.release(service: service, version: "1", build: "1", debugIDs: [])
    var debug = launch
    debug.counts = false
    for (key, launch) in [("debug", debug), ("production", launch)] {
      _ = try tx.insertReport(
        service: service, release: release, instance: "i", at: now, kind: .androidExit,
        dedupeKey: key, loggedAt: nil, blobKey: "reports/\(key)", launch: launch)
    }
    return try tx.read.unreadReports(release: release, since: now.adding(-60_000_000))
  }
  #expect(unread == 1)
}
