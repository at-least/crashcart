#if os(Linux)
  import VigilHarness
  import VigilWire
  import Foundation
  import Testing

  /// The Android SDK: the test runs where the environment names it, as `gate test` and the Kotlin gate need.
  private let androidHome = ProcessInfo.processInfo.environment["ANDROID_HOME"]

  private let package = "app.vigil.e2e"

  /// Waits until Android's exit records of the e2e app name `crashes` crashes and no process of the app runs, at most
  /// 30 s: the next launch sends what Android recorded, and its `am start -S` stops the app first. The record is the
  /// wait, not the process's name alone: a process Android has started but not yet named for its app is none to
  /// `pidof`, and the next launch then stopped it before it crashed, a death that is no crash and makes no group.
  private func waitForTheCrash(adb: String, serial: String, _ crashes: Int) async throws {
    var records = ""
    for _ in 0..<60 {
      records = try command([
        adb, "-s", serial, "shell", "dumpsys", "activity", "exit-info", package,
      ])
      // pidof exits 1 when no process has the name
      let running = try outcome([adb, "-s", serial, "shell", "pidof", package])
      if records.components(separatedBy: "(APP CRASH(").count - 1 == crashes,
        running.end == .exited(1)
      {
        return
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw HarnessError(
      description:
        "30 s after the launch Android records no \(crashes) crashes of \(package):\n\(records)")
  }

  /// Waits until the project has `count` groups, every report read, for 180 rounds of a second: the SDK sends on its 30 s
  /// tick.
  private func waitForGroups(_ server: Server, token: String, _ count: Int) async throws {
    for _ in 0..<180 {
      let run = try await server.run(
        ["groups", "--project", "android"], environment: ["VIGIL_TOKEN=\(token)"])
      if run.end == .exited(0), try answer(run.stdout).rows.count >= count {
        try await waitForTheWorker(server)
        return
      }
      try await Task.sleep(for: .seconds(1))
    }
    throw HarnessError(
      description: "the project has fewer than \(count) groups: \(try server.journal())")
  }

  /// What tells a run's launches apart, for a count that is not the expected one: the journal's line of each batch
  /// stored (a `"session":true` is a launch's start) and each report read, ActivityManager's lines of the app's process
  /// starts and deaths since the install, where a start `for top-activity` is Android's own relaunch and `for
  /// next-top-activity` the test's, and Android's exit record of each process, with its reason as it is now.
  private func launchesSeen(_ server: Server, adb: String, serial: String) throws -> String {
    let stored = try server.journal().filter {
      $0.contains("\"ingest: ") || $0.contains("\"worker: ")
    }
    let processes = try command([adb, "-s", serial, "logcat", "-d", "-s", "ActivityManager:I"])
      .split(separator: "\n").map(String.init).filter { line in
        line.contains(package)
          && ["Start proc", "has died", "Killing", "Force stopping"].contains { line.contains($0) }
      }
    let records = try command([
      adb, "-s", serial, "shell", "dumpsys", "activity", "exit-info", package,
    ]).split(separator: "\n").map(String.init).filter {
      $0.contains("pid=") || $0.contains("reason=")
    }
    return (stored + processes + records).joined(separator: "\n")
  }

  /// A release build of the e2e app, as an app ships one (the SDK, R8, an NDK library), run on the emulator: its
  /// release step uploads the mapping and the library and registers the release; it crashes in Java and in native code
  /// and is launched again, which logs an error and sends Android's records of the two deaths. With a baseline deploy
  /// before it and two other installs, its release deploys, and the look an hour later opens a new_error of each crash
  /// and of the logged error, whose briefs name the frames the mapping retraced and the library's DWARF named; the
  /// project has no setup gap.
  @Test(.enabled(if: androidHome != nil, "ANDROID_HOME names no Android SDK"))
  func anAndroidAppsCrashesAreBriefedWithTheirFrames() async throws {
    guard let androidHome else { return }
    // the machine has one emulator and one install of the e2e app: two runs at once read each other's crashes
    try await withMachineLock("emulator", holder: checkout.path) {
      let adb = "\(androidHome)/platform-tools/adb"
      let app = checkout.appending(path: "e2e/android")
      guard
        let serial = try command(["./emulator.sh"], in: app).split(separator: "\n").last.map(
          String.init)
      else { throw HarnessError(description: "e2e/android/emulator.sh printed no serial") }
      let abi = try command([adb, "-s", serial, "shell", "getprop", "ro.product.cpu.abi"])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      try command(["./gradlew", "-q", "-Pabi=\(abi)", "assembleRelease"], in: app)
      let apk = app.appending(path: "app/build/outputs/apk/release/app-release.apk")
      try await withFolder { folder in
        let agent = try await withServer(in: folder) { server in
          let key = try await createProject(server, "android")
          let ci = try await createToken(server, "release-step", scope: "ci")
          let agent = try await createToken(server, "daily-agent")
          // the baseline: 0.9, registered with the commits before this one, deployed by four installs
          let earlier = try command(["git", "rev-list", "--max-count=1000", "HEAD~1"])
          let registered = try await server.send(
            .post, "/api/v1/releases?project=android&service=android&version=0.9&build=0.9",
            headers: [(name: "Authorization", value: "Bearer \(ci)")], body: Data(earlier.utf8))
          #expect(registered.status == 200)
          try await launches(server, key: key, version: "0.9", count: 4)
          try command(
            [
              "e2e/android/release.sh", apk.path,
              "e2e/android/app/build/outputs/mapping/release/mapping.txt",
              "e2e/android/app/build/intermediates/merged_native_libs/release", "android",
            ],
            environment: ["VIGIL_URL": server.url.absoluteString, "VIGIL_TOKEN": ci])
          // two installs of 1.0 (1) besides the emulator's, which deploys it
          for _ in 0..<2 {
            let start = try makeBatch(start: true, version: "1.0", build: "1")
            #expect(try await sendRecords(server, key: key, start).status == 200)
          }

          // a new install: Android forgets an uninstalled app's exit records, so the run reads this build's alone
          _ = try outcome([adb, "-s", serial, "uninstall", package])
          try command([adb, "-s", serial, "install", apk.path])
          // launchesSeen reads this run's lines alone
          try command([adb, "-s", serial, "logcat", "-c"])
          guard let serverPort = server.url.port else {
            throw HarnessError(description: "the harness server's URL \(server.url) names no port")
          }
          let port = "tcp:\(serverPort)"
          try command([adb, "-s", serial, "reverse", port, port])
          defer {
            // the app goes first: a connection to a removed reverse aborts adb's server
            _ = try? outcome([adb, "-s", serial, "shell", "am", "force-stop", package])
            _ = try? outcome([adb, "-s", serial, "reverse", "--remove", port])
          }
          func launch(_ extra: [String] = []) throws {
            try command(
              [
                adb, "-s", serial, "shell", "am", "start", "-W", "-S", "-n",
                "\(package)/.MainActivity",
                "--es", "vigil", "http://127.0.0.1:\(serverPort)", "--es", "key", key,
              ] + extra)
          }
          // the install's first launch has no settings: it asks for them, counts no session, and its logged error
          // goes alone; the launches after it are sampled at the rate 1 vigil answers
          try launch()
          try await waitForJournal(server, #""msg":"settings: answered""#)
          for (crashes, crash) in zip(1..., ["jvm", "native"]) {
            try launch(["--es", "crash", crash])
            try await waitForTheCrash(adb: adb, serial: serial, crashes)
          }
          // this launch logs an error inside an operation, and reads the two deaths from Android and sends them at
          // once; its tick sends the logged error, and its lines with the operation, as the launch is sampled (the
          // first launch's operation, ok and outside the sample, is sent by none)
          // an operation stored before this launch is none of its own: the first launch's, never ended, would be
          let before = try server.journal().count
          try launch()
          do {
            try await waitForGroups(server, token: agent, 3)
            // the tick comes 30 s after the launch, past waitForJournal's 20 s
            func stored() throws -> Bool {
              try server.journal().dropFirst(before).contains { $0.contains(#""operations":1"#) }
            }
            for _ in 0..<60 where try !stored() {
              try await Task.sleep(for: .seconds(1))
            }
            #expect(try stored(), "the last launch's operation was stored")
          } catch let error as HarnessError {
            throw HarnessError(
              description:
                "\(error.description)\n\(try launchesSeen(server, adb: adb, serial: serial))")
          }
          // the three launches after the first, sampled, sent their starts: with the baseline's four sessions and
          // 1.0's two, nine; each crash went under the launch it ended, sampled, so two of them crashed
          let counted = try await sessions(server, token: agent, "android")
          let seen = counted == (9, 2) ? "" : try launchesSeen(server, adb: adb, serial: serial)
          #expect(counted == (9, 2), "\(seen)")
          return agent
        }
        // an hour after the deploy: its look opens a new_error of each crash
        try await withServer(in: folder, clockOffsetSeconds: hourSeconds + 60) { server in
          try await waitForTheStartPasses(server)
          let rows = try await work(server, token: agent)
          let gaps = rows.filter { $0.kind == "setup" }
          let findings = rows.filter { $0.kind == "finding" }
          let rules = findings.map { $0.rule ?? "" }
          #expect(gaps.isEmpty, "a setup gap is left: \(rows)")
          #expect(rules == ["newError", "newError", "newError"], "\(rows)")
          var briefs = ""
          for finding in findings {
            briefs += try await brief(server, token: agent, finding.id)
          }
          // CartLoader.load, which R8 renamed and inlined, retraced by the uploaded mapping
          #expect(
            briefs.contains("app.vigil.e2e.CartLoader.load (CartLoader.java:8)"), "\(briefs)")
          // the native frame named by the library's DWARF
          #expect(briefs.contains("write_through_null"), "\(briefs)")
          #expect(briefs.contains("crasher.c:"), "\(briefs)")
          // the logged error's site, which R8 renamed, retraced by the same mapping: past the SDK's own frames
          #expect(
            briefs.contains(
              "app.vigil.e2e.CartSaver.save: e2e cart.save_fail reason=offline"), "\(briefs)")
          #expect(
            briefs.contains("app.vigil.e2e.CartSaver.save (CartSaver.java:10)"), "\(briefs)")
        }
      }
    }
  }
#endif
