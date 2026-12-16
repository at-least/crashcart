#if canImport(CrashcartSDK)
  import CrashcartHarness
  import Foundation
  import Testing

  /// The id of the booted simulator the app runs in, which the gate makes for the run and deletes after it.
  private func simulator() throws -> String {
    guard let udid = ProcessInfo.processInfo.environment["CRASHCART_SIMULATOR"], !udid.isEmpty
    else {
      throw HarnessError(
        description: """
          CRASHCART_SIMULATOR names no simulator to run the app in. `gate test --all` gives one; to run this test \
          alone, from the repository's root:
          gate simulator "iPhone 17 Pro" newest -- env CRASHCART_SIMULATOR={udid} swift test --package-path server \
          --build-system native --filter theIOSAppsReleaseStepAndLaunchReachTheServer
          """)
    }
    return udid
  }

  /// The iOS app as a person ships it: built with the SDK from the repository's root package, its release step run
  /// (its dSYM's DWARF uploaded, its release registered with the commits), then launched in a simulator, whose launch
  /// and lines reach the server and count as production's; the project then has no setup gap.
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
          "xcodebuild", "-project", "CrashcartE2E.xcodeproj", "-scheme", "CrashcartE2E",
          "-configuration", "Release",
          "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived.path,
          "build",
        ], in: app)
      let products = derived.appending(path: "Build/Products/Release-iphonesimulator")
      let bundle = products.appending(path: "CrashcartE2E.app")
      try command(
        [
          "e2e/ios/release.sh", bundle.path, products.appending(path: "CrashcartE2E.app.dSYM").path,
          "ios",
        ],
        environment: ["CRASHCART_URL": server.url.absoluteString, "CRASHCART_TOKEN": ci])

      var messages: [String] = []
      try command(["xcrun", "simctl", "install", device, bundle.path])
      try command(
        ["xcrun", "simctl", "launch", device, "app.crashcart.e2e"],
        environment: [
          "SIMCTL_CHILD_CRASHCART_URL": server.url.absoluteString,
          "SIMCTL_CHILD_CRASHCART_KEY": key,
        ])

      // the SDK sends on its 30 s tick
      for _ in 0..<90 where messages.count < 2 {
        try await Task.sleep(for: .seconds(1))
        let run = try await server.run(
          ["logs", "--project", "ios"], environment: ["CRASHCART_TOKEN=\(agent)"])
        messages = try answer(run.stdout).rows.compactMap(\.untrustedMessage)
      }
      try command(["xcrun", "simctl", "terminate", device, "app.crashcart.e2e"])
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
          "CrashcartE2E/E2EApp.swift init(): e2e cart.load_fail reason=offline"
        ], "\(groups)")
      #expect(groups.map(\.outcome) == ["loggedError"])
      let gaps = try await work(server, token: agent)
      #expect(gaps.isEmpty, "the release step left no setup gap: \(gaps)")
    }
  }
#endif
