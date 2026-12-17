import Foundation
import Testing
import VigilHarness

@Test func aVerbsTextPastItsLimitIsRefusedInWordsByTheCLIAndMCP() async throws {
  try await withFolder { folder in
    let agent = try await newErrors(folder, exits: [javaCrash(pid: 1, message: "x")])
    try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
      let limit = 16 << 10
      // past what a URL's query carries: the CLI sends a verb's parameters in the body
      let long = try await verb(
        server, token: agent,
        ["note", "--id", "1", "--text", String(repeating: "a", count: 100_000)])
      #expect(long.end == .exited(2))
      let refusal = try #require(try errors(Data(long.stdout.utf8)).first, "\(long.stdout)")
      #expect(refusal.code == "PARAMETER_ERROR.INVALID")
      #expect(refusal.source?.parameter == "text")
      #expect(refusal.detail.contains("\(limit)"), "\(refusal.detail)")
      for (name, parameter) in [
        ("dismiss", "reason"), ("reopen", "reason"),
      ] {
        let past = try await verb(
          server, token: agent,
          [name, "--id", "1", "--\(parameter)", String(repeating: "a", count: limit + 1)])
        #expect(past.end == .exited(2), "\(name)")
        let words = try errors(Data(past.stdout.utf8)).first
        #expect(words?.source?.parameter == parameter, "\(name): \(past.stdout)")
      }
      let whole = try await verb(
        server, token: agent, ["note", "--id", "1", "--text", String(repeating: "b", count: limit)])
      #expect(whole.end == .exited(0), "\(whole.stdout) \(whole.stderr)")
      // a reason at the limit is answered whole
      let reason = String(repeating: "d", count: limit)
      try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", reason])
      let dismissed = try await work(server, token: agent, all: true).first { $0.id == "1" }
      #expect(dismissed?.state?.reason == reason)
      try await must(server, token: agent, ["reopen", "--id", "1", "--reason", "to go on"])
      let byMCP = try await mcpCall(
        server, token: agent,
        #"{"name":"note","arguments":{"id":"1","text":""# + String(repeating: "c", count: limit + 1)
          + #""}}"#)
      #expect(byMCP.isError)
      #expect(byMCP.text.contains("\(limit)"), "\(byMCP.text.prefix(300))")
    }
  }
}

@Test func aProjectsAndATokensNameAreLettersDigitsAndHyphens() async throws {
  try await withServer { server in
    let refused = [
      "shop/../x", "x&y", "sh op", "<b>x", "a\"b", "shop\u{202E}", "Shop", "9lives", "a_b",
      String(repeating: "a", count: 65),
    ]
    for name in refused {
      let project = try await server.run(["project", "create", name])
      #expect(project.end == .exited(2), "project \(name)")
      #expect(
        project.stderr.contains("lower-case letters, digits and hyphens"),
        "project \(name): \(project.stderr)")
      let token = try await server.run(["token", "create", name])
      #expect(token.end == .exited(2), "token \(name)")
      #expect(
        token.stderr.contains("lower-case letters, digits and hyphens"),
        "token \(name): \(token.stderr)")
    }
    #expect(try await server.run(["token", "list"]).stdout.isEmpty)
    let taken = String(repeating: "a", count: 64)
    #expect(try await server.run(["project", "create", taken]).end == .exited(0))
    #expect(try await server.run(["token", "create", "shop-ci2"]).end == .exited(0))
  }
}

@Test func aRefusalInTheJournalNamesItsProjectAndItsToken() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let agent = try await createToken(server, "daily-agent")
    #expect(try await sendRecords(server, key: key, Data("{}".utf8)).status == 400)
    let upload = try await server.send(
      .post, "/api/v1/symbols?project=shop",
      headers: [(name: "Authorization", value: "Bearer \(ci)")], body: Data("no symbol file".utf8))
    #expect(upload.status == 400)
    let wrongScope = try await server.send(
      .post, "/api/v1/releases?project=shop&service=android&version=1&build=1",
      headers: [(name: "Authorization", value: "Bearer \(agent)")], body: Data())
    #expect(wrongScope.status == 403)
    let journal = try server.journal()
    let firstIngest = journal.first { $0.contains(#""msg":"ingest: refused""#) }
    let ingest = try #require(firstIngest)
    #expect(ingest.contains(#""project":"shop""#), "\(ingest)")
    let refusals = journal.filter { $0.contains(#""msg":"api: refused""#) }
    let firstSymbols = refusals.first { $0.contains(#""path":"/api/v1/symbols""#) }
    let symbols = try #require(firstSymbols)
    #expect(symbols.contains(#""token":"release-step""#), "\(symbols)")
    #expect(symbols.contains(#""project":"shop""#), "\(symbols)")
    let firstReleases = refusals.first { $0.contains(#""path":"/api/v1/releases""#) }
    let releases = try #require(firstReleases)
    #expect(releases.contains(#""token":"daily-agent""#), "\(releases)")
  }
}
