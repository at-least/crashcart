public import Foundation
import MachO
import MetricKit
import Synchronization
import VigilWire
import os

/// vigil's SDK.
///
/// An app calls `start` once, first thing at launch, then `log`.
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
/// A disk that cannot be written does not fail the app: it stops recording
/// for the launch and says so in one line of the system log. A `log` before
/// `start` does not either: it drops its line and says so once. A second
/// `start`, `installID` before `start`, an Info.plist without a version
/// or a build, and an executable linked without an LC_UUID end the app.
///
/// Only the app records: in an app extension (a `.appex` bundle) `start`
/// records nothing and says so in one line of the system log, and `log`
/// drops its lines, said once. An extension's container is not the app's, so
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
      started.withLock {
        precondition($0 == nil, "Vigil.start was called twice")
        $0 = .appExtension(installID: UUID().uuidString.lowercased())
      }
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
    let opened = open(
      dir: URL.applicationSupportDirectory.appendingPathComponent("vigil"),
      launch: {
        API.Launch(
          installID: $0, version: info("CFBundleShortVersionString"),
          build: info("CFBundleVersion"),
          environment: environment,
          osVersion:
            "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)",
          deviceModel: deviceModel(),
          platform: .ios(
            API.IOSBuild(
              executableUUID: executableUUID.uuidString.lowercased(), appBinaries: binaries)),
          // every launch is sampled at the rate 1 until the SDK keeps the settings vigil answers (stage 23's
          // sampling): a service set to a lower rate refuses these
          sampled: true, rate: 1, threshold: .error)
      },
      sender: HTTPSender(url: url, key: key, session: URLSession(configuration: .ephemeral)),
      say: systemLog
    )
    started.withLock {
      precondition($0 == nil, "Vigil.start was called twice")
      $0 = .recording(opened)
    }
    let subscriber = MetricKitSubscriber(recorder: opened)
    MXMetricManager.shared.add(subscriber)
    metricKit.withLock { $0 = subscriber }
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
  /// launch for the install's id.
  static func open(
    dir: URL, launch: (String) -> API.Launch, sender: any Sender,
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
    let recorder = Recorder(
      dir: dir, launch: launch(installID), sender: sender, now: { Date() }, say: say)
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
  /// each line's `install.id`; a crash's event is of the same install.
  public static var installID: String {
    switch started.withLock({ $0 }) {
    case .recording(let recorder): recorder.installID
    case .appExtension(let installID): installID
    case nil: preconditionFailure("Vigil is used before Vigil.start")
    }
  }

  /// Records a line. An `error` or a `fatal` is also an error vigil groups by where it was logged, `fileID` and
  /// `function`, and judges as it does a crash: the first one a launch logs at a site is sent as a report of its own.
  /// A logger of the app's own that calls this forwards its caller's `#fileID`, `#function` and `#line`, or every
  /// error is grouped as the logger's.
  public static func log(
    _ severity: Severity, _ message: String, fileID: String = #fileID,
    function: String = #function, line: Int = #line
  ) {
    log(
      severity, message, site: API.SwiftSite(fileID: fileID, function: function, line: line),
      say: systemLog)
  }

  static func log(
    _ severity: Severity, _ message: String, site: API.SwiftSite, say: (String) -> Void
  ) {
    let started = started.withLock({ $0 })
    if case .recording(let recorder) = started {
      recorder.log(severity, message, site: site)
      return
    }
    let saidBefore = droppedLineSaid.withLock { said in
      defer { said = true }
      return said
    }
    if !saidBefore {
      say(droppedLine(started))
    }
  }

  /// The one line saying why `log` dropped its lines, when `start` began started.
  static func droppedLine(_ started: Started?) -> String {
    switch started {
    case .appExtension:
      "vigil dropped a line of an app extension: lines are recorded in the app alone"
    case .recording, nil: "vigil dropped a line logged before Vigil.start"
    }
  }

  private static let droppedLineSaid = Mutex(false)

  private static func info(_ key: String) -> String {
    guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
      preconditionFailure("Info.plist has no \(key)")
    }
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
