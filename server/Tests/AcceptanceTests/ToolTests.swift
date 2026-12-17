import Foundation
import Testing
import VigilHarness
import VigilWire

@Test func everyRouteAnswersTheErrorShape() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let agent = try await createToken(server, "daily-agent")
    func bearer(_ secret: String) -> [(name: String, value: String)] {
      [(name: "Authorization", value: "Bearer \(secret)")]
    }
    let cases: [(RequestMethod, String, [(name: String, value: String)], Data?, Int, String)] = [
      (.get, "/nowhere", [], nil, 404, "NOT_FOUND"),
      (.post, "/health", [], nil, 405, "METHOD_NOT_ALLOWED"),
      (.get, "/v1/SendRecords", [], nil, 405, "METHOD_NOT_ALLOWED"),
      (.post, "/v1/SendRecords", [], Data("{}".utf8), 401, "NOT_AUTHORIZED"),
      (.post, "/v1/SendRecords", bearer("not-a-key"), Data("{}".utf8), 401, "NOT_AUTHORIZED"),
      (.post, "/v1/SendRecords", bearer(key), Data("{".utf8), 400, "PARAMETER_ERROR.INVALID"),
      (
        .post, "/v1/SendRecords", bearer(key) + [(name: "Content-Encoding", value: "br")],
        Data("{}".utf8),
        415, "UNSUPPORTED_MEDIA_TYPE"
      ),
      (.get, "/api/v1/projects", [], nil, 401, "NOT_AUTHORIZED"),
      (.get, "/api/v1/projects", bearer(ci), nil, 403, "FORBIDDEN_ERROR"),
      (.post, "/api/v1/projects", bearer(agent), nil, 405, "METHOD_NOT_ALLOWED"),
      (
        .get, "/api/v1/logs?project=shop&color=red", bearer(agent), nil, 400,
        "PARAMETER_ERROR.ILLEGAL"
      ),
      (
        .get, "/api/v1/logs?project=shop&from_ms=soon", bearer(agent), nil, 400,
        "PARAMETER_ERROR.INVALID"
      ),
      (
        .get, "/api/v1/logs?project=shop&to_ms=1000", bearer(agent), nil, 400,
        "PARAMETER_ERROR.OUT_OF_RETENTION"
      ),
      (.get, "/api/v1/logs?project=nosuch", bearer(agent), nil, 404, "NOT_FOUND"),
      (.post, "/mcp", [], Data("{}".utf8), 401, "NOT_AUTHORIZED"),
      (.get, "/api/v1/symbols?project=shop", bearer(ci), nil, 405, "METHOD_NOT_ALLOWED"),
      (.post, "/api/v1/symbols?project=shop", [], Data(), 401, "NOT_AUTHORIZED"),
      (.post, "/api/v1/symbols?project=shop", bearer(agent), Data(), 403, "FORBIDDEN_ERROR"),
      (.post, "/api/v1/symbols", bearer(ci), Data(), 400, "PARAMETER_ERROR.REQUIRED"),
      (.post, "/api/v1/symbols?project=nosuch", bearer(ci), Data(), 404, "NOT_FOUND"),
      (
        .post, "/api/v1/symbols?project=shop", bearer(ci), Data("x".utf8), 400,
        "PARAMETER_ERROR.INVALID"
      ),
    ]
    for (method, path, headers, body, status, code) in cases {
      let response = try await server.send(method, path, headers: headers, body: body)
      #expect(response.status == status, "\(method) \(path)")
      #expect(response.header("Content-Type") == "application/json", "\(method) \(path)")
      let items = try errors(response.body)
      #expect(items.map(\.code) == [code], "\(method) \(path)")
      #expect(items.map(\.status) == [String(status)], "\(method) \(path)")
      let unworded = items.filter { $0.title.isEmpty || $0.detail.isEmpty }
      #expect(unworded.isEmpty, "\(method) \(path)")
    }
  }
}

@Test func aMissingParameterIsRequiredOnEveryPath() async throws {
  try await withServer { server in
    let token = try await createToken(server, "daily-agent")
    let http = try await server.send(
      .get, "/api/v1/logs", headers: [(name: "Authorization", value: "Bearer \(token)")])
    #expect(http.status == 400)
    let cli = try await server.run(["logs"], environment: ["VIGIL_TOKEN=\(token)"])
    #expect(cli.end == .exited(2))
    let mcp = try await mcpCall(
      server, token: token, #"{"name":"logs","arguments":{"project":"  "}}"#)
    #expect(mcp.isError)
    for body in [http.body, Data(cli.stdout.utf8), Data(mcp.text.utf8)] {
      let refusal = try errors(body)
      #expect(refusal.map(\.code) == ["PARAMETER_ERROR.REQUIRED"])
      #expect(refusal.map(\.source) == [ErrorItem.Source(parameter: "project")])
      #expect(refusal.first?.detail.hasPrefix("logs: project is required") == true)
    }
  }
}

@Test func mcpKeepsNumbersAsWritten() async throws {
  try await withServer { server in
    _ = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let call = try await mcpCall(
      server, token: token,
      #"{"name":"logs","arguments":{"project":"shop","from_ms":1000000,"to_ms":9007199254740993}}"#)
    #expect(!call.isError, "\(call.text)")
    #expect(call.text.contains(#""from_ms":1000000,"#))
    #expect(call.text.contains(#""to_ms":9007199254740993}"#))
    let about = try answer(call.text).about
    #expect(about.fromMs == 1_000_000)
    #expect(about.toMs == 9_007_199_254_740_993)
    #expect(about.noData)
    #expect(about.partialFromMs != nil)
  }
}

@Test func everyToolCallIsCounted() async throws {
  try await withServer { server in
    _ = try await createProject(server, "shop")
    let cli = try await createToken(server, "cli-agent")
    let mcp = try await createToken(server, "mcp-agent")
    #expect(
      try await server.run(["projects"], environment: ["VIGIL_TOKEN=\(cli)"]).end == .exited(0))
    #expect(
      try await server.run(["logs"], environment: ["VIGIL_TOKEN=\(cli)"]).end == .exited(2))
    let call = try await mcpCall(
      server, token: mcp, #"{"name":"logs","arguments":{"project":"shop"}}"#)
    #expect(!call.isError)
    let counts = try await server.run(["tool-calls"])
    #expect(counts.end == .exited(0))
    #expect(
      counts.stdout
        == "brief  0\ndeploys  0\ndismiss  0\nevent  0\nevents  0\nfindings  0\nfix  0\ngroups  0\n"
        + "logs  2  (cli-agent 1, mcp-agent 1)\nnote  0\n"
        + "projects  1  (cli-agent 1)\nreopen  0\nstatus  0\ntimeline  0\n")
    let outcomes = try server.journal().filter { $0.contains(#""msg":"tool""#) }
    #expect(outcomes.count == 3)
    let required = outcomes.filter { $0.contains(#""outcome":"PARAMETER_ERROR.REQUIRED""#) }
    #expect(!required.isEmpty)
  }
}

@Test func logsPageWithoutRepeatingLinesOfOneMillisecond() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let at = runStartMilliseconds - 1_000
    let lines = (0..<600).map { log(at, .info, "\($0)") }
    #expect(try await sendRecords(server, key: key, makeBatch(logs: lines)).status == 200)
    struct Page: Decodable {
      struct About: Decodable { var cut: String? }
      struct Row: Decodable {
        var untrustedMessage: String
        enum CodingKeys: String, CodingKey { case untrustedMessage = "untrusted_message" }
      }
      var about: About
      var rows: [Row]
    }
    let first = try await server.run(
      ["logs", "--project", "shop"], environment: ["VIGIL_TOKEN=\(token)"])
    let page = try JSONDecoder().decode(Page.self, from: Data(first.stdout.utf8))
    #expect(page.rows.count == 500)
    #expect(
      page.about.cut?.hasSuffix("ask again with from_ms \(at) and skip 500") == true,
      "\(page.about)")
    let second = try await server.run(
      ["logs", "--project", "shop", "--from_ms", String(at), "--skip", "500"],
      environment: ["VIGIL_TOKEN=\(token)"])
    let next = try JSONDecoder().decode(Page.self, from: Data(second.stdout.utf8))
    #expect(next.about.cut == nil)
    let messages = (page.rows + next.rows).map(\.untrustedMessage)
    #expect(messages == (0..<600).map(String.init))
  }
}

/// A page cut after lines of an earlier millisecond starts the next at the cut's millisecond, past the lines of it
/// already shown, and a third page past those of the first two: of the one install asked for, beside another's lines.
@Test func logsPageAcrossMillisecondsWithoutRepeatingOrSkippingLines() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let early = runStartMilliseconds - 2_000
    let late = runStartMilliseconds - 1_000
    let lines =
      (0..<300).map { log(early, .info, "\($0)") } + (300..<1_200).map { log(late, .info, "\($0)") }
    let install = UUID()
    #expect(
      try await sendRecords(server, key: key, makeBatch(logs: lines, install: install)).status
        == 200)
    let others = (0..<100).map { log(early, .info, "another install's \($0)") }
    #expect(try await sendRecords(server, key: key, makeBatch(logs: others)).status == 200)
    struct Page: Decodable {
      struct About: Decodable { var cut: String? }
      struct Row: Decodable {
        var untrustedMessage: String
        enum CodingKeys: String, CodingKey { case untrustedMessage = "untrusted_message" }
      }
      var about: About
      var rows: [Row]
    }
    func page(_ arguments: [String]) async throws -> Page {
      let ran = try await server.run(
        ["logs", "--project", "shop", "--install", install.uuidString.lowercased()] + arguments,
        environment: ["VIGIL_TOKEN=\(token)"])
      return try JSONDecoder().decode(Page.self, from: Data(ran.stdout.utf8))
    }
    let first = try await page(["--from_ms", String(early)])
    #expect(first.about.cut?.hasSuffix("ask again with from_ms \(late) and skip 200") == true)
    let second = try await page(["--from_ms", String(late), "--skip", "200"])
    #expect(second.about.cut?.hasSuffix("ask again with from_ms \(late) and skip 700") == true)
    let third = try await page(["--from_ms", String(late), "--skip", "700"])
    #expect(third.about.cut == nil)
    let messages = (first.rows + second.rows + third.rows).map(\.untrustedMessage)
    #expect(messages == (0..<1_200).map(String.init))
  }
}

/// An agent in a session the developer opens is vigil's one reader: no tool hands work to a person, asks for one
/// or speaks of one.
@Test func noToolAsksForAPerson() async throws {
  try await withServer { server in
    let agent = try await createToken(server, "an-agent")
    let listing = try await server.send(
      .post, "/mcp", headers: [(name: "Authorization", value: "Bearer \(agent)")],
      body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8))
    #expect(listing.status == 200)
    let tools = String(decoding: listing.body, as: UTF8.self).lowercased()
    #expect(tools.contains(#""name":"status""#), "\(tools)")
    for word in ["person", "people", "escalat", "attention", "daily agent", "human"] {
      #expect(!tools.contains(word), "\(word): \(tools)")
    }
    let help = try await server.run(["help"])
    #expect(help.end == .exited(0), "\(help.stderr)")
    let listed = (help.stdout + help.stderr).lowercased()
    #expect(listed.contains("status"), "\(listed)")
    for word in ["person", "escalat", "attention"] {
      #expect(!listed.contains(word), "\(word): \(listed)")
    }
    for removed in ["/api/v1/attention", "/api/v1/findings/escalate"] {
      let asked = try await server.send(
        .get, removed, headers: [(name: "Authorization", value: "Bearer \(agent)")])
      #expect(asked.status == 404, "\(removed)")
    }
  }
}
