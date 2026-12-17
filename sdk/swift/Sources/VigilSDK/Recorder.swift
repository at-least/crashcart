import Foundation
import Synchronization
import VigilWire

/// One launch's items, kept on the device and sent in batches. `log` returns at once; the one serial queue writes,
/// seals and sends, in the order it was asked.
///
/// A disk failure (iOS reports "No space left on device" from the field) stops the recorder for the rest of the
/// launch and is said once through `say` (the system log): the app it runs in must not fail over its logging.
///
/// `kept` is the settings kept on the device, read once by `Vigil.open`, which the launch samples by where
/// `Sampling.of` takes them: nil where none were kept or none could be read, and the launch asks for them. `budgets` is each operation's time budget by name from those settings, nil
/// where the launch samples by none (`Sampling.budgets`). `elapsedMs` is a monotonic clock an operation's duration is
/// read by, as the wall clock `now` can step back while one runs.
final class Recorder: Sendable {
  static let tickInterval: TimeInterval = 30
  /// The most operations running at once: a guess, measured on no app. It bounds `operations.running`, which each end
  /// writes again; the next launch sends each one never ended in a batch of its own, which `maxAttributes` attributes
  /// of `maxNameBytes` and `maxValueBytes` keep under the cap however JSON escapes them.
  static let maxRunningOperations = 100

  let installID: String
  private let launch: API.Launch
  private let budgets: [String: Int64]?
  private let tickInterval: TimeInterval
  private let now: @Sendable () -> Date
  private let elapsedMs: @Sendable () -> Int64
  private let queue = DispatchQueue(label: "vigil")
  /// Locked on `queue` alone, so no caller waits for it: a tick holds it while a batch is sent.
  private let recording: Mutex<Recording>

  init(
    dir: URL, launch: API.Launch, sender: any Sender, now: @escaping @Sendable () -> Date,
    elapsedMs: @escaping @Sendable () -> Int64, say: @escaping @Sendable (String) -> Void,
    kept: KeptSettings?, budgets: [String: Int64]?,
    cap: Int = batchLimitBytes, tickInterval: TimeInterval = Recorder.tickInterval
  ) {
    installID = launch.installID
    self.launch = launch
    self.budgets = budgets
    self.tickInterval = tickInterval
    self.now = now
    self.elapsedMs = elapsedMs
    recording = Mutex(
      Recording(
        dir: dir, items: LogQueue(dir: dir, cap: cap), launch: launch, sender: sender, now: now,
        say: say, budgets: budgets,
        settingsDue: kept?.due(version: launch.version, build: launch.build, now: now()) ?? true))
  }

  /// Opens the queue and, for a sampled launch, seals its first batch, `launchStart` true, whatever else the launch
  /// does (vigil counts a session by it), and ticks at once: an app that dies before the first timer tick still sends,
  /// and a queue that launches dying young left past the cap is trimmed. A launch outside the sample counts no session.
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
        let (unreadable, tooLarge) = try $0.items.open(launch: $0.launch)
        $0.opened = true
        try $0.sayTooLarge(tooLarge)
        if $0.launch.sampled {
          try $0.items.sealStart()
        }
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

  /// Appends the line, in the operation begun last and not yet ended. With a `site` (the app's lines; the SDK's own
  /// have none, nil), a line at or above the launch's threshold is also a logged error: the launch's first at that
  /// site is written as a report of its own, held until the next tick, which sends it with the times the site came
  /// meanwhile, so a loop that logs one error a hundred times sends one report with its count. The site sends no more
  /// in the launch.
  func log(
    _ severity: Vigil.Severity, _ message: String, attributes: [String: String] = [:],
    site: API.SwiftSite?
  ) {
    let at = now()
    let attributes = VigilSDK.attributes(of: attributes)
    queue.async {
      self.run {
        try $0.append(severity, message, at: at, attributes: attributes, inside: $0.running.last)
        guard let site, severity.wire.rank >= $0.launch.threshold.rank else { return }
        if let index = $0.held.firstIndex(where: { $0.problem == .site(site) }) {
          $0.held[index].count += 1
          return
        }
        guard $0.reportedSites.insert(site).inserted else { return }
        // the times the site comes until the tick are counted into it there
        let logged = API.LoggedError(
          at: at, severity: severity.wire, message: message, count: 1, site: .swift(site))
        if let file = try $0.items.hold(.loggedError(logged)) {
          $0.held.append(Held(problem: .site(site), file: file, count: 1))
        } else {
          try $0.append(
            .warn,
            "vigil.queue status=too_large "
              + "dropped_logged_error_message_bytes=\(message.utf8.count)", at: $0.now())
        }
      }
    }
  }

  /// Begins the operation `name` (`Vigil.operation`): its ids now, its record on the recorder's queue, which keeps it
  /// in `operations.running` until it ends. One named "" is not recorded, said in a line, as vigil refuses it; nor one
  /// begun while `maxRunningOperations` run, as an app that never ends one would grow what is kept of them past any
  /// bound.
  func begin(_ name: String, attributes: [String: String]) -> Vigil.Operation {
    let start = now()
    let startElapsedMs = elapsedMs()
    let ids = SpanIDs.random()
    let begun = Begun(
      name: cutBytes(name, to: maxNameBytes), traceID: ids.traceID, spanID: ids.spanID,
      startMs: milliseconds(start), attributes: VigilSDK.attributes(of: attributes))
    queue.async {
      self.run {
        if begun.name.isEmpty {
          try $0.append(.warn, "vigil.operation status=refused reason=empty_name", at: start)
        } else if $0.running.count >= Self.maxRunningOperations {
          try $0.append(
            .warn,
            "vigil.operation status=refused reason=too_many_running running=\($0.running.count)",
            at: start)
        } else {
          $0.running.append(begun)
          try $0.items.begin(begun)
        }
      }
    }
    return Vigil.Operation(
      traceparent: ids.traceparent(sampled: launch.sampled),
      // a launch sampled by no settings has no budgets, and its rate is no rate vigil set
      tracestate: budgets.map { _ in tracestate(rate: launch.rate) }
    ) { outcome in
      let durationMs = self.elapsedMs() - startElapsedMs
      self.queue.async { self.run { try $0.ended(begun, outcome, durationMs: durationMs) } }
    }
  }

  /// Queues each MetricKit diagnostic payload, as Apple wrote it, as a batch of its own (a hang's call stack tree
  /// alone runs to megabytes, and `trim` drops whole batches), with its context outside the sample, and ticks: a crash
  /// is sent without waiting for the timer.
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

/// A problem written but held until the tick, by its site or its operation's name, with the times it came since.
private struct Held {
  enum Problem: Equatable {
    case site(API.SwiftSite)
    case operation(String)
  }

  let problem: Problem
  let file: URL
  var count: Int
}

/// What the recorder's queue writes, seals and sends, and how its sending goes.
private struct Recording {
  private static let maxBackoff: TimeInterval = 30 * 60
  private static let backoffSteps = 6

  let dir: URL
  let items: LogQueue
  let launch: API.Launch
  let sender: any Sender
  let now: @Sendable () -> Date
  let say: @Sendable (String) -> Void
  let budgets: [String: Int64]?
  /// Whether the launch asks vigil for its settings before it sends.
  var settingsDue: Bool
  /// Held, as a timer no one holds is cancelled.
  var timer: (any DispatchSourceTimer)?
  /// Whether the queue opened: from then on `operations.running` holds this launch's operations alone.
  var opened = false
  var failures = 0
  var nextSendAt = Date.distantPast
  var stopped = false
  /// The sites the launch reported a logged error of.
  var reportedSites: Set<API.SwiftSite> = []
  /// The names a launch outside the sample sent an operation's problem of.
  var reportedOperations: Set<String> = []
  /// The reasons vigil refused a batch for, said once a launch each: a launch whose every batch vigil refuses (one
  /// naming no release) would send its refusal's line, refused in turn, at every tick.
  var refusalsSaid: Set<String> = []
  /// The problems written but held, oldest first: the next tick makes them batches.
  var held: [Held] = []
  /// The operations begun and not yet ended, oldest first: a line takes the last one's trace and span.
  var running: [Begun] = []

  init(
    dir: URL, items: LogQueue, launch: API.Launch, sender: any Sender,
    now: @escaping @Sendable () -> Date, say: @escaping @Sendable (String) -> Void,
    budgets: [String: Int64]?, settingsDue: Bool
  ) {
    self.dir = dir
    self.items = items
    self.launch = launch
    self.sender = sender
    self.now = now
    self.say = say
    self.budgets = budgets
    self.settingsDue = settingsDue
  }

  /// Does the work unless a failure stopped the launch's recording, which the work's own failure does.
  mutating func run(_ work: (inout Recording) throws -> Void) {
    guard !stopped else { return }
    do {
      try work(&self)
    } catch {
      stopped = true
      say("vigil stopped recording: \(error)")
      // the operations this launch began will end unrecorded: left on disk, the next launch would send those the app
      // ended as not ended; a disk that refuses this too leaves them. Before the queue opened, the file is the launch
      // before's, which the next launch records
      if opened {
        try? items.forgetRunning()
      }
      // nothing runs after a stop: left, the timer would wake the queue every tick for the life of the process, and
      // its handler keep the recorder
      timer?.cancel()
      timer = nil
    }
  }

  mutating func append(
    _ severity: Vigil.Severity, _ message: String, at: Date, attributes: [API.Attribute] = [],
    inside: Begun? = nil
  ) throws {
    let tooLarge = try items.append(
      API.LogLine(
        at: at, severity: severity.wire, message: message, attributes: attributes,
        traceID: inside?.traceID, spanID: inside?.spanID))
    try sayTooLarge(tooLarge)
  }

  mutating func sayTooLarge(_ records: Int) throws {
    if records > 0 {
      try append(.warn, "vigil.queue status=too_large dropped_lines=\(records)", at: now())
    }
  }

  /// Records `begun`'s end: a sampled launch's every operation goes with its lines; one outside the sample sends its
  /// problems alone, the first of each name a launch, held until the tick with the times its name was a problem
  /// meanwhile, as a logged error is.
  mutating func ended(_ begun: Begun, _ outcome: Vigil.Outcome, durationMs: Int64) throws {
    // one refused never ran, and a second end finds it gone
    guard let index = running.firstIndex(where: { $0.spanID == begun.spanID }) else { return }
    running.remove(at: index)
    let record = begun.record(outcome, durationMs: durationMs, count: 1)
    if launch.sampled {
      // the record first: a kill between the two leaves it ended and still running, and vigil keeps the first of one
      // span it is sent, the ended one sealed before
      let tooLarge = try items.append(record)
      try items.ended(stillRunning: running)
      try sayTooLarge(tooLarge)
      return
    }
    try items.ended(stillRunning: running)
    guard isProblem(record, budgets: budgets) else { return }
    if let index = held.firstIndex(where: { $0.problem == .operation(record.name) }) {
      held[index].count += 1
      return
    }
    guard reportedOperations.insert(record.name).inserted else { return }
    if let file = try items.hold(.operation(record)) {
      held.append(Held(problem: .operation(record.name), file: file, count: 1))
    } else {
      try append(.warn, "vigil.queue status=too_large dropped_operations=1", at: now())
    }
  }

  mutating func tick() throws {
    // each held problem a batch, with the times its site or name came in the launch so far
    for problem in held {
      try items.release(problem.file, count: problem.count)
    }
    held = []
    if items.pendingRecords > 0 {
      try sayTooLarge(try items.seal())
    }
    let dropped = try items.trim()
    if !dropped.isEmpty {
      try append(
        .warn,
        "vigil.queue status=full dropped_lines=\(dropped.lines) dropped_payloads=\(dropped.payloads) "
          + "dropped_starts=\(dropped.starts)", at: now())
    }
    try send()
  }

  /// Asks for the settings where the launch is due to, then sends the batches queued, oldest first, unless a
  /// failure's backoff waits. An answer's settings are kept for the next launch when the batch answered is of the
  /// running launch's release: kept under an older release (a batch a launch before left), they would have the next
  /// launch ask again. A batch vigil refuses is said once a launch for each reason.
  private mutating func send() throws {
    guard now() >= nextSendAt else { return }
    if settingsDue {
      switch sender.ask(
        API.GetSettings.Input(
          installID: launch.installID, version: launch.version, build: launch.build,
          environment: launch.environment, platform: launch.platform))
      {
      case .stored(let settings):
        try keep(settings)
        settingsDue = false
      case .refused(let reason):
        // asked again at the next launch: this one's batches still go
        settingsDue = false
        try append(.warn, "vigil.settings status=refused reason=\(reason)", at: now())
      case .later(let reason):
        later(reason)
        return
      }
    }
    for file in try items.batches() {
      // a file that holds no batch this SDK reads is deleted as vigil would refuse it, said each time: it is no batch
      // of this launch, so its line is never refused in turn
      guard let batch = try items.read(file) else {
        try FileManager.default.removeItem(at: file)
        try append(
          .warn, "vigil.send status=refused reason=the file holds no batch this SDK reads",
          at: now())
        continue
      }
      switch sender.send(batch) {
      case .stored(let settings):
        try FileManager.default.removeItem(at: file)
        if batch.launch.version == launch.version && batch.launch.build == launch.build {
          try keep(settings)
        }
      case .refused(let reason):
        try FileManager.default.removeItem(at: file)
        if refusalsSaid.insert(reason).inserted {
          try append(.warn, "vigil.send status=refused reason=\(reason)", at: now())
        }
      case .later(let reason):
        later(reason)
        return
      }
    }
    failures = 0
  }

  /// vigil could not be reached: said once a streak, and sent again after a backoff.
  private mutating func later(_ reason: String) {
    if failures == 0 {
      say("vigil could not send, will retry: \(reason)")
    }
    failures += 1
    let backoff = Recorder.tickInterval * Double(1 << min(failures - 1, Self.backoffSteps))
    nextSendAt = now().addingTimeInterval(min(Self.maxBackoff, backoff))
  }

  /// Keeps `settings` for the next launch, answered now to the running launch's release.
  private func keep(_ settings: API.Settings) throws {
    try KeptSettings.write(
      KeptSettings(
        settings: settings, answeredAtMs: milliseconds(now()), version: launch.version,
        build: launch.build), in: dir)
  }
}
