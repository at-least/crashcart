import Foundation
import Testing
import VigilHarness
import VigilWire

/// The event tool's answer, as an agent reads it.
struct EventAnswer: Decodable {
  struct Event: Decodable {
    struct Exception: Decodable {
      var type: String
      var untrustedMessage: String?
      var frames: [Frame]

      enum CodingKeys: String, CodingKey {
        case frames
        case type = "untrusted_type"
        case untrustedMessage = "untrusted_message"
      }
    }
    struct Frame: Decodable {
      var function: String?
      var file: String?
      var line: Int?
      var naming: String

      enum CodingKeys: String, CodingKey {
        case line, naming
        case function = "untrusted_function"
        case file = "untrusted_file"
      }
    }
    var id: Int64
    var symbolication: String
    var unresolved: String?
    var outcome: String?
    var exceptions: [Exception]?
    var untrustedBody: String?
    var truncated: Bool

    enum CodingKeys: String, CodingKey {
      case id, symbolication, unresolved, outcome, exceptions, truncated
      case untrustedBody = "untrusted_body"
    }
  }
  var event: Event
}

func event(_ server: Server, token: String, _ id: Int64) async throws -> EventAnswer.Event {
  let run = try await server.run(
    ["event", "--id", String(id)], environment: ["VIGIL_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "event \(id): \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(EventAnswer.self, from: Data(run.stdout.utf8)).event
}

/// Waits until the worker has read every stored report, at most 20 s. The last one's journal line comes after its read
/// is stored, so a test that reads the line waits for it (`waitForJournal`).
func waitForTheWorker(_ server: Server) async throws {
  for _ in 0..<400 {
    let health = try await server.send(.get, "/health")
    if String(decoding: health.body, as: UTF8.self).hasPrefix("ok, 0 reports waiting") {
      return
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(description: "reports still wait after 20 s: \(try server.journal())")
}

/// Waits until no report waits and none's read failed, at most 20 s: a failed read due again is read by the worker
/// after the start's passes, which do not wait for it.
func waitForTheFailedReads(_ server: Server) async throws {
  for _ in 0..<400 {
    let health = try await server.send(.get, "/health")
    if String(decoding: health.body, as: UTF8.self) == "ok, 0 reports waiting\n" {
      return
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(description: "a read still fails after 20 s: \(try server.journal())")
}

/// Waits for `count` journal lines holding `text`, at most 20 s.
func waitForJournal(_ server: Server, _ text: String, count: Int = 1) async throws {
  for _ in 0..<400 {
    if try server.journal().count(where: { $0.contains(text) }) >= count {
      return
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(
    description: "fewer than \(count) journal lines hold \(text): \(try server.journal())")
}

/// A native crash's exit record, its tombstone the recorded one, of the process `pid`.
func nativeCrash(pid: Int32) throws -> API.AndroidExit {
  API.AndroidExit(
    reason: 5, status: 0, importance: 100, pssKB: 0, rssKB: 0,
    at: at(runStartMilliseconds - 60_000),
    description: "crash", processName: "app.vigil.e2e", pid: Int(pid),
    traceBase64: try fixture("android/tombstone.pb").base64EncodedString())
}

let libcrasher = "ebd996d6f8168c0919d9d8c41867b9bf28f72a65"

@Test func aReportLeftWaitingByAStopIsSymbolicatedAtStart() async throws {
  // a stop between the batch's answer and the worker's reading leaves the reports waiting: a server without its
  // worker stores them, whatever the machine's speed
  let reports = 3
  try await withFolder { folder in
    try await withServer(in: folder, environment: ["WORKER_OFF=1"]) { server in
      let key = try await createProject(server, "shop")
      let crashes = (1...reports).map { javaCrash(pid: Int32($0), message: "cart \($0) is empty") }
      #expect(try await sendRecords(server, key: key, makeBatch(exits: crashes)).status == 200)
      try await waitForTheStartPasses(server)
      let health = String(decoding: try await server.send(.get, "/health").body, as: UTF8.self)
      #expect(health.hasPrefix("ok, \(reports) reports waiting"), "\(health)")
    }
    try await withServer(in: folder) { server in
      try await waitForJournal(server, #""msg":"worker: symbolicated""#, count: reports)
      let read = try server.journal().filter { $0.contains(#""msg":"worker: symbolicated""#) }
      #expect(read.count == reports, "\(read)")
      let token = try await createToken(server, "daily-agent")
      for id in 1...reports {
        #expect(try await event(server, token: token, Int64(id)).symbolication == "done")
      }
    }
  }
}

@Test func aLateSymbolFileLeavesStoredReportsAlone() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    #expect(
      try await sendRecords(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)])).status
        == 200)
    try await waitForTheWorker(server)
    #expect(
      try await uploadSymbolFile(
        server, ci: ci, project: "shop", fixture("symbolicate/libcrasher.so")
      )
      .status == 200)
    #expect(
      try await sendRecords(server, key: key, makeBatch(exits: [try nativeCrash(pid: 8)])).status
        == 200)
    try await waitForTheWorker(server)
    let before = try await event(server, token: token, 1)
    #expect(before.exceptions?.first?.frames.first?.naming == "noSymbolFile")
    #expect(before.exceptions?.first?.frames.first?.function == nil)
    let after = try await event(server, token: token, 2)
    #expect(after.exceptions?.first?.frames.first?.naming == "named")
    #expect(after.exceptions?.first?.frames.first?.function == "write_through_null")
  }
}

@Test func anEventIsItsBodyBesideItsFrames() async throws {
  try await withServer { server in
    let key = try await createProject(server, "probe")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    #expect(
      try await uploadSymbolFile(server, ci: ci, project: "probe", fixture("ios/MXProbe.dwarf"))
        .status
        == 200)
    let payload = String(decoding: try fixture("ios/crash-diagnostic.json"), as: UTF8.self)
    let ios = API.Platform.ios(
      executableUUID:
        try #require(UUID(uuidString: "3AA44474-DC71-3F3C-ADED-94C8DB9FBBBB")),
      appBinaries: ["MXProbe"])
    let batch = try makeBatch(diagnostics: [payload], platform: ios)
    #expect(try await sendRecords(server, key: key, batch).status == 200)
    try await waitForTheWorker(server)
    let crash = try await event(server, token: token, 1)
    #expect(crash.untrustedBody == payload)
    #expect(crash.truncated == (payload.utf8.count > 32 << 10))
    #expect(crash.outcome == "crash")
    let thrown = try #require(crash.exceptions?.first)
    #expect(thrown.type == "EXC_BAD_ACCESS")
    #expect(thrown.untrustedMessage == "SIGSEGV")
    #expect(thrown.frames.first?.function == "writeThroughNull()")
    #expect(thrown.frames.first?.file?.hasSuffix("main.swift") == true)
    #expect(thrown.frames.first?.line == 17)
    try await waitForJournal(server, #""msg":"worker: symbolicated","named":3"#)
    // every text the client sent or a symbol file named is a field named untrusted_…
    let raw = try await server.run(
      ["event", "--id", "1"], environment: ["VIGIL_TOKEN=\(token)"])
    for key in ["type", "function", "file", "binary", "version", "build", "class", "method"] {
      #expect(!raw.stdout.contains("\"\(key)\":"), "\(key)")
    }
    #expect(raw.stdout.contains(#""untrusted_function":"writeThroughNull()""#))
  }
}

@Test func anUnreadableReportHoldsNoOther() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    #expect(
      try await uploadSymbolFile(
        server, ci: ci, project: "shop", fixture("symbolicate/libcrasher.so")
      )
      .status == 200)
    let file = server.folder.appending(path: "blobs/symbols/1/elf/\(libcrasher)")
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    #expect(
      try await sendRecords(
        server, key: key,
        makeBatch(exits: [try nativeCrash(pid: 7), javaCrash(pid: 8, message: "x")])
      ).status == 200)
    try await waitForTheWorker(server)
    #expect(try await event(server, token: token, 1).symbolication == "failed")
    #expect(try await event(server, token: token, 2).symbolication == "done")
    try await waitForJournal(server, #""msg":"worker: failed""#)
    let failed = try server.journal().filter { $0.contains(#""msg":"worker: failed""#) }
    let others = failed.filter { !$0.contains(libcrasher) }
    #expect(others.isEmpty, "\(others)")
  }
}

@Test func aReportWhoseBodyIsGoneIsRaw() async throws {
  // a server without its worker stores the report, its body is deleted, and the next server's worker reads it
  try await withFolder { folder in
    try await withServer(in: folder, environment: ["WORKER_OFF=1"]) { server in
      let key = try await createProject(server, "shop")
      let crash = javaCrash(pid: 1, message: "cart 1 is empty")
      #expect(try await sendRecords(server, key: key, makeBatch(exits: [crash])).status == 200)
      let bodies = try blobFiles(server).filter { $0.hasPrefix("reports/") }
      #expect(bodies.count == 1, "\(bodies)")
      for file in bodies {
        try FileManager.default.removeItem(at: server.folder.appending(path: "blobs/\(file)"))
      }
    }
    try await withServer(in: folder) { server in
      try await waitForTheWorker(server)
      let token = try await createToken(server, "daily-agent")
      let read = try await event(server, token: token, 1)
      #expect(read.symbolication == "raw")
      #expect(read.unresolved == "bodyMissing")
    }
  }
}

@Test func anEventIsCutToItsBounds() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let long = String(repeating: "é", count: 3_000)
    let stack =
      "java.lang.Error: \(long)\n\tat a.B.c(B.kt:1)\n"
      + String(repeating: "Caused by: java.lang.Error: y\n\tat a.B.c(B.kt:1)\n", count: 20)
    try await send(server, key: key, [exitRecord(reason: 4, pid: 1, javaStackTrace: stack)])
    let crash = try await event(server, token: token, 1)
    #expect(crash.exceptions?.count == 16)
    #expect(crash.exceptions?.first?.untrustedMessage?.utf8.count ?? 0 <= 4 << 10)
    #expect(crash.truncated)
  }
}
