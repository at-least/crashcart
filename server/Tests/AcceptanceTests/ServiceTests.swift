import Foundation
import Testing
import VigilHarness
import VigilWire

@Test func aServiceIsMadeByItsFirstRecordAndSetByTheAdminAlone() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    try await waitForTheStartPasses(server)
    let none = try await server.run(["service", "list", "shop"])
    #expect(none.stdout.contains("shop has no service yet"), "\(none.stdout)")

    // an Android batch makes the android service, a registration of ios the ios one
    #expect(try await sendRecords(server, key: key, try makeBatch(start: true)).status == 200)
    try await registerRelease(server, ci: ci, "2.0", [c2], service: "ios")
    let listed = try await server.run(["service", "list", "shop"])
    #expect(
      listed.stdout
        == "android  app  rate 1.0  threshold error\nios  app  rate 1.0  threshold error\n",
      "\(listed.stdout)")

    let set = try await server.run([
      "service", "set", "shop", "android", "--rate", "0.25", "--threshold", "warn", "--budget",
      "sign=in=800", "--budget", "checkout=2000",
    ])
    #expect(set.end == .exited(0), "\(set.stderr)")
    let after = try await server.run(["service", "list", "shop"])
    let android = try #require(after.stdout.split(separator: "\n").first)
    #expect(android.hasPrefix("android  app  rate 0.25 (1.0 taken until "), "\(android)")
    // budgets by name, whatever order they were given in; an operation's name is the app's own words, so a budget
    // splits at its last =
    #expect(
      android.hasSuffix("threshold warn  budget checkout=2000ms  budget sign=in=800ms"),
      "\(android)")

    let refusals: [([String], String)] = [
      (["service", "set", "shop", "web", "--rate", "0.5"], "shop has no service named web"),
      (["service", "set", "shop", "android"], "nothing to set"),
      (["service", "set", "nope", "android", "--rate", "0.5"], "no project is named nope"),
      (["service", "set", "shop", "android", "--rate", "0"], "--rate"),
      (["service", "set", "shop", "android", "--rate", "1.5"], "--rate"),
      (["service", "set", "shop", "android", "--threshold", "loud"], "--threshold"),
      (["service", "set", "shop", "android", "--budget", "checkout"], "--budget"),
      (["service", "set", "shop", "android", "--budget", "checkout=-1"], "--budget"),
    ]
    for (arguments, words) in refusals {
      let run = try await server.run(arguments)
      #expect(run.end == .exited(2), "\(arguments): \(run.stdout)")
      #expect(run.stderr.contains(words), "\(arguments): \(run.stderr)")
    }

    // serve says what another process set, the old settings beside the new
    try await waitForJournal(server, #""msg":"service: set""#)
    let setLine = try server.journal().first { $0.contains(#""msg":"service: set""#) }
    let line = try #require(setLine)
    #expect(line.contains(#""service":"android""#), "\(line)")
    #expect(
      line.contains(#""old":{"budgets":[],"rate":1,"replacedRates":[],"threshold":"error"}"#),
      "\(line)")
    #expect(line.contains(#""rate":0.25"#), "\(line)")
  }
}

@Test func anAppsBatchWithAServerKeyIsRefused() async throws {
  try await withServer { server in
    let appKey = try await createProject(server, "shop")
    // a key is an app's unless named
    let unnamed = try await server.run(["key", "create", "shop"])
    #expect(unnamed.stdout.hasPrefix("app ingest key "), "\(unnamed.stdout)")
    let newestAppKey = try #require(unnamed.stdout.split(separator: " ").dropFirst(3).first)
    #expect(newestAppKey != Substring(appKey))
    let created = try await server.run(["key", "create", "shop", "--kind", "server"])
    #expect(created.stdout.hasPrefix("server ingest key "), "\(created.stdout)")
    let serverKey = try #require(created.stdout.split(separator: " ").dropFirst(3).first)
    let refused = try await sendRecords(
      server, key: String(serverKey), try makeBatch(start: true))
    #expect(refused.status == 403)
    let body = String(decoding: refused.body, as: UTF8.self)
    #expect(body.contains("an app's call is refused with"), "\(body)")
    // the journal names the project the key is of
    try await waitForJournal(server, #""msg":"ingest: refused""#)
    let refusedLine = try server.journal().first { $0.contains(#""msg":"ingest: refused""#) }
    let line = try #require(refusedLine)
    #expect(line.contains(#""project":"shop""#), "\(line)")
    let listed = try await server.run(["key", "list", "shop"])
    #expect(listed.stdout.contains("  server  created "), "\(listed.stdout)")
    // the server key, the newest of all, is not the one an app is told to send with
    #expect(
      listed.stdout.contains(
        "An app sends with the newest app key: Vigil.start(url, key: \"\(newestAppKey)\")"),
      "\(listed.stdout)")
    #expect(listed.stdout.contains("A server's SDK sends with the newest server key: \(serverKey)"))
  }
}

@Test func aServicesDeploysAreItsOwn() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    let ios = API.Platform.ios(executableUUID: UUID(), appBinaries: ["Shop"])
    try await registerRelease(server, ci: ci, "1.0", [c1])
    try await registerRelease(server, ci: ci, "2.0", [c2, c1])
    // the iOS app, one codebase with the Android one, registers the same commits under its own service
    try await registerRelease(server, ci: ci, "1.0", [c1], service: "ios")
    try await launches(server, key: key, version: "1.0", count: 4)
    try await launches(server, key: key, version: "1.0", count: 4, platform: ios)
    try await launches(server, key: key, version: "2.0", count: 4)
    let rows = try await deploys(server, token: token).sorted { $0.id < $1.id }
    #expect(rows.map(\.service) == ["android", "ios", "android"])
    // each service's first deploy is a baseline (no deploy before it), the iOS one though the Android one came first
    #expect(rows.map(\.range.unknown) == ["baseline", "baseline", nil])
    // the Android 2.0 range starts after the Android deploy before it, not the iOS one
    #expect(rows.last?.range.commits == [c2])

    let refused = try await server.send(
      .post, "/api/v1/releases?project=shop&service=iOS&version=1&build=1",
      headers: [(name: "Authorization", value: "Bearer \(ci)")], body: Data(c1.utf8))
    #expect(refused.status == 400)
    let body = String(decoding: refused.body, as: UTF8.self)
    #expect(body.contains("service is iOS, and an app's release is registered as ios or android"))
  }
}
