import Foundation
import Synchronization
import VigilWire

/// One launch's items, kept on the device and sent in batches. `log` returns at once; the one serial queue writes,
/// seals and sends, in the order it was asked.
///
/// A disk failure (iOS reports "No space left on device" from the field) stops the recorder for the rest of the
/// launch and is said once through `say` (the system log): the app it runs in must not fail over its logging.
final class Recorder: Sendable {
  static let tickInterval: TimeInterval = 30

  let installID: String
  private let tickInterval: TimeInterval
  private let now: @Sendable () -> Date
  private let queue = DispatchQueue(label: "vigil")
  /// Locked on `queue` alone, so no caller waits for it: a tick holds it while a batch is sent.
  private let recording: Mutex<Recording>

  init(
    dir: URL, launch: API.Launch, sender: any Sender, now: @escaping @Sendable () -> Date,
    say: @escaping @Sendable (String) -> Void, cap: Int = batchLimitBytes,
    tickInterval: TimeInterval = Recorder.tickInterval
  ) {
    installID = launch.installID
    self.tickInterval = tickInterval
    self.now = now
    recording = Mutex(
      Recording(
        items: LogQueue(dir: dir, cap: cap), launch: launch, sender: sender, now: now, say: say))
  }

  /// Opens the queue, seals the launch's first batch, `launchStart` true, whatever else the launch does (vigil
  /// counts a session by it), and ticks at once: an app that dies before the first timer tick still sends, and a queue
  /// that launches dying young left past the cap is trimmed.
  func start() {
    let at = now()
    queue.async {
      self.run {
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(
          deadline: .now() + self.tickInterval, repeating: self.tickInterval)
        timer.setEventHandler { self.run { try $0.tick() } }
        timer.resume()
        $0.timer = timer
        let unreadable = try $0.items.open(launch: $0.launch)
        try $0.items.sealStart()
        if unreadable > 0 {
          try $0.append(
            .warn, "vigil.queue status=unreadable dropped_lines=\(unreadable)", at: at)
        }
        try $0.tick()
      }
    }
  }

  /// Stops recording for the launch and says `diskFailure` once: called in place of `start` when the disk failed
  /// before the recorder could.
  func stop(_ diskFailure: any Error) {
    queue.async { self.run { _ in throw diskFailure } }
  }

  /// Appends the line; an `error` or a `fatal` the launch logs for the first time at `site` is also sealed as a
  /// logged error of its own, so a loop that logs one error a hundred times sends one report. The SDK's own lines
  /// have no site, nil, and send none.
  func log(_ severity: Vigil.Severity, _ message: String, site: API.SwiftSite?) {
    let at = now()
    queue.async {
      self.run {
        try $0.append(severity, message, at: at)
        guard let site, severity == .error || severity == .fatal,
          $0.reportedSites.insert(site).inserted
        else { return }
        // sent at the site's first line, before a later one could be counted
        let logged = API.LoggedError(
          at: at, severity: severity.wire, message: message, count: 1, site: .swift(site))
        if !(try $0.items.seal(.loggedError(logged))) {
          try $0.append(
            .warn,
            "vigil.queue status=too_large "
              + "dropped_logged_error_message_bytes=\(message.utf8.count)", at: $0.now())
        }
      }
    }
  }

  /// Queues each MetricKit diagnostic payload, as Apple wrote it, as a batch of its own (a hang's call stack tree
  /// alone runs to megabytes, and `trim` drops whole batches), and ticks: a crash is sent without waiting for the
  /// timer.
  func report(diagnostics: [Data]) {
    queue.async {
      self.run {
        for payload in diagnostics
        where
          !(try $0.items.seal(
            .metricKitDiagnostic(
              API.MetricKitDiagnostic(payloadJSON: String(decoding: payload, as: UTF8.self)))))
        {
          try $0.append(
            .warn, "vigil.queue status=too_large dropped_payload_bytes=\(payload.count)",
            at: $0.now())
        }
        try $0.tick()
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
    queue.sync { run { try $0.tick() } }
  }

  private func run(_ work: @Sendable (inout Recording) throws -> Void) {
    dispatchPrecondition(condition: .onQueue(queue))
    recording.withLock { $0.run(work) }
  }
}

/// What the recorder's queue writes, seals and sends, and how its sending goes.
private struct Recording {
  private static let maxBackoff: TimeInterval = 30 * 60
  private static let backoffSteps = 6

  let items: LogQueue
  let launch: API.Launch
  let sender: any Sender
  let now: @Sendable () -> Date
  let say: @Sendable (String) -> Void
  /// Held, as a timer no one holds is cancelled.
  var timer: (any DispatchSourceTimer)?
  var failures = 0
  var nextSendAt = Date.distantPast
  var stopped = false
  /// The sites the launch reported a logged error of.
  var reportedSites: Set<API.SwiftSite> = []

  /// Does the work unless a failure stopped the launch's recording, which the work's own failure does.
  mutating func run(_ work: (inout Recording) throws -> Void) {
    guard !stopped else { return }
    do {
      try work(&self)
    } catch {
      stopped = true
      say("vigil stopped recording: \(error)")
    }
  }

  mutating func append(_ severity: Vigil.Severity, _ message: String, at: Date) throws {
    let tooLarge = try items.append(
      API.LogLine(at: at, severity: severity.wire, message: message, attributes: []))
    if tooLarge > 0 {
      try append(.warn, "vigil.queue status=too_large dropped_lines=\(tooLarge)", at: now())
    }
  }

  mutating func tick() throws {
    if items.pendingLines > 0 {
      let tooLarge = try items.seal()
      if tooLarge > 0 {
        try append(.warn, "vigil.queue status=too_large dropped_lines=\(tooLarge)", at: now())
      }
    }
    let dropped = try items.trim()
    if !dropped.isEmpty {
      try append(
        .warn,
        "vigil.queue status=full dropped_lines=\(dropped.lines) dropped_payloads=\(dropped.payloads) "
          + "dropped_starts=\(dropped.starts)", at: now())
    }
    guard now() >= nextSendAt else { return }
    for file in try items.batches() {
      // a file that holds no batch this SDK reads is answered as vigil would answer it
      let sent =
        try items.read(file).map(sender.send)
        ?? .refused("the file holds no batch this SDK reads")
      switch sent {
      case .stored:
        try FileManager.default.removeItem(at: file)
      case .refused(let reason):
        try FileManager.default.removeItem(at: file)
        try append(.warn, "vigil.send status=refused reason=\(reason)", at: now())
      case .later(let reason):
        if failures == 0 {
          say("vigil could not send, will retry: \(reason)")
        }
        failures += 1
        let backoff = Recorder.tickInterval * Double(1 << min(failures - 1, Self.backoffSteps))
        nextSendAt = now().addingTimeInterval(min(Self.maxBackoff, backoff))
        return
      }
    }
    failures = 0
  }
}
