#if canImport(VigilSDK)
  import VigilHarness
  import Foundation
  import Testing

  /// The id of the booted simulator the app runs in, which the gate makes for the run and deletes after it.
  private func simulator() throws -> String {
    guard let udid = ProcessInfo.processInfo.environment["VIGIL_SIMULATOR"], !udid.isEmpty
    else {
      throw HarnessError(
        description: """
          VIGIL_SIMULATOR names no simulator to run the app in. `gate test` on macOS gives one; to run this \
          test alone, from the repository's root:
          gate simulator "iPhone 17 Pro" newest -- env VIGIL_SIMULATOR={udid} swift test --package-path server \
          --build-system native --filter theIOSAppsReleaseStepAndLaunchReachTheServer
          """)
    }
    return udid
  }

  /// The iOS app as a person ships it: built with the SDK from the repository's root package, its release step run
  /// (its dSYM's DWARF uploaded, its release registered with the commits), then launched in a simulator twice: the
  /// first launch takes its settings, and the second, sampled by them, sends its launch, lines and operation, which
  /// reach the server and count as production's; the project then has no setup gap.
  @Test func theIOSAppsReleaseStepAndLaunchReachTheServer() async throws {
    let device = try simulator()
    // the app stamps its lines by the simulator's clock, which is the machine's
    try await withServerOnTheMachinesClock { server in
      let key = try await createProject(server, "ios")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let agent = try await createToken(server, "daily-agent")
      let app = checkout.appending(path: "e2e/ios")
      let derived = server.folder.appending(path: "derived")
      try command(["xcodegen", "--spec", "project.yml"], in: app)
      try command(
        [
          "xcodebuild", "-project", "VigilE2E.xcodeproj", "-scheme", "VigilE2E",
          "-configuration", "Release",
          "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path,
          "build",
        ], in: app)
      let products = derived.appending(path: "Build/Products/Release-iphonesimulator")
      let bundle = products.appending(path: "VigilE2E.app")
      try command(
        [
          "e2e/ios/release.sh", bundle.path, products.appending(path: "VigilE2E.app.dSYM").path,
          "ios",
        ],
        environment: ["VIGIL_URL": server.url.absoluteString, "VIGIL_TOKEN": ci])

      try command(["xcrun", "simctl", "install", device, bundle.path])
      func launchApp() throws {
        try command(
          ["xcrun", "simctl", "launch", device, "app.vigil.e2e"],
          environment: [
            "SIMCTL_CHILD_VIGIL_URL": server.url.absoluteString,
            "SIMCTL_CHILD_VIGIL_KEY": key,
          ])
      }
      // the install's first launch has no settings: it asks for them, counts no session, and its logged error goes
      // alone with its lines; the launch after it is sampled at the rate 1 vigil answers
      try launchApp()
      try await waitForJournal(server, #""msg":"settings: answered""#)
      let container = try command([
        "xcrun", "simctl", "get_app_container", device, "app.vigil.e2e", "data",
      ]).trimmingCharacters(in: .whitespacesAndNewlines)
      let kept = URL(filePath: container).appending(
        path: "Library/Application Support/vigil/settings")
      // the app keeps the answer once it has read it, a moment after the server wrote its line
      for _ in 0..<100 where !FileManager.default.fileExists(atPath: kept.path) {
        try await Task.sleep(for: .milliseconds(100))
      }
      #expect(
        FileManager.default.fileExists(atPath: kept.path), "the first launch kept no settings")
      try command(["xcrun", "simctl", "terminate", device, "app.vigil.e2e"])
      try launchApp()

      // the SDK sends the sampled launch's lines and its operation on its 30 s tick
      let operationStored = #""operations":1"#
      for _ in 0..<90 {
        if try server.journal().contains(where: { $0.contains(operationStored) }) { break }
        try await Task.sleep(for: .seconds(1))
      }
      try command(["xcrun", "simctl", "terminate", device, "app.vigil.e2e"])
      let stored = try server.journal().contains { $0.contains(operationStored) }
      #expect(stored, "the sampled launch's operation was stored")
      let run = try await server.run(
        ["logs", "--project", "ios"], environment: ["VIGIL_TOKEN=\(agent)"])
      let messages = try answer(run.stdout).rows.compactMap(\.untrustedMessage)
      #expect(messages.contains("e2e cart.load_fail reason=offline"), "\(messages)")
      let launched = messages.filter { $0.hasPrefix("e2e launched install=") }
      #expect(!launched.isEmpty, "\(messages)")
      try await waitForTheWorker(server)
      let counted = try await sessions(server, token: agent, "ios")
      #expect(counted == (1, 0), "a Release build's launch is production's")
      // the error it logged is a group of its site, and crashed no session
      let groups = try await ask(server, token: agent, ["groups", "--project", "ios"]).rows
      #expect(
        groups.map(\.untrustedTitle) == [
          "VigilE2E/E2EApp.swift init(): e2e cart.load_fail reason=offline"
        ], "\(groups)")
      #expect(groups.map(\.outcome) == ["loggedError"])
      let gaps = try await work(server, token: agent)
      #expect(gaps.isEmpty, "the release step left no setup gap: \(gaps)")
    }
  }
#endif
