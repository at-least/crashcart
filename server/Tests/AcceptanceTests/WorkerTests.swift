import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

@Test func anExitRecordCountsInTheReleaseItsProcessPlanted() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    var exit = javaCrash(pid: 1, message: "x")
    exit.releaseVersion = "1.3.0"
    exit.releaseBuild = "200"
    try await send(server, key: key, [exit])
    let group = try #require(
      try await ask(server, token: token, ["groups", "--project", "shop"]).rows.first?.id)
    let run = try await server.run(
      ["events", "--project", "shop", "--group", String(group)],
      environment: ["CRASHCART_TOKEN=\(token)"])
    #expect(run.stdout.contains(#""untrusted_build":"200""#), "\(run.stdout)")
    #expect(run.stdout.contains(#""untrusted_version":"1.3.0""#), "\(run.stdout)")
  }
}

@Test func aSystemFrameElsewhereLeavesAnIOSCrashInItsGroup() async throws {
  try await withServer { server in
    let key = try await createProject(server, "probe")
    let token = try await createToken(server, "daily-agent")
    let ci = try await createToken(server, "release-step", scope: "ci")
    #expect(
      try await uploadSymbolFile(server, ci: ci, project: "probe", fixture("ios/MXProbe.dwarf"))
        .status == 200)
    let payload = String(decoding: try fixture("ios/crash-diagnostic.json"), as: UTF8.self)
    // the same app frames, called from another place in a system library
    let elsewhere = payload.replacingOccurrences(
      of: #""offsetIntoBinaryTextSegment" : 111076"#,
      with: #""offsetIntoBinaryTextSegment" : 111080"#)
    #expect(elsewhere != payload)
    let ios = API.Platform.ios(
      executableUUID:
        try #require(UUID(uuidString: "3AA44474-DC71-3F3C-ADED-94C8DB9FBBBB")),
      appBinaries: ["MXProbe"])
    for body in [payload, elsewhere] {
      let batch = try makeBatch(diagnostics: [body], platform: ios)
      #expect(try await sendBatch(server, key: key, batch).status == 200)
    }
    try await waitForTheWorker(server)
    let groups = try await ask(server, token: token, ["groups", "--project", "probe"]).rows
    #expect(groups.map(\.events) == [2])
  }
}

@Test func aGroupsInstallsAreExactUpToTenAnHour() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    for pid in Int32(1)...11 {
      try await send(server, key: key, [javaCrash(pid: pid, message: "x")])
    }
    let groups = try await ask(server, token: token, ["groups", "--project", "shop"])
    let run = try await server.run(
      ["groups", "--project", "shop"], environment: ["CRASHCART_TOKEN=\(token)"])
    #expect(groups.rows.map(\.installs) == [10])
    #expect(run.stdout.contains(#""installs_at_least":true"#), "\(run.stdout)")
  }
}

@Test func aJavaStackIsRetracedByItsMappingThroughTheWorker() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    let mapping = mappingNamed(
      anrMapID, "com.example.Cart -> a.b:\n    1:1:void load():42:42 -> c\n")
    #expect(try await uploadSymbolFile(server, ci: ci, project: "shop", mapping).status == 200)
    let crash = exitRecord(
      reason: 4, pid: 1,
      javaStackTrace: "java.lang.IllegalStateException: x\n\tat a.b.c(r8-map-id-\(anrMapID):1)\n")
    try await send(server, key: key, [crash])
    let frame = try #require(
      try await event(server, token: token, 1).exceptions?.first?.frames.first)
    #expect(frame.naming == "named")
    #expect(frame.file == "Cart.java")
    #expect(frame.line == 42)
  }
}
