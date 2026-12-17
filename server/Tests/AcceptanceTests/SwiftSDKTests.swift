#if canImport(VigilSDK)
  import VigilHarness
  import VigilWire
  import Foundation
  import Synchronization
  import Testing

  @testable import VigilSDK

  /// `work` on a Dispatch thread, as the SDK's queue runs it: the SDK's sends block their thread until a Task answers,
  /// and that Task may need the thread an async test would block.
  private func offThePool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in
      DispatchQueue.global().async { done.resume(returning: work()) }
    }
  }

  /// The Swift SDK's queue and sender as an app runs them, against a server: each install a folder of its own, and a
  /// clock of its own, which begins at the server's, so a 429's backoff is waited out without waiting.
  private final class Device: Sendable {
    private final class Clock: Sendable {
      private let now: Mutex<Date>
      init(at start: Date) { now = Mutex(start) }
      func read() -> Date { now.withLock { $0 } }
      func advance(_ seconds: TimeInterval) { now.withLock { $0 += seconds } }
    }

    let recorder: Recorder
    let folder: URL
    private let clock: Clock
    private let server: Server

    init(_ server: Server, key: String, version: String, build: String, platform: API.Platform)
      throws
    {
      let clock = Clock(at: at(try server.clock.milliseconds()))
      self.clock = clock
      self.server = server
      folder = server.folder.appending(path: "device-\(UUID().uuidString)")
      let launch = API.Launch(
        installID: UUID().uuidString.lowercased(), version: version, build: build,
        environment: .production, osVersion: "18.2", deviceModel: "iPhone17,3",
        platform: platform, sampled: true, rate: 1, threshold: .error)
      let sender = HTTPSender(
        url: server.url, key: key, session: URLSession(configuration: .ephemeral))
      // sampled at the rate 1, with no settings kept: it asks the server for them before it sends
      recorder = Recorder(
        dir: folder, launch: launch, sender: sender, now: { clock.read() },
        elapsedMs: { Int64(clock.read().timeIntervalSince1970 * 1000) }, say: { _ in },
        kept: nil, budgets: nil)
    }

    /// Ticks until the device holds no batch, a second of the server's clock and past the longest backoff between ticks.
    func sendAll() async throws {
      for _ in 0..<20 {
        await offThePool { [recorder] in recorder.tickNow() }
        if try LogQueue(dir: folder).batches().isEmpty { return }
        clock.advance(31 * 60)
        try server.clock.advance(seconds: 1)
      }
      throw HarnessError(description: "the device still holds batches after 20 ticks")
    }
  }

  private let probe = API.Platform.ios(
    executableUUID:
      UUID(
        uuid: (
          0x3A, 0xA4, 0x44, 0x74, 0xDC, 0x71, 0x3F, 0x3C, 0xAD, 0xED, 0x94, 0xC8, 0xDB, 0x9F, 0xBB,
          0xBB
        )),
    appBinaries: ["MXProbe"])

  /// The SDK's sender, as the server answers it: stored, refused for good, or later.
  @Test func theSwiftSDKsSenderReadsTheServersAnswers() async throws {
    try await withServer { server in
      let key = try await createProject(server, "shop")
      let sender = HTTPSender(
        url: server.url, key: key, session: URLSession(configuration: .ephemeral))
      let batch = try JSONDecoder().decode(
        API.SendRecords.Input.self, from: try makeBatch(start: true, platform: probe))
      let stored = await offThePool { sender.send(batch) }
      guard case .stored = stored else {
        Issue.record("a batch the server stores is stored: \(stored)")
        return
      }
      var noID = batch
      noID.batchID = "batch-1"
      guard case .refused(let reason) = await offThePool({ [noID] in sender.send(noID) }) else {
        Issue.record("a batch the server will never store is refused for good")
        return
      }
      #expect(reason.contains("batchID"), "\(reason)")
      let wrongKey = HTTPSender(
        url: server.url, key: "no-such-key", session: URLSession(configuration: .ephemeral))
      guard case .later(let later) = await offThePool({ wrongKey.send(batch) }) else {
        Issue.record("an unknown key keeps the batch for later")
        return
      }
      #expect(later.hasPrefix("http 401: "), "\(later)")
    }
  }

  /// A launch through the SDK is a session and its lines, read back through the CLI as an agent reads them.
  @Test func theSwiftSDKsLaunchAndLinesAreStored() async throws {
    try await withServer { server in
      let key = try await createProject(server, "shop")
      let token = try await createToken(server, "daily-agent")
      let device = try Device(server, key: key, version: "1.4.0", build: "212", platform: probe)
      device.recorder.start()
      let site = API.SwiftSite(fileID: "Shop/Cart.swift", function: "load()", line: 3)
      device.recorder.log(.warn, "cart.load_fail reason=offline", site: site)
      device.recorder.log(.info, "a / slash and ü", site: site)
      try await device.sendAll()
      let run = try await server.run(
        ["logs", "--project", "shop"], environment: ["VIGIL_TOKEN=\(token)"])
      let rows = try answer(run.stdout).rows
      #expect(
        rows.compactMap(\.untrustedMessage).sorted() == [
          "a / slash and ü", "cart.load_fail reason=offline",
        ])
      #expect(rows.compactMap(\.severity).sorted() == ["info", "warn"])
    }
  }

  /// MetricKit's crash, passed by the SDK's subscriber path as Apple wrote it, is a new error of its release whose
  /// brief names the frames of the uploaded dSYM.
  @Test func aMetricKitCrashSentByTheSwiftSDKIsBriefedWithItsFrames() async throws {
    let payload = try fixture("ios/crash-diagnostic.json")
    try await withFolder { folder in
      try await withServer(in: folder) { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        #expect(
          try await uploadSymbolFile(server, ci: ci, project: "shop", fixture("ios/MXProbe.dwarf"))
            .status == 200)
        for _ in 0..<4 {
          let device = try Device(server, key: key, version: "0.9", build: "6", platform: probe)
          device.recorder.start()
          try await device.sendAll()
        }
        try await waitForTheWorker(server)
      }
      // the payload names its own release, 1.0 build 7
      try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
        let key = try #require(try await keyOf(server))
        for index in 0..<4 {
          let device = try Device(server, key: key, version: "1.0", build: "7", platform: probe)
          device.recorder.start()
          if index == 0 {
            device.recorder.report(diagnostics: [payload])
          }
          try await device.sendAll()
        }
        try await waitForTheWorker(server)
      }
      try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
        try await waitForJournal(server, #""msg":"serve: caught up""#)
        let token = try await createToken(server, "daily-agent")
        let release = try #require(try await deploys(server, token: token).first)
        #expect(release.version == "1.0")
        let finding = try #require(release.findings.first)
        let text = try await brief(server, token: token, String(finding))
        #expect(text.contains("MXProbe +0x464c writeThroughNull() ("), "\(text)")
        #expect(text.contains("MXProbe +0x4068 main ("), "\(text)")
      }
    }
  }
#endif
