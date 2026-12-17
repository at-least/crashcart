import Foundation
import Testing
import VigilHarness
import VigilWire

/// A second R8 map id, of a build whose mapping a test leaves out.
let otherMapID = "7d1e0f4b9a3c5e6f8091a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f7"

/// A crash in R8-processed code of the build whose mapping is `mapID`: `a.b.c`, which that mapping names.
func obfuscatedCrash(pid: Int32, mapID: String) -> API.AndroidExit {
  exitRecord(
    reason: 4, pid: pid,
    javaStackTrace: "java.lang.IllegalStateException: x\n\tat a.b.c(r8-map-id-\(mapID):1)\n")
}

func cartMapping(_ mapID: String) -> Data {
  mappingNamed(mapID, "com.example.Cart -> a.b:\n    1:1:void load():42:42 -> c\n")
}

/// Each group of the shop as `<id>:<events>`, over every kept day.
func groupEvents(_ server: Server, token: String) async throws -> [String] {
  try await ask(server, token: token, ["groups", "--project", "shop", "--from_ms", "0"]).rows.map {
    "\($0.id ?? 0):\($0.events ?? 0)"
  }
}

/// What a timeline's steps saw, in order.
actor Seen {
  var lines: [String] = []

  func add(_ line: String) {
    lines.append(line)
  }
}

@Test func aSymbolFileArrivingLateSplitsNoGroupAndItsWindowVerifiesNoFix() async throws {
  let credentials = Credentials()
  let seen = Seen()
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 4)
      }
    ),
    (
      hourSeconds,
      { server in
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 8,
          exits: try (1...3).map { try nativeCrash(pid: $0) })
      }
    ),
    (
      2 * hourSeconds,
      { server in
        let agent = await credentials.agent
        // the library's file is missing: its three crashes are no group and no finding, and the gap names the file
        await seen.add("groups \(try await groupEvents(server, token: agent))")
        let listed = try await work(server, token: agent, all: true)
        await seen.add(
          "work \(listed.map(\.id)) \(listed.first?.gaps?.compactMap(\.debugID) ?? [])")
        guard
          try await uploadSymbolFile(
            server, ci: await credentials.ci, project: "shop",
            fixture("symbolicate/libcrasher.so")
          ).status == 200
        else { throw HarnessError(description: "the symbol file was refused") }
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 4,
          exits: try (11...13).map { try nativeCrash(pid: $0) })
      }
    ),
    (
      3 * hourSeconds,
      { server in
        let agent = await credentials.agent
        // the crashes after the file are one group, new in 2.0
        await seen.add("groups \(try await groupEvents(server, token: agent))")
        await seen.add("findings \(try await findingStates(server, token: agent))")
        try await must(server, token: agent, ["fix", "--id", "1", "--commit", c9])
        try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
        try await launches(
          server, key: await credentials.key, version: "3.0", count: 110,
          exits: try (21...25).map { try nativeCrash(pid: $0) })
      }
    ),
    (
      4 * hourSeconds,
      { server in
        let agent = await credentials.agent
        // 3.0 holds the fix and still crashes in the one group: the fix is back open, not verified
        await seen.add("groups \(try await groupEvents(server, token: agent))")
        await seen.add("findings \(try await findingStates(server, token: agent))")
      }
    ),
  ])
  #expect(
    await seen.lines == [
      "groups []", "work [\"setup-shop\"] [\"\(libcrasher)\"]", "groups [\"1:3\"]",
      "findings [\"1:newError:open\"]", "groups [\"1:8\"]", "findings [\"1:newError:open\"]",
    ])
}

@Test func aJavaCrashBeforeItsMappingArrivesIsNoGroupOfItsOwn() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let agent = try await createToken(server, "daily-agent")
    try await send(server, key: key, [obfuscatedCrash(pid: 1, mapID: anrMapID)])
    #expect(try await groupEvents(server, token: agent) == [])
    #expect(
      try await uploadSymbolFile(server, ci: ci, project: "shop", cartMapping(anrMapID)).status
        == 200)
    try await send(
      server, key: key,
      [obfuscatedCrash(pid: 2, mapID: anrMapID), obfuscatedCrash(pid: 3, mapID: anrMapID)])
    #expect(try await groupEvents(server, token: agent) == ["1:2"])
  }
}

/// 1.0 with 110 sessions and no crash; an hour later 2.0 with `exits` and the 280 sessions that decide it (275: those
/// a doubled crash rate would show 5 crashes in).
func twoReleases(_ credentials: Credentials, exits: @escaping () throws -> [API.AndroidExit])
  -> [(offset: Int64, step: (Server) async throws -> Void)]
{
  [
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 110)
      }
    ),
    (
      hourSeconds,
      { server in
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 280, exits: try exits())
      }
    ),
  ]
}

@Test func aDeployWithAnUnsymbolicatedCrashInItsWindowCannotPass() async throws {
  let credentials = Credentials()
  let seen = DeployRows()
  var crashed = 0
  var kept: [String?] = []
  try await timeline(
    twoReleases(credentials) { [obfuscatedCrash(pid: 1, mapID: otherMapID)] } + [
      (
        2 * hourSeconds,
        { server in
          let agent = await credentials.agent
          await seen.set(try await deploys(server, token: agent).first { $0.version == "2.0" })
          // the crash still ends its session crashed, and its body is kept for whoever reads the release
          crashed = try await sessions(server, token: agent).1
          let report = try await event(server, token: agent, 1)
          kept = [report.symbolication, report.exceptions?.first?.frames.first?.naming]
          kept.append(report.untrustedBody == nil ? "no body" : "body")
        }
      )
    ])
  let second = try #require(await seen.row)
  #expect(second.verification.verdict == "inconclusive")
  #expect(second.verification.reason == "unsymbolicated")
  #expect(second.verification.unsymbolicated?.errors == 1)
  #expect(second.verification.unsymbolicated?.missing.map(\.debugID) == [otherMapID])
  #expect(second.verification.unsymbolicated?.missing.map(\.kind) == ["r8Mapping"])
  #expect(second.findings == [])
  #expect(crashed == 1)
  #expect(kept == ["done", "noSymbolFile", "body"])
}

@Test func aCrashWithNoFrameOfTheAppsOwnIsGroupedAndItsDeployCanPass() async throws {
  let credentials = Credentials()
  let seen = DeployRows()
  var groups: [String] = []
  // one crash of a group older than 2.0, wholly in the platform's code: no symbol file could name it
  try await timeline(
    [
      (
        0,
        { server in
          let key = try await createProject(server, "shop")
          let ci = try await createToken(server, "release-step", scope: "ci")
          let agent = try await createToken(server, "daily-agent")
          await credentials.set(key: key, ci: ci, agent: agent)
          try await launches(
            server, key: key, version: "1.0", count: 110,
            diagnostics: [try platformCrash(1, version: "1.0")])
        }
      ),
      (
        hourSeconds,
        { server in
          // 1.0's one crash in 110 sessions asks 138 of 2.0 to decide
          try await launches(
            server, key: await credentials.key, version: "2.0", count: 145,
            diagnostics: [try platformCrash(2, version: "2.0")])
        }
      ),
      (
        2 * hourSeconds,
        { server in
          let agent = await credentials.agent
          groups = try await groupEvents(server, token: agent)
          await seen.set(try await deploys(server, token: agent).first { $0.version == "2.0" })
        }
      ),
    ])
  #expect(groups == ["1:2"])
  #expect(await seen.row?.verification.verdict == "pass")
}

/// The recorded MetricKit crash as the release `version` (its build the same unless given) wrote it, the `number`-th
/// of its kind; sent by a launch that lists no binary of the app's, every frame of it is the platform's.
func platformCrash(_ number: Int, version: String, build: String? = nil) throws -> String {
  let build = build ?? version
  let payload = String(decoding: try fixture("ios/crash-diagnostic.json"), as: UTF8.self)
    .replacing(#""appVersion" : "1.0""#, with: #""appVersion" : "\#(version)""#)
    .replacing(#""appBuildVersion" : "7""#, with: #""appBuildVersion" : "\#(build)""#)
  guard payload.contains(#""appBuildVersion" : "\#(build)""#) else {
    throw HarnessError(description: "the recorded payload names no build 7 to replace")
  }
  return payload + String(repeating: " ", count: number)
}

@Test func anUnsymbolicatedCrashBesideANamedNewErrorStillOpensItsFinding() async throws {
  let credentials = Credentials()
  let seen = DeployRows()
  var findings: [String] = []
  try await timeline(
    twoReleases(credentials) {
      [obfuscatedCrash(pid: 1, mapID: otherMapID), crashG(2)]
    } + [
      (
        2 * hourSeconds,
        { server in
          let agent = await credentials.agent
          await seen.set(try await deploys(server, token: agent).first { $0.version == "2.0" })
          findings = try await findingStates(server, token: agent)
        }
      )
    ])
  let second = try #require(await seen.row)
  #expect(second.verification.verdict == "regressed")
  #expect(second.verification.regressions == [.init(rule: "newError", group: 1)])
  #expect(second.verification.unsymbolicated?.errors == 1)
  #expect(findings == ["1:newError:open"])
}

@Test func aFixWaitsForALaterDeployWhenItsWindowHoldsAnUnsymbolicatedCrash() async throws {
  let credentials = Credentials()
  var states: [String?] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      // 3.0 holds the fix and has the sessions, but its own mapping is missing: its crash may be G
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(
        server, key: await credentials.key, version: "3.0", count: 110,
        exits: [obfuscatedCrash(pid: 7, mapID: otherMapID)])
    } + [
      (
        3 * hourSeconds,
        { server in
          let agent = await credentials.agent
          states.append(try await state(server, token: agent, "1"))
          let third = try await deploys(server, token: agent).first { $0.version == "3.0" }
          states.append(third?.verification.verdict)
          try await registerRelease(server, ci: await credentials.ci, "4.0", [ca, c9])
          try await launches(server, key: await credentials.key, version: "4.0", count: 250)
        }
      ),
      (
        4 * hourSeconds,
        { server in
          states.append(try await state(server, token: await credentials.agent, "1"))
        }
      ),
    ])
  // 3.0's 4 sessions before it are too few to compare, so its verdict is inconclusive either way; the fix waits
  #expect(states == ["fixed", "inconclusive", "verified"])
}

@Test func aSymbolFileUnderTheIdOfABinaryTheAppDoesNotShipRenamesNoFrame() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let agent = try await createToken(server, "daily-agent")
    // the launch lists no binary, so every frame of the recorded crash is the platform's
    try await send(server, key: key, diagnostics: [try platformCrash(1, version: "1.4.0")])
    #expect(
      try await uploadSymbolFile(server, ci: ci, project: "shop", fixture("ios/MXProbe.dwarf"))
        .status == 200)
    try await send(server, key: key, diagnostics: [try platformCrash(2, version: "1.4.0")])
    #expect(try await groupEvents(server, token: agent) == ["1:2"])
    let frames = try await event(server, token: agent, 2).exceptions?.first?.frames
    let named = frames?.map(\.naming).filter { $0 != "noSymbolFile" }
    #expect(named == [])
  }
}

@Test func aDiagnosticALaterBuildSendsIsGroupedByItsOwnBuildsBinaries() async throws {
  try await withServer { server in
    let key = try await createProject(server, "probe")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let agent = try await createToken(server, "daily-agent")
    #expect(
      try await uploadSymbolFile(server, ci: ci, project: "probe", fixture("ios/MXProbe.dwarf"))
        .status == 200)
    let uuid = try #require(UUID(uuidString: "3aa44474-dc71-3f3c-aded-94c8db9fbbbb"))
    let first = API.Platform.ios(executableUUID: uuid, appBinaries: ["MXProbe"])
    // the next build renamed its executable, and its first launch sends the crash that ended the build before it
    let second = API.Platform.ios(executableUUID: UUID(), appBinaries: ["Probe"])
    for (number, launch) in [(1, (first, "1.0", "7")), (2, (second, "2.0", "8"))] {
      let batch = try makeBatch(
        diagnostics: [try platformCrash(number, version: "1.0", build: "7")], platform: launch.0,
        version: launch.1, build: launch.2)
      #expect(try await sendRecords(server, key: key, batch).status == 200)
    }
    try await waitForTheWorker(server)
    let groups = try await ask(
      server, token: agent, ["groups", "--project", "probe", "--from_ms", "0"])
    #expect(groups.rows.map(\.events) == [2])
  }
}

@Test func unsymbolicatedCrashesKeepTheirFirstThreeBodiesInARelease() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    // one install, one hour: the first three of the release are kept, and they are the hour's two and more
    try await send(server, key: key, (1...5).map { obfuscatedCrash(pid: $0, mapID: otherMapID) })
    var kept: [Bool] = []
    for id in 1...5 {
      kept.append(try await event(server, token: agent, Int64(id)).untrustedBody != nil)
    }
    #expect(kept == [true, true, true, false, false])
    #expect(try await sessions(server, token: agent).1 == 5)
  }
}

@Test func aCrashRateRiseOfUnsymbolicatedCrashesIsStillCrashRate() async throws {
  let rows = try await twoDeploys(
    first: (100, (1...4).map { kill(pid: $0) }),
    second: (100, (1...20).map { obfuscatedCrash(pid: $0, mapID: otherMapID) }))
  let second = try #require(rows.first)
  #expect(second.verification.verdict == "regressed")
  #expect(second.verification.regressions == [.init(rule: "crashRate", group: nil)])
  #expect(second.verification.unsymbolicated?.errors == 20)
  #expect(second.findings.count == 1)
}

@Test func anErrorNoSymbolFileNamesIsAStatusLineForAWeek() async throws {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      try await launches(server, key: key, version: "1.0", count: 4)
      let before = try await status(server, token: agent).lines.map(\.line)
      #expect(!before.contains("unsymbolicated"), "\(before)")
      // a library whose file was never uploaded crashes once
      try await launches(
        server, key: key, version: "1.0", count: 1, exits: [try nativeCrash(pid: 1)])
      let after = try await status(server, token: agent).lines.filter {
        $0.line == "unsymbolicated"
      }
      #expect(after.map(\.project) == ["shop"])
      #expect(after.first?.unsymbolicated?.errors == 1)
      #expect(after.first?.unsymbolicated?.missing.map(\.kind) == ["elf"])
      #expect(after.first?.unsymbolicated?.missing.map(\.debugID) == [libcrasher])
      #expect(after.first?.detail.contains("vigil brief --id setup-shop") == true)
      // it is no group and no finding: the setup item is the only work
      #expect(try await work(server, token: agent, all: true).map(\.id) == ["setup-shop"])
    }
    try await withServer(in: folder, clockOffsetSeconds: 8 * daySeconds) { server in
      try await waitForTheStartPasses(server)
      let agent = try await createToken(server, "later-agent")
      let later = try await status(server, token: agent).lines.map(\.line)
      #expect(!later.contains("unsymbolicated"), "\(later)")
    }
  }
}

@Test func aNewErrorWhoseFileArrivedLateSaysItMayBeOlderThanItsRelease() async throws {
  let credentials = Credentials()
  var briefs: [String] = []
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 4)
      }
    ),
    (
      hourSeconds,
      { server in
        // 2.0 crashes three times in obfuscated code before its mapping is uploaded: no group
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 4,
          exits: (1...3).map { obfuscatedCrash(pid: $0, mapID: anrMapID) })
      }
    ),
    (
      2 * hourSeconds,
      { server in
        guard
          try await uploadSymbolFile(
            server, ci: await credentials.ci, project: "shop", cartMapping(anrMapID)
          ).status == 200
        else { throw HarnessError(description: "the mapping was refused") }
        // the same crash in 3.0 is a group whose first release is 3.0, beside a crash that is new in it
        try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
        try await launches(
          server, key: await credentials.key, version: "3.0", count: 6,
          exits: (11...13).map { obfuscatedCrash(pid: $0, mapID: anrMapID) } + [crashG(21)])
      }
    ),
    (
      3 * hourSeconds,
      { server in
        let agent = await credentials.agent
        for row in try await work(server, token: agent, all: true) where row.kind == "finding" {
          briefs.append(try await brief(server, token: agent, row.id))
        }
      }
    ),
  ])
  let late = try #require(briefs.first { $0.contains("com.example.Cart") })
  #expect(late.contains("first release: 3.0 (3.0)"))
  #expect(late.contains("It may be older than its first release"), "\(late)")
  #expect(late.contains("2.0 (2.0): 3, lacking an R8 mapping \(anrMapID)"), "\(late)")
  #expect(late.contains("No commit of this deploy is a suspect yet"))
  // a crash whose frames no symbol file names is new in 3.0, its range the suspects
  let new = try #require(briefs.first { !$0.contains("com.example.Cart") })
  #expect(!new.contains("It may be older than its first release"))
  #expect(new.contains("The commits the deploy brought, newest first:\n\n- \(c9)"), "\(new)")
  #expect(!new.contains("No commit of this deploy is a suspect yet"))
}

/// A crash of a release no install of which reached the server (an exit record of the release before an update) names
/// its file in the setup item as the launch's own release's crash does: a release any production report named is
/// production's.
@Test func aSetupGapNamesTheFileOfAReleaseOnlyAReportNamed() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    var exit = try nativeCrash(pid: 1)
    exit.releaseVersion = "1.0"
    exit.releaseBuild = "1.0"
    try await launches(server, key: key, version: "2.0", count: 4, exits: [exit])
    let listed = try await work(server, token: agent, all: true)
    #expect(listed.map(\.id) == ["setup-shop"])
    #expect((listed.first?.gaps ?? []).compactMap(\.debugID) == [libcrasher])
  }
}
