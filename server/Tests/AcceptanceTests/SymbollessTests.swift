import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

/// The recorded tombstone's crashing library, as its frames and a setup gap name it.
let vendorBinary = "libcrasher.so"

/// Declares shop's `vendorBinary` symbol-less through the CLI.
func declareVendorBinary(_ server: Server) async throws {
  let run = try await server.run([
    "binary", "declare", "shop", vendorBinary, "--reason", "the vendor ships it stripped",
  ])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "binary declare: \(run.end) \(run.stdout) \(run.stderr)")
  }
}

@Test func aDeclaredSymbollessBinarysCrashIsAGroupAndItsDeployVerifiesAFix() async throws {
  let credentials = Credentials()
  var states: [String?] = []
  var unsymbolicated: [Int?] = []
  var titles: [String] = []
  var needs: [AttentionAnswer.Need] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      // 3.0 holds the fix and has the sessions, but the vendor's library crashes in its window, read without a file
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(
        server, key: await credentials.key, version: "3.0", count: 110,
        exits: [try nativeCrash(pid: 7)])
      try await waitForJournal(server, #""msg":"worker: symbolicated""#)
      // declared while 3.0 still watches: the error its window counted stays counted
      try await declareVendorBinary(server)
    } + [
      (
        3 * hourSeconds,
        { server in
          let agent = await credentials.agent
          states.append(try await state(server, token: agent, "1"))
          let third = try await deploys(server, token: agent).first { $0.version == "3.0" }
          states.append(third?.verification.verdict)
          unsymbolicated.append(third?.verification.unsymbolicated?.errors)
          try await registerRelease(server, ci: await credentials.ci, "4.0", [ca, c9])
          try await launches(
            server, key: await credentials.key, version: "4.0", count: 250,
            exits: [try nativeCrash(pid: 8), try nativeCrash(pid: 9)])
        }
      ),
      (
        4 * hourSeconds,
        { server in
          let agent = await credentials.agent
          states.append(try await state(server, token: agent, "1"))
          let fourth = try await deploys(server, token: agent).first { $0.version == "4.0" }
          unsymbolicated.append(fourth?.verification.unsymbolicated?.errors)
          titles = try await ask(server, token: agent, ["groups", "--project", "shop"]).rows
            .compactMap(\.untrustedTitle)
          // the vendor's crash is a finding of its own, by the binary's name and offsets
          states.append(try await state(server, token: agent, "2"))
          let found = try await brief(server, token: agent, "2")
          #expect(found.contains("base.apk!\(vendorBinary) +0x66a"), "\(found)")
          // 3.0's unread error lacked the same file: 4.0's commits are no suspects
          #expect(found.contains("It may be older than its first release"), "\(found)")
          #expect(found.contains("No commit of this deploy is a suspect yet"), "\(found)")
          needs = try await attention(server, token: agent).needs
        }
      ),
    ])
  #expect(states == ["fixed", "inconclusive", "verified", "open"])
  #expect(unsymbolicated == [1, nil])
  #expect(titles.contains("SIGSEGV: SEGV_MAPERR"), "\(titles)")
  #expect(needs.isEmpty, "\(needs)")
}

@Test func aLongLivedCrashInADeclaredSymbollessBinaryIsOngoingAfterItsWeek() async throws {
  try await withFolder { folder in
    let agent = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      try await declareVendorBinary(server)
      try await launches(
        server, key: key, version: "1.0", count: 4, exits: [try nativeCrash(pid: 100)])
      return agent
    }
    try await withServer(in: folder, clockOffsetSeconds: daySeconds) { server in
      let key = try #require(try await keyOf(server))
      try await launches(
        server, key: key, version: "1.0", count: 10,
        exits: try (1...10).map { try nativeCrash(pid: $0) })
    }
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 2 * hourSeconds) {
      server in
      try await waitForTheStartPasses(server)
      let rows = try await listedFindings(server, token: agent)
      #expect(rows.map(\.rule) == ["ongoing"])
      let notices = try await attention(server, token: agent).notices.map(\.notice)
      #expect(!notices.contains("unsymbolicated"), "\(notices)")
    }
  }
}

@Test func aMissingSymbolFilesGapSaysBothWaysOutAndADeclaredBinaryIsNoGap() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    let ci = try await createToken(server, "release-step", scope: "ci")
    try await registerRelease(server, ci: ci, "1.0", [c1])
    try await launches(
      server, key: key, version: "1.0", count: 4, exits: [try nativeCrash(pid: 1)])
    try await waitForJournal(server, #""msg":"worker: symbolicated""#)
    let command =
      "crashcart-admin binary declare shop \(vendorBinary) --reason <why it has no symbol file>"
    let setup = try await brief(server, token: agent, "setup-shop")
    #expect(setup.contains("/api/v1/symbols?project=shop"), "\(setup)")
    #expect(setup.contains(command), "\(setup)")
    let listed = try await work(server, token: agent).first { $0.id == "setup-shop" }
    let item = try #require(listed)
    #expect(item.gaps?.map(\.binary) == [vendorBinary])
    #expect(item.gaps?.first?.step.contains(command) == true)
    let refused = try await verb(
      server, token: agent, ["dismiss", "--id", "setup-shop", "--reason", "a vendor's"])
    #expect(refused.end == .exited(2))
    #expect(refused.stdout.contains("crashcart-admin binary declare"), "\(refused.stdout)")

    try await declareVendorBinary(server)
    // the gap is computed when read: the release that named the id before the declaration has none now
    let setupItems = try await work(server, token: agent).filter { $0.kind == "setup" }
    #expect(setupItems.isEmpty)
    let none = try await verb(server, token: agent, ["brief", "--id", "setup-shop"])
    #expect(none.stdout.contains("None."), "\(none.stdout)")
  }
}

@Test func aBinaryIsDeclaredListedAndUndeclaredByTheAdminAlone() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    try await waitForTheStartPasses(server)
    let refusals: [([String], String)] = [
      (
        ["binary", "declare", "nope", vendorBinary, "--reason", "x"],
        "no project is named nope"
      ),
      (
        ["binary", "declare", "shop", "lib/../x.so", "--reason", "x"],
        "is no binary's name"
      ),
      (["binary", "declare", "shop", vendorBinary, "--reason", ""], "--reason is 0 bytes"),
      (
        ["binary", "undeclare", "shop", vendorBinary],
        "\(vendorBinary) is not declared symbol-less in shop"
      ),
    ]
    for (arguments, words) in refusals {
      let run = try await server.run(arguments)
      #expect(run.end == .exited(2), "\(arguments): \(run.stdout)")
      #expect(run.stderr.contains(words), "\(arguments): \(run.stderr)")
    }
    let empty = try await server.run(["binary", "list", "shop"])
    #expect(empty.stdout.contains("shop has no declared symbol-less binary"))

    try await declareVendorBinary(server)
    let twice = try await server.run([
      "binary", "declare", "shop", vendorBinary, "--reason", "again",
    ])
    #expect(twice.end == .exited(2))
    #expect(twice.stderr.contains("is declared symbol-less in shop already"), "\(twice.stderr)")
    let listed = try await server.run(["binary", "list", "shop"])
    #expect(listed.stdout.contains("\(vendorBinary)  declared "), "\(listed.stdout)")
    #expect(listed.stdout.contains("the vendor ships it stripped"), "\(listed.stdout)")
    // serve says what another process declared
    try await waitForJournal(server, #""msg":"binary: declared""#)
    let line = try server.journal().first { $0.contains(#""msg":"binary: declared""#) }
    let declared = try #require(line)
    #expect(declared.contains(#""project":"shop""#), "\(declared)")
    #expect(declared.contains(#""binary":"libcrasher.so""#), "\(declared)")
    #expect(declared.contains(#""reason":"the vendor ships it stripped""#), "\(declared)")
    // no tool declares: an agent's token reaches no such call
    let listing = try await server.send(
      .post, "/mcp", headers: [(name: "Authorization", value: "Bearer \(agent)")],
      body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8))
    let tools = String(decoding: listing.body, as: UTF8.self)
    #expect(tools.contains(#""name":"findings""#), "\(tools)")
    #expect(!tools.contains(#""name":"binary"#), "\(tools)")

    try await launches(
      server, key: key, version: "1.0", count: 4, exits: [try nativeCrash(pid: 1)])
    try await waitForJournal(server, #""msg":"worker: symbolicated""#)
    #expect(try await groupEvents(server, token: agent) == ["1:1"])

    let undone = try await server.run(["binary", "undeclare", "shop", vendorBinary])
    #expect(undone.end == .exited(0), "\(undone.stderr)")
    try await waitForJournal(server, #""msg":"binary: undeclared""#)
    // not retroactive either way: the group made meanwhile stays, and the next crash lacks its file again
    try await launches(
      server, key: key, version: "1.0", count: 1, exits: [try nativeCrash(pid: 2)])
    try await waitForJournal(server, #""msg":"worker: symbolicated""#, count: 2)
    #expect(try await groupEvents(server, token: agent) == ["1:1"])
    #expect(try await work(server, token: agent).map(\.id).contains("setup-shop"))
  }
}

/// The events tool's answer for unsymbolicated errors, as an agent reads it.
struct UnsymbolicatedRows: Decodable {
  struct Row: Decodable {
    struct Lacked: Decodable, Equatable {
      var kind: String
      var debugID: String

      enum CodingKeys: String, CodingKey {
        case kind
        case debugID = "debug_id"
      }
    }
    var id: Int64
    var bodyKept: Bool
    var lacked: [Lacked]

    enum CodingKeys: String, CodingKey {
      case id, lacked
      case bodyKept = "body_kept"
    }
  }
  var rows: [Row]
}

@Test func theEventsToolListsTheUnsymbolicatedErrorsWithTheFilesTheyLacked() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    // a kill, a named crash and four crashes in a library without its file: only the four are listed
    try await launches(
      server, key: key, version: "1.0", count: 9,
      exits: [exitRecord(reason: 3, pid: 50), javaCrash(pid: 51, message: "x", method: "save")]
        + (try (1...4).map { try nativeCrash(pid: $0) }))
    try await waitForJournal(server, #""msg":"worker: symbolicated""#, count: 6)
    let run = try await verb(
      server, token: agent, ["events", "--project", "shop", "--unsymbolicated"])
    #expect(run.end == .exited(0), "\(run.stdout)")
    let listed = try JSONDecoder().decode(UnsymbolicatedRows.self, from: Data(run.stdout.utf8))
    #expect(listed.rows.map(\.id) == [6, 5, 4, 3])
    // a release's first three keep their bodies
    #expect(listed.rows.map(\.bodyKept) == [false, true, true, true])
    #expect(
      listed.rows.map(\.lacked)
        == Array(repeating: [.init(kind: "elf", debugID: libcrasher)], count: 4))
    let event = try await verb(server, token: agent, ["event", "--id", "5"])
    #expect(event.stdout.contains("noSymbolFile"), "\(event.stdout)")
    let older = try await verb(
      server, token: agent, ["events", "--project", "shop", "--unsymbolicated", "--before_id", "4"])
    #expect(
      try JSONDecoder().decode(UnsymbolicatedRows.self, from: Data(older.stdout.utf8)).rows
        .map(\.id) == [3])
    for (arguments, words) in [
      (["--unsymbolicated", "--group", "1"], "takes a group or unsymbolicated, not both"),
      ([], "group is required"),
    ] {
      let refused = try await verb(
        server, token: agent, ["events", "--project", "shop"] + arguments)
      #expect(refused.end == .exited(2))
      #expect(refused.stdout.contains(words), "\(refused.stdout)")
    }
  }
}
