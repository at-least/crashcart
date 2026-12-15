#if canImport(CrashcartSDK)
  import CrashcartHarness
  import Foundation
  import Testing

  /// Runs `body` with this checkout's own simulator, `crashcart-<checkout folder>`, created on the newest iOS runtime
  /// when it is missing and booted: another checkout's device is never used, so no run erases or reboots one under
  /// another. One it booted is shut down however `body` ended; one that was on before is left on.
  private func withSimulator(_ body: (_ device: String) async throws -> Void) async throws {
    struct List: Decodable {
      struct Device: Decodable {
        var name: String
        var udid: String
        var state: String
      }
      struct Runtime: Decodable {
        struct DeviceType: Decodable {
          var identifier: String
          var productFamily: String
        }
        var identifier: String
        var platform: String
        var isAvailable: Bool
        var supportedDeviceTypes: [DeviceType]
      }
      var devices: [String: [Device]]?
      var runtimes: [Runtime]?
    }
    let name = "crashcart-\(checkout.lastPathComponent)"
    let devices = try JSONDecoder().decode(
      List.self, from: Data(command(["xcrun", "simctl", "list", "devices", "-j"]).utf8))
    let made = devices.devices?.values.joined().first { $0.name == name }
    var udid = made?.udid
    if udid == nil {
      let runtimes = try JSONDecoder().decode(
        List.self, from: Data(command(["xcrun", "simctl", "list", "runtimes", "-j"]).utf8))
      guard
        let runtime = runtimes.runtimes?.last(where: { $0.platform == "iOS" && $0.isAvailable }),
        let type = runtime.supportedDeviceTypes.last(where: { $0.productFamily == "iPhone" })
      else {
        throw HarnessError(
          description: "no available iOS runtime with an iPhone to create \(name) on")
      }
      udid = try command(["xcrun", "simctl", "create", name, type.identifier, runtime.identifier])
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let udid else { throw HarnessError(description: "no simulator \(name)") }
    let wasOn = made.map { $0.state != "Shutdown" } ?? false
    do {
      try command(["xcrun", "simctl", "bootstatus", udid, "-b"])
      try await body(udid)
    } catch {
      // the failure is what the test reports, not a shutdown that fails after it
      if !wasOn { _ = try? outcome(["xcrun", "simctl", "shutdown", udid]) }
      throw error
    }
    if !wasOn { try command(["xcrun", "simctl", "shutdown", udid]) }
  }

  /// The iOS app as a person ships it: built with the SDK from the repository's root package, its release step run
  /// (its dSYM's DWARF uploaded, its release registered with the commits), then launched in a simulator, whose launch
  /// and lines reach the server; the project then has no setup gap.
  @Test func theIOSAppsReleaseStepAndLaunchReachTheServer() async throws {
    try await withServer { server in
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
      try await withSimulator { device in
        // a new install each run: an earlier run's queued batches name a build whose dSYM this server never had
        try command(["xcrun", "simctl", "uninstall", device, "app.crashcart.e2e"])
        try command(["xcrun", "simctl", "install", device, bundle.path])
        try command(
          [
            "xcrun", "simctl", "launch", "--terminate-running-process", device, "app.crashcart.e2e",
          ],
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
      }
      #expect(messages.contains("e2e cart.load_fail reason=offline"), "\(messages)")
      let launched = messages.filter { $0.hasPrefix("e2e launched install=") }
      #expect(!launched.isEmpty, "\(messages)")
      try await waitForTheWorker(server)
      let gaps = try await work(server, token: agent)
      #expect(gaps.isEmpty, "the release step left no setup gap: \(gaps)")
    }
  }
#endif
