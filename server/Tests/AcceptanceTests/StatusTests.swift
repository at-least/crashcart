import CrashcartHarness
import Foundation
import Testing

/// The status tool's answer, as an agent reads it.
struct StatusAnswer: Decodable {
  struct About: Decodable {
    var noData: Bool

    enum CodingKeys: String, CodingKey {
      case noData = "no_data"
    }
  }
  struct Line: Decodable {
    struct Unsymbolicated: Decodable {
      struct Missing: Decodable {
        var kind: String
        var debugID: String

        enum CodingKeys: String, CodingKey {
          case kind
          case debugID = "debug_id"
        }
      }
      var errors: Int
      var missing: [Missing]
    }
    var line: String
    var project: String?
    var reports: Int?
    var oldestAtMs: Int64?
    var lastBatchAtMs: Int64?
    var unsymbolicated: Unsymbolicated?
    var finding: String?
    var commit: String?
    var declaredAtMs: Int64?
    var gaps: Int?
    var detail: String

    enum CodingKeys: String, CodingKey {
      case line, project, reports, unsymbolicated, finding, commit, gaps, detail
      case oldestAtMs = "oldest_at_ms"
      case lastBatchAtMs = "last_batch_at_ms"
      case declaredAtMs = "declared_at_ms"
    }
  }
  var about: About
  var lines: [Line]
}

func status(_ server: Server, token: String) async throws -> StatusAnswer {
  let run = try await server.run(["status"], environment: ["CRASHCART_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "status: \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(StatusAnswer.self, from: Data(run.stdout.utf8))
}

@Test func aProjectThatNeverSentAndOneWithNoDeployAreStatusLines() async throws {
  try await withServer { server in
    let agent = try await createToken(server, "daily-agent")
    #expect(try await status(server, token: agent).about.noData)
    let key = try await createProject(server, "shop")
    let never = try await status(server, token: agent)
    #expect(never.lines.map(\.line) == ["noSignal"])
    #expect(never.lines.first?.project == "shop")
    #expect(never.lines.first?.detail.contains("Nothing has arrived") == true)
    // two installs are no deploy: three production installs make one
    try await launches(server, key: key, version: "1.0", count: 2)
    let undeployed = try await status(server, token: agent).lines
    #expect(undeployed.map(\.line) == ["noDeploy"])
    #expect(undeployed.first?.detail.contains("3 production installs") == true)
    try await launches(server, key: key, version: "1.0", count: 2)
    // deployed, and never registered: the release step's gap is the one line left
    let deployed = try await status(server, token: agent).lines
    #expect(deployed.map(\.line) == ["setupGap"])
    #expect(deployed.first?.gaps == 1)
    #expect(deployed.first?.detail.contains("crashcart brief --id setup-shop") == true)
  }
}

@Test func theStatusToolAnswersTheServersStatusToAnAgentToken() async throws {
  try await withServer { server in
    let agent = try await createToken(server, "daily-agent")
    let ci = try await createToken(server, "release-step", scope: "ci")
    _ = try await createProject(server, "shop")
    let byCI = try await server.run(["status"], environment: ["CRASHCART_TOKEN=\(ci)"])
    #expect(byCI.end == .exited(2))
    #expect(try errors(Data(byCI.stdout.utf8)).first?.code == "FORBIDDEN_ERROR")
    let argued = try await server.send(
      .get, "/api/v1/status?project=shop",
      headers: [(name: "Authorization", value: "Bearer \(agent)")])
    #expect(argued.status == 400)
    #expect(try errors(argued.body).first?.source?.parameter == "project")
    let byCLI = try await status(server, token: agent)
    #expect(byCLI.lines.map(\.line) == ["noSignal"])
    let byMCP = try await mcpCall(server, token: agent, #"{"name":"status","arguments":{}}"#)
    #expect(!byMCP.isError)
    #expect(byMCP.text.contains(#""line":"noSignal""#), "\(byMCP.text)")
  }
}

/// The work list says how many status lines stand and repeats none: a session that calls both reads each once.
@Test func findingsNameTheStatusAndRepeatNoneOfIt() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 28 * hourSeconds) { server in
      try await waitForTheStartPasses(server)
      let lines = try await status(server, token: agent).lines
      // shop last sent 27 hours ago, and its releases were never registered
      #expect(lines.map(\.line) == ["staleSignal", "setupGap"])
      let run = try await server.run(["findings"], environment: ["CRASHCART_TOKEN=\(agent)"])
      #expect(run.end == .exited(0))
      let work = try JSONDecoder().decode(WorkAnswer.self, from: Data(run.stdout.utf8))
      #expect(work.status == "2 status lines stand: crashcart status reads them.")
      #expect(work.rows.map(\.id) == ["1", "setup-shop"])
      for line in lines {
        #expect(!run.stdout.contains(line.line), "\(line.line): \(run.stdout)")
        #expect(!run.stdout.contains(line.detail.prefix(40)), "\(line.line): \(run.stdout)")
      }
    }
    try await withServer(in: folder, clockOffsetSeconds: 28 * hourSeconds) { server in
      let key = try #require(try await keyOf(server))
      try await launches(server, key: key, version: "2.0", count: 1)
      let run = try await server.run(["findings"], environment: ["CRASHCART_TOKEN=\(agent)"])
      let work = try JSONDecoder().decode(WorkAnswer.self, from: Data(run.stdout.utf8))
      #expect(work.status == "1 status line stands: crashcart status reads it.")
    }
  }
}

@Test func noPageIsServed() async throws {
  try await withServer { server in
    let answer = try await server.send(.get, "/")
    #expect(answer.status == 404)
    #expect(try errors(answer.body).first?.code == "NOT_FOUND")
    #expect(answer.header("Content-Type") == "application/json")
  }
}

@Test func aHeadIsAnsweredAsItsGetWithoutTheBody() async throws {
  try await withServer { server in
    let agent = [(name: "Authorization", value: "Bearer \(try await createToken(server, "a"))")]
    for (path, headers, status) in [
      ("/health", [], 200), ("/api/v1/projects", agent, 200), ("/api/v1/projects", [], 401),
      ("/nothing", [], 404),
    ] {
      let get = try await server.send(.get, path, headers: headers)
      let head = try await server.send(.head, path, headers: headers)
      #expect(head.status == status, "\(path)")
      #expect(head.status == get.status, "\(path)")
      #expect(head.body.isEmpty, "\(path)")
      #expect(head.header("Content-Type") == get.header("Content-Type"), "\(path)")
    }
    // a probe's HEAD of /health is no refusal: only the paths that refuse a GET are
    let refused = try server.journal().filter { $0.contains(#""msg":"api: refused""#) }
    #expect(refused.count == 4, "\(refused)")
    let ofHealth = refused.filter { $0.contains(#""path":"/health""#) }
    #expect(ofHealth.isEmpty, "\(refused)")
  }
}

@Test func reportsNobodyReadAreStatusLines() async throws {
  try await withFolder { folder in
    let file = folder.appending(path: "blobs/symbols/1/elf/\(libcrasher)")
    let agent = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let uploaded = try await uploadSymbolFile(
        server, ci: ci, project: "shop", fixture("symbolicate/libcrasher.so"))
      #expect(uploaded.status == 200)
      // a symbol file the worker cannot open: the report's read fails
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      let sent = try await sendBatch(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)]))
      #expect(sent.status == 200)
      try await waitForJournal(server, #""msg":"worker: failed""#)
      return try await createToken(server, "daily-agent")
    }
    // no worker: the next report waits, and nine minutes of waiting are no backlog
    let receivedAt = try await withServer(in: folder, environment: ["WORKER_OFF=1"]) { server in
      let key = try #require(try await keyOf(server))
      let sent = try await sendBatch(
        server, key: key, makeBatch(exits: [javaCrash(pid: 8, message: "cart is empty")]))
      #expect(sent.status == 200)
      let failed = try await status(server, token: agent).lines.filter {
        $0.line.hasPrefix("reports")
      }
      #expect(failed.map(\.line) == ["reportsFailed"])
      #expect(failed.first?.reports == 1)
      return try server.clock.milliseconds()
    }
    try await withServer(
      in: folder, clockOffsetSeconds: 11 * 60, environment: ["WORKER_OFF=1"]
    ) { server in
      let standing = try await status(server, token: agent).lines.filter {
        $0.line.hasPrefix("reports")
      }
      #expect(standing.map(\.line) == ["reportsWaiting", "reportsFailed"])
      #expect(standing.first?.reports == 1)
      #expect(standing.first?.oldestAtMs == receivedAt)
      #expect(standing.first?.detail.contains("10 minutes") == true)
      #expect(standing.last?.detail.contains("read again later") == true)
    }
  }
}
