public import Foundation
import MachO
import MetricKit
import Synchronization
import VigilWire
import os

/// vigil's SDK.
///
/// An app calls `start` once, first thing at launch, then `log`, and `operation` for each piece of its work it wants
/// timed and traced.
///
/// vigil's SDK names the install itself (a random UUID kept until the app
/// is deleted, never an account, left out of backups so a restored phone is a
/// new install), and reads the release's version and build as
/// `CFBundleShortVersionString` and `CFBundleVersion`, which is what the app's
/// release step registers. The environment is `debug` in a build that compiles
/// this package with `DEBUG` set, else `production`: an app from TestFlight and
/// one from the App Store are both `production`, as they run the same binary.
///
/// Xcode sets `DEBUG` in a package by the name of the app's build
/// configuration, not by the app's own settings: with Xcode 27.2 an app built
/// in `Debug`, `Debug QA`, `Debug Store` or `Development` reports `debug`,
/// and one built in `Release`, `Beta`, `Staging` or `Release Local` reports
/// `production`, whatever the configuration was made from. Only these
/// eight names were tried. So name a configuration for development `Debug`,
/// `Development`, or `Debug` and a word more, or its launches may count as
/// production's; and keep both words out of the name of one that ships, or
/// its launches may count nothing.
///
/// vigil samples by install: an install in the sample sends its launch, its
/// lines and its operations; any other sends its problems alone (a MetricKit
/// payload, a logged error, an operation that failed or ran past its
/// budget), each with the last lines the device kept before it. The rate and
/// the threshold are the service's settings, which vigil answers and the next
/// launch samples by; until an install has them it sends its problems alone.
///
/// A disk that cannot be written does not fail the app: it stops recording
/// for the launch and says so in one line of the system log. A `log` or an
/// `operation` before `start` does not either: it is dropped, said once. A second
/// `start`, `installID` before `start`, an Info.plist without a version
/// or a build, and an executable linked without an LC_UUID end the app.
///
/// Only the app records: in an app extension (a `.appex` bundle) `start`
/// records nothing and says so in one line of the system log, and `log` and
/// `operation` drop what they are given, said once. An extension's container is not the app's, so
/// it would be another install's queue counting its own sessions.
public enum Vigil: Sendable {
  /// A line's severity.
  public enum Severity: String, Sendable {
    case info, warn, error, fatal

    /// The API's word for it: a switch with no default, so a case it misses, or a constant the schema dropped, does
    /// not compile.
    var wire: API.LogSeverity {
      switch self {
      case .info: .info
      case .warn: .warn
      case .error: .error
      case .fatal: .fatal
      }
    }
  }

  /// What `start` began: nil before it.
  enum Started {
    case recording(Recorder)
    /// `start` in an app extension: the id `installID` gives for the launch, kept nowhere.
    case appExtension(installID: String)
  }

  private static let started = Mutex<Started?>(nil)

  /// Starts recording this launch: url is the vigil server
  /// (`https://vigil.example.com`), key the project's ingest key.
  public static func start(url: URL, key: String) {
    guard records(bundle: Bundle.main.bundleURL) else {
      begin(in: started) { .appExtension(installID: UUID().uuidString.lowercased()) }
      systemLog(
        "vigil records nothing in the app extension \(Bundle.main.bundleURL.lastPathComponent): the app records"
      )
      return
    }
    let osVersion = ProcessInfo.processInfo.operatingSystemVersion
    guard let executableUUID = executable()?.uuid else {
      preconditionFailure(
        "the app's executable has no LC_UUID, which its dSYM is found by: link it without -no_uuid")
    }
    let binaries = appBinaries(
      executable: Bundle.main.executableURL, frameworks: Bundle.main.privateFrameworksURL)
    let version = info("CFBundleShortVersionString")
    let build = info("CFBundleVersion")
    begin(in: started) {
      let opened = open(
        dir: URL.applicationSupportDirectory.appendingPathComponent("vigil"),
        launch: { installID, sampling in
          API.Launch(
            installID: installID, version: version, build: build,
            environment: environment,
            osVersion:
              "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)",
            deviceModel: deviceModel(),
            platform: .ios(
              API.IOSBuild(
                executableUUID: executableUUID.uuidString.lowercased(), appBinaries: binaries)),
            sampled: sampling.sampled, rate: sampling.rate, threshold: sampling.threshold)
        },
        sender: HTTPSender(url: url, key: key, session: URLSession(configuration: .ephemeral)),
        now: { Date() },
        // since boot, sleep included: an operation the user waited on through it took that long
        elapsedMs: { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }, say: systemLog
      )
      let subscriber = MetricKitSubscriber(recorder: opened)
      MXMetricManager.shared.add(subscriber)
      metricKit.withLock { $0 = subscriber }
      return .recording(opened)
    }
  }

  // .public: os.Logger writes an interpolated String as <private> outside a debugger
  private static let systemLog: @Sendable (String) -> Void = {
    Logger(subsystem: "vigil", category: "sdk").error("\($0, privacy: .public)")
  }

  /// Whether a process of the bundle at bundle records: an app does, an app extension does not.
  static func records(bundle: URL) -> Bool {
    bundle.pathExtension != "appex"
  }

  /// Held for the app's life: the subscriber is what MetricKit calls.
  private static let metricKit = Mutex<MetricKitSubscriber?>(nil)

  /// The disk work of `start`, apart from it so that a test runs it without an app's bundle: `launch` makes the
  /// launch for the install's id and its sampling by the kept settings, both read here.
  static func open(
    dir: URL, launch: (String, Sampling) -> API.Launch, sender: any Sender,
    now: @escaping @Sendable () -> Date, elapsedMs: @escaping @Sendable () -> Int64,
    say: @escaping @Sendable (String) -> Void
  ) -> Recorder {
    var installID = UUID().uuidString.lowercased()
    var replaced = false
    var diskFailure: (any Error)?
    do {
      (installID, replaced) = try storedInstallID(in: dir)
    } catch {
      diskFailure = error
    }
    // a new id asks for its own settings: the id before it's go, a directory in their place too, so a launch after
    // one that got no answer takes none of them either; ones that cannot go are said, and this launch still takes none
    if replaced {
      do {
        try KeptSettings.forget(in: dir)
      } catch {
        say("vigil could not delete the settings of the install id before: \(error)")
      }
    }
    // no settings kept, or none read, is an install vigil has not answered yet
    let kept = diskFailure == nil && !replaced ? KeptSettings.read(in: dir) : nil
    let sampling = Sampling.of(installID: installID, kept: kept, now: now())
    let recorder = Recorder(
      dir: dir, launch: launch(installID, sampling), sender: sender, now: now, elapsedMs: elapsedMs,
      say: say,
      kept: kept, budgets: sampling.budgets)
    if let diskFailure {
      recorder.stop(diskFailure)
    } else {
      recorder.start()
      if replaced {
        recorder.log(.warn, "vigil.install status=unreadable_id action=new_install", site: nil)
      }
    }
    return recorder
  }

  /// The install's id from `install_id`, written first when absent. A file that cannot be read as a UUID is replaced
  /// by a new id, as the Android SDK does, and `replaced` says so: stopping instead would stop every later launch.
  /// Only a disk that cannot be written throws.
  private static func storedInstallID(in dir: URL) throws -> (String, replaced: Bool) {
    var dir = dir
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try dir.setResourceValues(values)
    let idFile = dir.appendingPathComponent("install_id")
    let exists = FileManager.default.fileExists(atPath: idFile.path)
    if exists, let text = try? String(contentsOf: idFile, encoding: .utf8),
      let id = UUID(uuidString: text)
    {
      return (id.uuidString.lowercased(), false)
    }
    if exists {
      try FileManager.default.removeItem(at: idFile)
    }
    let id = UUID().uuidString.lowercased()
    try Data(id.utf8).write(to: idFile, options: .atomic)
    return (id, exists)
  }

  /// What `vigil logs --install` reads this install's lines by, and
  /// each line's `install_id` in its answer; a crash's event is of the same install.
  public static var installID: String {
    switch started.withLock({ $0 }) {
    case .recording(let recorder): recorder.installID
    case .appExtension(let installID): installID
    case nil: preconditionFailure("Vigil is used before Vigil.start")
    }
  }

  /// Records a line, with `attributes` (each key cut at 128 bytes, each value at 1,024, sent ordered by key), in the
  /// operation begun last and not yet ended. A line at or above the service's threshold (`error` until vigil has
  /// answered, and as `vigil service set` changes it, from the first launch after vigil's next answer reaches the
  /// install, within a day) is also an error vigil groups by where it was logged, `fileID` and `function`, and judges
  /// as it does a crash: the first one a launch logs at a site is sent as a report of its own, at the next tick
  /// (30 s), with the times the site logged meanwhile. A logger of the app's own that calls this forwards its caller's
  /// `#fileID`, `#function` and `#line`, or every error is grouped as the logger's.
  public static func log(
    _ severity: Severity, _ message: String, attributes: [String: String] = [:],
    fileID: String = #fileID, function: String = #function, line: Int = #line
  ) {
    log(
      severity, message, attributes: attributes,
      site: API.SwiftSite(fileID: fileID, function: function, line: line), say: systemLog)
  }

  static func log(
    _ severity: Severity, _ message: String, attributes: [String: String] = [:],
    site: API.SwiftSite, say: (String) -> Void
  ) {
    guard let recorder = recording("a line logged", say: say) else { return }
    recorder.log(severity, message, attributes: attributes, site: site)
  }

  /// Begins the operation `name` (a purchase, a sign-in, a sync: the app's own words, at most 128 bytes; an
  /// attribute's key at most 128, its value 1,024, each cut past it) and answers it. The app puts its `traceparent` and
  /// `tracestate` on each request the operation makes, so the server's side is the same trace, and calls `end` once
  /// it ends. A line logged while it runs, and no later one begun, carries its trace and span. An operation the
  /// launch never ended is recorded at the next launch's start as `failed("not ended")`. While 100 others run, one
  /// more is not recorded, said in a line; a line or an operation keeps its first 32 attributes by key.
  ///
  /// Before `start`, and in an app extension, the operation is dropped, said once as a line is, and its headers name a
  /// trace no launch records.
  public static func operation(_ name: String, attributes: [String: String] = [:]) -> Operation {
    guard let recorder = recording("an operation begun", say: systemLog) else {
      return Operation.unrecorded()
    }
    return recorder.begin(name, attributes: attributes)
  }

  /// How an operation ended: `ok`, or `failed` with why, which the brief shows.
  public enum Outcome: Sendable, Equatable {
    case ok
    case failed(reason: String)
  }

  /// An operation `operation` began. `traceparent` is the W3C header, `00-<trace id>-<span id>-<flags>`, its flags
  /// `01` where the launch is sampled; `tracestate` is vigil's entry, `vigil=s:ios;r:<rate>`, so a server follows the
  /// launch's sampling, or nil where the launch samples by no settings, whose rate is no rate vigil set (a server then
  /// samples the trace by its own).
  public final class Operation: Sendable {
    public let traceparent: String
    public let tracestate: String?
    private let ended: @Sendable (Outcome) -> Void

    init(
      traceparent: String, tracestate: String?,
      ended: @escaping @Sendable (Outcome) -> Void
    ) {
      self.traceparent = traceparent
      self.tracestate = tracestate
      self.ended = ended
    }

    /// Records the operation with `outcome` and its duration; a second call records nothing, as the recorder keeps
    /// the operation until its first.
    public func end(_ outcome: Outcome = .ok) {
      ended(outcome)
    }

    /// An operation no launch records: its trace is unsampled, as nothing will send it.
    static func unrecorded() -> Operation {
      Operation(traceparent: SpanIDs.random().traceparent(sampled: false), tracestate: nil) { _ in }
    }
  }

  /// The recorder, or nil after saying once through `say` that `what` was dropped.
  private static func recording(_ what: String, say: (String) -> Void) -> Recorder? {
    let started = started.withLock({ $0 })
    if case .recording(let recorder) = started {
      return recorder
    }
    let saidBefore = droppedSaid.withLock { said in
      defer { said = true }
      return said
    }
    if !saidBefore {
      say(dropped(what, started))
    }
    return nil
  }

  /// The one line saying why `what` was dropped, when `start` began started.
  static func dropped(_ what: String, _ started: Started?) -> String {
    switch started {
    case .appExtension:
      "vigil dropped \(what) in an app extension: lines and operations are recorded in the app alone"
    case .recording, nil: "vigil dropped \(what) before Vigil.start"
    }
  }

  private static let droppedSaid = Mutex(false)

  /// Claims `slot` for what `make` begins, run only once the slot is found empty: a second `start` traps before it
  /// opens the queue or starts a second recorder on it.
  static func begin(in slot: borrowing Mutex<Started?>, _ make: () -> Started) {
    slot.withLock {
      precondition($0 == nil, "Vigil.start was called twice")
      $0 = make()
    }
  }

  private static func info(_ key: String) -> String {
    guard let value = release(key, in: Bundle.main.infoDictionary) else {
      preconditionFailure("Info.plist has no \(key), or an empty one, which vigil refuses")
    }
    return value
  }

  /// `key`'s value in the Info.plist `info`: nil where it has none, or an empty one, which vigil refuses with 400.
  static func release(_ key: String, in info: [String: Any]?) -> String? {
    guard let value = info?[key] as? String, !value.isEmpty else { return nil }
    return value
  }

  static var environment: API.Environment {
    #if DEBUG
      .debug
    #else
      .production
    #endif
  }

  /// The binaries the app's bundle holds, by the names MetricKit gives a frame's binary.
  ///
  /// The executable, and each embedded framework's binary, which is named
  /// as its `.framework` directory is. A MetricKit payload
  /// says which binary a frame is in, not whose it is; vigil takes a
  /// frame in one of these as the app's own.
  static func appBinaries(executable: URL?, frameworks: URL?) -> [String] {
    var names: [String] = []
    if let executable {
      names.append(executable.lastPathComponent)
    }
    // an app that embeds no framework has no Frameworks directory
    let embedded =
      frameworks.flatMap {
        try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
      } ?? []
    names += embedded.filter { $0.pathExtension == "framework" }.map {
      $0.deletingPathExtension().lastPathComponent
    }.sorted()
    return names
  }

  /// The process's executable, as dyld loaded it, and its LC_UUID: the id the build's dSYM is uploaded under. nil
  /// for an executable linked without one (`-no_uuid`).
  static func executable() -> (path: String, uuid: UUID)? {
    // unsafe: dyld's own image list, whose headers stay mapped for the process's life; each load command is read
    // within the header's ncmds and advanced by its own cmdsize, as dyld lays them out
    for i in 0..<_dyld_image_count() {
      guard let header = unsafe _dyld_get_image_header(i),
        unsafe header.pointee.filetype == UInt32(MH_EXECUTE),
        let name = unsafe _dyld_get_image_name(i)
      else { continue }
      var command = unsafe UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
      for _ in unsafe 0..<header.pointee.ncmds {
        let load = unsafe command.load(as: load_command.self)
        if load.cmd == UInt32(LC_UUID) {
          return unsafe (
            String(cString: name), UUID(uuid: command.load(as: uuid_command.self).uuid)
          )
        }
        unsafe command = command.advanced(by: Int(load.cmdsize))
      }
      return nil
    }
    return nil
  }

  /// The device's hw.machine, such as iPad16,10.
  private static func deviceModel() -> String {
    var system = utsname()
    // unsafe: uname fills the struct it is given, and machine is read within its own fixed size, to its first NUL
    unsafe uname(&system)
    return withUnsafeBytes(of: &system.machine) {
      unsafe String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
  }
}
