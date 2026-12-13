import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

@Test func theSetupBriefNamesTheKeptReportsThatLackedEachFile() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    // the release keeps its first three unsymbolicated bodies; a named crash beside them lacked nothing
    try await send(
      server, key: key,
      (1...4).map { obfuscatedCrash(pid: $0, mapID: otherMapID) }
        + [javaCrash(pid: 5, message: "x")])
    let markdown = try await brief(server, token: agent, "setup-shop")
    #expect(
      markdown.contains("`crashcart event --id <id>` reads each: 3, 2, 1"), "\(markdown)")
    let newest = try await event(server, token: agent, 3)
    #expect(newest.untrustedBody != nil)
  }
}

@Test func theDeploysToolListsADeployWhateverItsAge() async throws {
  try await withFolder { folder in
    let agent = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: 4)
      return try await createToken(server, "daily-agent")
    }
    // past the kept days: the deploy's row is never swept, and the findings still name it
    try await withServer(in: folder, clockOffsetSeconds: 34 * 24 * hourSeconds) { server in
      try await waitForTheStartPasses(server)
      #expect(try await deploys(server, token: agent).map(\.version) == ["1.0"])
      // the live deploy is in every answer, the last day's among them
      let lastDay = try await server.run(
        ["deploys", "--project", "shop"], environment: ["CRASHCART_TOKEN=\(agent)"])
      #expect(lastDay.end == .exited(0), "\(lastDay.stdout)")
      let rows = try JSONDecoder().decode(DeploysAnswer.self, from: Data(lastDay.stdout.utf8)).rows
      #expect(rows.map(\.version) == ["1.0"])
      // a window that ends before the kept days is no refusal: nothing a deploy's row holds is swept
      let old = try await server.run(
        [
          "deploys", "--project", "shop", "--from_ms", "0", "--to_ms", "\(nowMilliseconds + 1_000)",
        ],
        environment: ["CRASHCART_TOKEN=\(agent)"])
      #expect(old.end == .exited(0), "\(old.stdout)")
    }
  }
}

@Test func eventsPageByTheIdBeforeTheirLast() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    try await send(server, key: key, (1...105).map { javaCrash(pid: Int32($0), message: "x") })
    let group = try #require(
      try await ask(server, token: agent, ["groups", "--project", "shop"]).rows.first?.id)
    let first = try await ask(
      server, token: agent, ["events", "--project", "shop", "--group", "\(group)"])
    #expect(first.rows.map(\.id) == Array((6...105).reversed()))
    #expect(first.about.cut == "rows stop at 100: ask again with before_id 6")
    let second = try await ask(
      server, token: agent,
      ["events", "--project", "shop", "--group", "\(group)", "--before_id", "6"])
    #expect(second.rows.map(\.id) == [5, 4, 3, 2, 1])
    #expect(second.about.cut == nil)
  }
}

@Test func aSymbolFileDeclaredPastTheLimitIsRefusedUnread() async throws {
  try await withServer { server in
    _ = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let limit = 500 << 20
    let status = try server.statusOfPost(
      "/api/v1/symbols?project=shop", declaringBytes: limit + 1,
      headers: [(name: "Authorization", value: "Bearer \(ci)")])
    #expect(status == 400)
    let journal = try server.journal()
    let refusals = journal.filter {
      $0.contains(#""msg":"api: refused""#) && $0.contains("past the \(limit)-byte limit")
    }
    #expect(refusals.count == 1, "\(journal)")
  }
}
