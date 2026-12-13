import CrashcartWire
import Foundation

/// One launch's items, kept on the device and sent in batches. `log` returns at once; the one serial queue writes,
/// seals and sends, so nothing here is locked.
///
/// A disk failure (iOS reports "No space left on device" from the field) stops the recorder for the rest of the
/// launch and is said once through `say` (the system log): the app it runs in must not fail over its logging.
final class Recorder: @unchecked Sendable {
  private static let tickInterval: TimeInterval = 30
  private static let maxBackoff: TimeInterval = 30 * 60
  private static let backoffSteps = 6

  private let queue = DispatchQueue(label: "crashcart")
  private let items: LogQueue
  private let launch: API.Launch
  private let sender: any Sender
  private let now: @Sendable () -> Date
  private let say: @Sendable (String) -> Void
  private var timer: (any DispatchSourceTimer)?
  private var failures = 0
  private var nextSendAt = Date.distantPast
  private var stopped = false

  init(
    dir: URL, launch: API.Launch, sender: any Sender, now: @escaping @Sendable () -> Date,
    say: @escaping @Sendable (String) -> Void, cap: Int = batchLimitBytes
  ) {
    items = LogQueue(dir: dir, cap: cap)
    self.launch = launch
    self.sender = sender
    self.now = now
    self.say = say
  }

  var installID: String {
    launch.installID
  }

  /// Opens the queue, seals the launch's first batch, `launchStart` true, whatever else the launch does (crashcart
  /// counts a session by it), and ticks at once: an app that dies before the first timer tick still sends, and a queue
  /// that launches dying young left past the cap is trimmed.
  func start() {
    let at = now()
    queue.async {
      self.run {
        let unreadable = try self.items.open(launch: self.launch)
        try self.items.sealStart()
        if unreadable > 0 {
          try self.append(
            .warn, "crashcart.queue status=unreadable dropped_lines=\(unreadable)", at: at)
        }
        try self.tick()
      }
    }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval)
    timer.setEventHandler { self.run(self.tick) }
    timer.resume()
    self.timer = timer
  }

  /// Stops recording for the launch and says `diskFailure` once: called in place of `start` when the disk failed
  /// before the recorder could.
  func stop(_ diskFailure: any Error) {
    queue.async { self.run { throw diskFailure } }
  }

  func log(_ severity: Crashcart.Severity, _ message: String) {
    let at = now()
    queue.async { self.run { try self.append(severity, message, at: at) } }
  }

  /// Queues each MetricKit diagnostic payload, as Apple wrote it, as a batch of its own (a hang's call stack tree
  /// alone runs to megabytes, and `trim` drops whole batches), and ticks: a crash is sent without waiting for the
  /// timer.
  func report(diagnostics: [Data]) {
    queue.async {
      self.run {
        for payload in diagnostics
        where
          !(try self.items.seal(
            API.MetricKitDiagnostic(payloadJSON: String(decoding: payload, as: UTF8.self))))
        {
          try self.append(
            .warn, "crashcart.queue status=too_large dropped_payload_bytes=\(payload.count)",
            at: self.now())
        }
        try self.tick()
      }
    }
  }

  /// Waits until the recorder's queue has done what was asked of it before, for tests.
  @available(*, noasync)
  func settle() {
    queue.sync {}
  }

  /// Runs a tick on the recorder's queue and waits for it, for tests: the tick's sends block it, as `Sender.send` says.
  @available(*, noasync)
  func tickNow() {
    queue.sync { run(tick) }
  }

  private func run(_ work: () throws -> Void) {
    guard !stopped else { return }
    do {
      try work()
    } catch {
      stopped = true
      say("crashcart stopped recording: \(error)")
    }
  }

  private func append(_ severity: Crashcart.Severity, _ message: String, at: Date) throws {
    let tooLarge = try items.append(
      API.Log(at: at, severity: severity.wire, message: message))
    if tooLarge > 0 {
      try append(.warn, "crashcart.queue status=too_large dropped_lines=\(tooLarge)", at: now())
    }
  }

  private func tick() throws {
    if items.pendingLines > 0 {
      let tooLarge = try items.seal()
      if tooLarge > 0 {
        try append(.warn, "crashcart.queue status=too_large dropped_lines=\(tooLarge)", at: now())
      }
    }
    let dropped = try items.trim()
    if !dropped.isEmpty {
      try append(
        .warn,
        "crashcart.queue status=full dropped_lines=\(dropped.lines) dropped_payloads=\(dropped.payloads) "
          + "dropped_starts=\(dropped.starts)", at: now())
    }
    guard now() >= nextSendAt else { return }
    for file in try items.batches() {
      // a file that holds no batch this SDK reads is answered as crashcart would answer it
      let sent =
        try items.read(file).map(sender.send)
        ?? .refused("the file holds no batch this SDK reads")
      switch sent {
      case .stored:
        try FileManager.default.removeItem(at: file)
      case .refused(let reason):
        try FileManager.default.removeItem(at: file)
        try append(.warn, "crashcart.send status=refused reason=\(reason)", at: now())
      case .later(let reason):
        if failures == 0 {
          say("crashcart could not send, will retry: \(reason)")
        }
        failures += 1
        let backoff = Self.tickInterval * Double(1 << min(failures - 1, Self.backoffSteps))
        nextSendAt = now().addingTimeInterval(min(Self.maxBackoff, backoff))
        return
      }
    }
    failures = 0
  }
}
