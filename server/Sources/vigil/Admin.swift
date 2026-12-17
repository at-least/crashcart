public import ArgumentParser
import Blobs
import Domain
import Foundation
import HTTP
import Journal
import Service
import Store
import Tools

extension Settings {
  /// The service the admin commands and serve work on: the database and the blob directory `init` made, the database
  /// opened and the blob directory seen to take a file, so a path the service cannot use is refused here, by its
  /// setting's name, and not at the first batch. A path where nothing is is refused, never made, so a path written
  /// wrong never starts an empty database.
  func service() async throws -> Service {
    let path = try requireDatabasePath()
    let files = FileManager.default
    var isFolder: ObjCBool = false
    guard unsafe files.fileExists(atPath: path, isDirectory: &isFolder) else {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), where no database is: `vigil init` makes one, at install or to start a "
          + "new database; no other command makes one, so a path written wrong is not taken for an empty database"
      )
    }
    try refuseFolder(at: path, isFolder.boolValue)
    guard files.isWritableFile(atPath: path) else {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), and vigil cannot write the file: chown it to the user vigil runs as"
      )
    }
    try requireWritableFolder(of: path)
    let place = blobPlace(beside: path)
    guard files.fileExists(atPath: place.root.path) else {
      throw Mistake(
        words:
          "\(place.setting), which does not exist: `vigil init` makes it with the database; no other command "
          + "makes one, so a path written wrong is not taken for an empty blob directory")
    }
    let blobs = try writableBlobs(place)
    return Service(store: try await openStore(at: path), blobs: blobs)
  }

  /// What `init` makes: the blob directory, seen to take a file, and then the database, so a refusal leaves no
  /// database behind that a second `init` would refuse.
  func install() async throws -> (database: String, blobs: URL) {
    let path = try requireDatabasePath()
    let files = FileManager.default
    var isFolder: ObjCBool = false
    if unsafe files.fileExists(atPath: path, isDirectory: &isFolder) {
      try refuseFolder(at: path, isFolder.boolValue)
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), which already holds a file: serve and the other commands take it; to start a "
          + "new database, move it away first")
    }
    let folder = URL(filePath: path).deletingLastPathComponent().path
    guard unsafe files.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), whose directory does not exist: mkdir -p \(folder), owned by the user "
          + "vigil runs as")
    }
    try requireWritableFolder(of: path)
    let place = blobPlace(beside: path)
    do {
      try files.createDirectory(at: place.root, withIntermediateDirectories: true)
    } catch {
      throw cannotWrite(place, error)
    }
    _ = try writableBlobs(place)
    do {
      try await Store.make(at: path)
    } catch {
      throw Mistake(
        words: "DATABASE_PATH is \(path), where SQLite could not make a database: \(error)")
    }
    await (try await openStore(at: path)).close()
    return (path, place.root)
  }

  private func requireDatabasePath() throws -> String {
    guard let databasePath else {
      throw Mistake(words: "DATABASE_PATH is required: the SQLite file vigil keeps its data in")
    }
    return databasePath
  }

  private func refuseFolder(at path: String, _ isFolder: Bool) throws {
    guard !isFolder else {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), a directory: name the SQLite file in it, "
          + URL(filePath: path).appending(path: "vigil.db").path)
    }
  }

  private func requireWritableFolder(of path: String) throws {
    let folder = URL(filePath: path).deletingLastPathComponent().path
    guard FileManager.default.isWritableFile(atPath: folder) else {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), and vigil cannot write the directory \(folder), where SQLite keeps the "
          + "file's -wal and -shm beside it: chown the directory to the user vigil runs as")
    }
  }

  /// The blob directory, and how its setting is named in a refusal: BLOB_DIR, or blobs/ beside the database.
  private func blobPlace(beside path: String) -> (root: URL, setting: String) {
    if let blobDirectory {
      return (URL(filePath: blobDirectory), "BLOB_DIR is \(blobDirectory)")
    }
    let root = URL(filePath: path).deletingLastPathComponent().appending(path: "blobs")
    return (root, "BLOB_DIR is left out, so blobs beside the database, \(root.path)")
  }

  private func writableBlobs(_ place: (root: URL, setting: String)) throws -> Blobs {
    let blobs = Blobs(root: place.root)
    do {
      try blobs.checkWritable()
    } catch {
      throw cannotWrite(place, error)
    }
    return blobs
  }

  private func cannotWrite(_ place: (root: URL, setting: String), _ error: any Error) -> Mistake {
    Mistake(
      words:
        "\(place.setting), which vigil cannot write (\(error.localizedDescription)): give a "
        + "directory the user vigil runs as owns; under systemd it is inside the StateDirectory or named "
        + "by ReadWritePaths= in vigil.service")
  }

  /// Opens the database at `path`, and keeps it from others' reading.
  private func openStore(at path: String) async throws -> Store {
    let files = FileManager.default
    do {
      let store = try await Store(path: path, failingWhileFileAt: databaseFailsWhile)
      // a file made before the umask was set, or copied in, may be readable by all
      for file in [path, path + "-wal", path + "-shm"] where files.fileExists(atPath: file) {
        guard unsafe chmod(file, 0o640) == 0 else {
          await store.close()
          throw Mistake(
            words:
              "DATABASE_PATH is \(path), and \(file) is another user's file, which vigil cannot keep from "
              + "others' reading: chown it to the user vigil runs as")
        }
      }
      return store
    } catch let mistake as Mistake {
      throw mistake
    } catch StoreError.notADatabase {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), not a database vigil made: move it away to start on an empty one, or "
          + "name vigil's own file")
    } catch StoreError.otherSchema(let version) {
      throw Mistake(
        words:
          "DATABASE_PATH is \(path), a database of schema \(version), and this vigil reads schema "
          + "\(schemaVersion) alone: run the vigil that made it, or put back the copy taken before the upgrade"
      )
    } catch {
      throw Mistake(words: "DATABASE_PATH is \(path), which SQLite could not open: \(error)")
    }
  }

  /// LISTEN_ADDR's host and port, split at the last colon: an IPv6 host holds colons, inside brackets.
  func listenHostAndPort() throws -> (host: String, port: Int) {
    guard let colon = listenAddress.lastIndex(of: ":"),
      let port = Int(listenAddress[listenAddress.index(after: colon)...]),
      colon > listenAddress.startIndex
    else {
      throw Mistake(words: "LISTEN_ADDR is \(listenAddress), not <host>:<port> (127.0.0.1:9003)")
    }
    guard (0...65_535).contains(port) else {
      throw Mistake(
        words: "LISTEN_ADDR is \(listenAddress): a port is 0 to 65535, and 0 takes a free one")
    }
    var host = listenAddress[..<colon]
    if host.hasPrefix("["), host.hasSuffix("]") {
      host = host.dropFirst().dropLast()
    }
    return (String(host), port)
  }

  func requirePublicURL() throws -> String {
    guard let publicURL else {
      throw Mistake(words: "PUBLIC_URL is required: the address apps and CI reach vigil at")
    }
    guard let url = URL(string: publicURL), url.scheme == "https" || url.scheme == "http",
      url.host?.isEmpty == false
    else {
      throw Mistake(
        words:
          "PUBLIC_URL is \(publicURL), not an http or https URL with a host: the address apps and CI reach "
          + "vigil at (https://vigil.example.com)")
    }
    return publicURL.hasSuffix("/") ? String(publicURL.dropLast()) : publicURL
  }
}

/// The clock, read at the entry point: the machine's, or the instant a test's `CLOCK_FILE` holds.
func now() -> Timestamp {
  guard let path = entrySettings.clockFile else {
    return Timestamp(rawValue: Int64(Date().timeIntervalSince1970 * 1_000_000))
  }
  do {
    return try instant(inClockFile: path)
  } catch {
    preconditionFailure("read at the start, and no more: \(error)")
  }
}

/// The instant a test wrote to its clock file.
func instant(inClockFile path: String) throws -> Timestamp {
  let text: String
  do {
    text = try String(contentsOfFile: path, encoding: .utf8)
  } catch {
    throw Mistake(words: "CLOCK_FILE is \(path), which cannot be read (\(error)): \(clockFileFix)")
  }
  guard let instant = Int64(text) else {
    throw Mistake(
      words: "CLOCK_FILE is \(path), which holds \(text.debugDescription): \(clockFileFix)")
  }
  return Timestamp(rawValue: instant)
}

private let clockFileFix =
  "write the microseconds since the epoch the clock is to stand at there, or leave CLOCK_FILE, the tests' lever, out"

/// An admin refusal in the command's words.
func words(_ refusal: AdminRefusal) -> Mistake {
  switch refusal {
  case .projectExists(let slug):
    Mistake(
      words: "a project is named \(slug) already: vigil key create \(slug) adds a key to it")
  case .noProject(let slug):
    Mistake(words: "no project is named \(slug): vigil project create \(slug) creates it")
  case .noKey(let key):
    Mistake(
      words: "no project has the key \(key): vigil key list <project> names a project's keys")
  case .tokenExists(let name):
    Mistake(
      words:
        "a token is named \(name) already: vigil token revoke \(name), then create it again")
  case .noToken(let name):
    Mistake(words: "no token is named \(name): vigil token list names them")
  case .notAName(let given):
    Mistake(
      words:
        "\(withoutActingCharacters(given)) is no name for a project or a token: a name is lower-case "
        + "letters, digits and hyphens, a letter first, \(maxNameLength) characters at most (shop-ios)"
    )
  case .notABinaryName(let given):
    Mistake(
      words:
        "\(withoutActingCharacters(given)) is no binary's name: give the file name a setup gap shows "
        + "(libvendor.so, VendorKit): letters, digits and . _ + - without a path, \(maxBinaryNameBytes) bytes "
        + "at most")
  case .binaryDeclared(let project, let name):
    Mistake(
      words:
        "\(name) is declared symbol-less in \(project) already: vigil binary list \(project) "
        + "shows it with its reason")
  case .binaryNotDeclared(let project, let name):
    Mistake(
      words:
        "\(name) is not declared symbol-less in \(project): vigil binary list \(project) names "
        + "those that are")
  case .noService(let project, let name):
    Mistake(
      words:
        "\(project) has no service named \(name): a service is made by its first record or registration, "
        + "and vigil service list \(project) names those it has")
  case .nothingToSet(let project, let service):
    Mistake(
      words:
        "nothing to set: give --rate <fraction>, --threshold <severity> or --budget <operation>=<ms>, as in "
        + "vigil service set \(project) \(service) --rate 0.1")
  case .storage(let error):
    Mistake(words: "the database or the blob directory failed: \(error)")
  }
}

/// Runs `body` on the service the settings name, and closes it however `body` ends.
func withService<T>(_ settings: Settings, _ body: (Service) async throws -> T) async throws -> T {
  let service = try await settings.service()
  do {
    let answer = try await body(service)
    await service.close()
    return answer
  } catch {
    await service.close()
    throw error
  }
}

/// Runs an admin call on the service the settings name, its refusal worded.
func admin<T>(_ call: (Service) async throws(AdminRefusal) -> T) async throws -> T {
  try await withService(entrySettings) { service in
    do throws(AdminRefusal) {
      return try await call(service)
    } catch {
      throw words(error)
    }
  }
}

struct Init: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract:
      "Make the database at DATABASE_PATH and the blob directory, at install or to start a new database: no other "
      + "command makes them.")

  func run() async throws {
    let made = try await entrySettings.install()
    print(
      "made the database \(made.database) and the blob directory \(made.blobs.path): serve and the other commands "
        + "take them from now")
  }
}

struct Serve: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Serve the API on LISTEN_ADDR until SIGTERM.")

  func run() async throws {
    // a journal whose reader has gone answers a write with EPIPE, which `journal` drops, not with a signal that ends
    // serve
    signal(SIGPIPE, SIG_IGN)
    let settings = entrySettings
    try await withService(settings) { service in try await serve(service, settings: settings) }
  }

  private func serve(_ service: Service, settings: Settings) async throws {
    let interrupted = try service.deleteInterruptedUploads()
    if interrupted > 0 {
      journal(InterruptedUploadsDeleted(files: interrupted))
    }
    let (host, port) = try settings.listenHostAndPort()
    if !settings.testLevers.isEmpty {
      journal(TestLeversSet(levers: settings.testLevers))
    }
    let notifier = settings.notifySocket.map(SystemdNotifier.init)
    let (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    try await withThrowingTaskGroup { group in
      group.addTask {
        try await HTTP.serve(
          service, host: host, port: port, version: version, clock: now,
          reportsStored: { wake.yield() },
          listening: {
            if notifier?.send("READY=1") == false {
              journal(NotifyFailed(state: "READY=1"))
            }
          })
      }
      if settings.workerOff != true {
        group.addTask {
          for await _ in wakes {
            await drain(service)
          }
        }
      }
      group.addTask {
        try await runPasses(service, notifier: notifier, wake: wake)
      }
      do {
        try await group.next()
      } catch let failure as ListenFailure {
        throw words(failure, listenAddress: settings.listenAddress)
      }
      group.cancelAll()
    }
  }
}

func words(_ failure: ListenFailure, listenAddress: String) -> Mistake {
  switch failure {
  case .addressInUse:
    Mistake(
      words:
        "LISTEN_ADDR is \(listenAddress), where another process already listens: `ss -ltnp` names it; stop it "
        + "or give another port")
  case .noSuchAddress(let cause):
    Mistake(
      words:
        "LISTEN_ADDR is \(listenAddress), whose host names no address of this machine (\(cause)): give "
        + "127.0.0.1, or an address `ip addr` lists")
  case .other(let cause):
    Mistake(words: "LISTEN_ADDR is \(listenAddress), and listening there failed: \(cause)")
  }
}

/// Each second, in this order: the daily pass at start and every 24 hours, the verifications due, and the worker woken for a failed read come due; then the watchdog is fed. What is due is read from the domain rows,
/// so a start's pass is the ordinary one and nothing is recovered separately.
func runPasses(
  _ service: Service, notifier: SystemdNotifier?,
  wake: AsyncStream<Void>.Continuation
) async throws {
  var nextDaily = now()
  var isCaughtUp = false
  var declared: [DeclaredBinary]?
  var settings: [ProjectServiceSettings]?
  while !Task.isCancelled {
    if now() >= nextDaily {
      // a pass the database or the disk stopped is run again within the hour, not a day on
      let isDone = await watched(.daily, { await daily(service) })
      nextDaily = now().adding(isDone ? 86_400_000_000 : 3_600_000_000)
    }
    await watched(.verify, { await verify(service) })
    declared = await journalDeclarations(service, since: declared)
    settings = await journalSettings(service, since: settings)
    wake.yield()
    if notifier?.send("WATCHDOG=1") == false {
      journal(NotifyFailed(state: "WATCHDOG=1"))
    }
    if !isCaughtUp {
      journal(CaughtUp())
      isCaughtUp = true
    }
    try await Task.sleep(for: .seconds(1))
  }
}

/// Journals each symbol-less binary declared or undeclared since `known`, the declarations of the tick before (nil
/// at start, when those standing are no news), and answers those standing now: an admin command is another process,
/// whose output no journal keeps, so serve says what it sees changed. A database that fails is the other passes' to
/// say, and the next tick compares again.
func journalDeclarations(_ service: Service, since known: [DeclaredBinary]?) async
  -> [DeclaredBinary]?
{
  let now: [DeclaredBinary]
  do {
    now = try await service.symbollessBinaries()
  } catch {
    return known
  }
  guard let known else { return now }
  for binary in now where !known.contains(binary) {
    journal(
      BinaryDeclaration(
        msg: "binary: declared", project: binary.project, binary: binary.name,
        reason: binary.reason))
  }
  for binary in known where !now.contains(binary) {
    journal(
      BinaryDeclaration(
        msg: "binary: undeclared", project: binary.project, binary: binary.name, reason: nil))
  }
  return now
}

/// Journals each service whose settings changed since `known`, those of the tick before (nil at start), with the old
/// and the new, and answers those standing now: `service set` is another process, whose output no journal keeps.
func journalSettings(_ service: Service, since known: [ProjectServiceSettings]?) async
  -> [ProjectServiceSettings]?
{
  let now: [ProjectServiceSettings]
  do {
    now = try await service.serviceSettings()
  } catch {
    return known
  }
  guard let known else { return now }
  for set in now {
    // a service made since the tick before was made with the initial settings, and may be set already
    let before =
      known.first { $0.project == set.project && $0.service == set.service }?.settings ?? .initial
    guard before != set.settings else { continue }
    journal(
      SettingsSet(project: set.project, service: set.service, old: before, new: set.settings))
  }
  return now
}

/// `service set` changed a service's settings.
struct SettingsSet: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "service: set"
  var project: String
  var service: String
  var old: ServiceSettings
  var new: ServiceSettings
}

/// A project's binary was declared symbol-less, or the declaration taken back.
struct BinaryDeclaration: JournalEvent {
  var level: JournalLevel { .info }
  var msg: String
  var project: String
  var binary: String
  var reason: String?

  enum CodingKeys: String, CodingKey {
    case msg, project, binary, reason
  }
}

/// How long a pass of the tick runs before the journal names it: the sweep of a month at once took 19 s.
let passRunsLongAfter: Duration = .seconds(30)

/// Runs one pass of the tick, journaled by name when it runs long, so the line before systemd's `Watchdog timeout`
/// says which pass did not return.
func watched<T>(_ pass: TickPass, _ run: () async -> T) async -> T {
  let startedAt = now()
  return await saying(
    after: passRunsLongAfter,
    { journal(PassRunningLong(pass: pass, startedAtMs: startedAt.milliseconds)) }, while: run)
}

enum TickPass: String, Encodable {
  case daily, verify
}

struct PassRunningLong: JournalEvent {
  var level: JournalLevel { .warning }
  var msg = "serve: pass running long"
  var pass: TickPass
  var startedAtMs: Int64

  enum CodingKeys: String, CodingKey {
    case msg, pass
    case startedAtMs = "started_at_ms"
  }
}

/// Symbol file uploads a kill ended midway left temporary files, which this start deleted.
struct InterruptedUploadsDeleted: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "serve: interrupted uploads deleted"
  var files: Int
}

/// The start's passes ran: what a test waits for before it reads what they decided.
struct CaughtUp: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "serve: caught up"
}

/// A setting only a test gives changes what this server does: on the box it is a mistake in vigil.env.
struct TestLeversSet: JournalEvent {
  var level: JournalLevel { .warning }
  var msg = "serve: test levers set"
  var levers: [String]
}

struct NotifyFailed: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "systemd: notify failed"
  var state: String
}

struct ProjectCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "project", abstract: "Create or delete a project.",
    subcommands: [Create.self, Delete.self])

  struct Create: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract:
        "Create a project with its first ingest key, and print how an app and CI send to it.")

    @Argument(help: "The project's name, as agents and URLs say it (shop-ios).")
    var slug: String

    func run() async throws {
      let settings = entrySettings
      let url = try settings.requirePublicURL()
      let (project, key) = try await admin { service throws(AdminRefusal) in
        try await service.createProject(slug: slug, now: now())
      }
      print(
        """
        created \(project.slug), ingest key \(key)

        The app starts the SDK first thing at launch:
          iOS:     Vigil.start(url: URL(string: "\(url)")!, key: "\(key)")
          Android: Vigil.start(context, "\(url)", "\(key)")

        CI's release step, with a ci token (vigil token create <name> --scope ci) as VIGIL_TOKEN:
          curl --fail-with-body -H "Authorization: Bearer $VIGIL_TOKEN" --data-binary @<symbol file> \\
            "\(url)/api/v1/symbols?project=\(project.slug)"
          git log --format=%H -n 1000 | curl --fail-with-body \\
            -H "Authorization: Bearer $VIGIL_TOKEN" --data-binary @- \\
            "\(url)/api/v1/releases?project=\(project.slug)&service=<ios|android>&version=<version>&build=<build>"
        """)
    }
  }

  struct Delete: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Delete a project with its rows, files and keys.")

    @Argument(help: "The project's name.")
    var slug: String

    func run() async throws {
      try await admin { service throws(AdminRefusal) in try await service.deleteProject(slug: slug)
      }
      print("deleted \(slug), its rows, files and keys")
    }
  }
}

struct KeyCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "key", abstract: "Create, list or revoke a project's ingest keys.",
    subcommands: [Create.self, List.self, Revoke.self])

  struct Create: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Add an ingest key to a project.")

    @Argument(help: "The project's name.")
    var project: String

    @Option(
      help: """
        app for the apps' SDKs, which every app binary holds; server for the servers' SDK, which only their \
        environments hold.
        """)
    var kind: IngestKeyKind = .app

    func run() async throws {
      let key = try await admin { service throws(AdminRefusal) in
        try await service.createKey(slug: project, kind: kind, now: now())
      }
      print("\(kind.rawValue) ingest key \(key) for \(project)")
    }
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract:
        "List a project's ingest keys, oldest first, and how an app sends with the newest of each kind."
    )

    @Argument(help: "The project's name.")
    var project: String

    func run() async throws {
      let keys = try await admin { service throws(AdminRefusal) in
        try await service.keys(slug: project)
      }
      for key in keys {
        print("\(key.key)  \(key.kind.rawValue)  created \(iso8601(key.createdAt))")
      }
      if let newest = keys.last(where: { $0.kind == .app }) {
        print("\nAn app sends with the newest app key: Vigil.start(url, key: \"\(newest.key)\")")
      } else {
        print("\(project) has no app key: vigil key create \(project) adds one")
      }
      if let newest = keys.last(where: { $0.kind == .server }) {
        print("A server's SDK sends with the newest server key: \(newest.key)")
      }
    }
  }

  struct Revoke: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Revoke an ingest key: batches sent with it are refused.")

    @Argument(help: "The key.")
    var key: String

    func run() async throws {
      try await admin { service throws(AdminRefusal) in try await service.revokeKey(key) }
      print("revoked \(key)")
    }
  }
}

struct BinaryCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "binary",
    abstract: "Declare, list or undeclare a project's symbol-less binaries.",
    discussion: """
      A symbol-less binary is one the app ships that has no symbol file and never will (a vendor's library). \
      Declared, its frames are read as a platform's are, by the binary's name and offset: its crashes make \
      groups, and no deploy waits for its file. Errors already read stay as they were read.
      """,
    subcommands: [Declare.self, List.self, Undeclare.self])

  struct Declare: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Declare that a binary of the project has no symbol file and never will.")

    @Argument(help: "The project's name.")
    var project: String

    @Argument(help: "The binary's file name, as the project's setup gap shows it (libvendor.so).")
    var name: String

    @Option(help: "Why it has no symbol file (the vendor ships it stripped).")
    var reason: String

    func run() async throws {
      guard !reason.isEmpty, reason.utf8.count <= maxVerbTextBytes else {
        throw Mistake(
          words:
            "--reason is \(reason.utf8.count) bytes: say why in 1 to \(maxVerbTextBytes) bytes")
      }
      try await admin { service throws(AdminRefusal) in
        try await service.declareSymbolless(
          binary: name, slug: project, reason: reason, now: now())
      }
      print(
        "declared \(name) symbol-less in \(project): errors read from now on take its frames by its "
          + "name and offset")
    }
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List the project's declared symbol-less binaries with their reasons.")

    @Argument(help: "The project's name.")
    var project: String

    func run() async throws {
      let binaries = try await admin { service throws(AdminRefusal) in
        try await service.symbollessBinaries(slug: project)
      }
      for binary in binaries {
        print(
          "\(binary.name)  declared \(iso8601(binary.declaredAt))  "
            + withoutActingCharacters(binary.reason))
      }
      if binaries.isEmpty {
        print("\(project) has no declared symbol-less binary")
      }
    }
  }

  struct Undeclare: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Take a declaration back: errors read from now on need the binary's symbol file.")

    @Argument(help: "The project's name.")
    var project: String

    @Argument(help: "The binary's file name.")
    var name: String

    func run() async throws {
      try await admin { service throws(AdminRefusal) in
        try await service.undeclareSymbolless(binary: name, slug: project)
      }
      print("undeclared \(name) in \(project)")
    }
  }
}

extension TokenScope: ExpressibleByArgument {}
extension ServiceKind: ExpressibleByArgument {}
extension Severity: ExpressibleByArgument {}

extension SamplingRate: ExpressibleByArgument {
  init?(argument: String) {
    guard let value = Double(argument) else { return nil }
    self.init(rawValue: value)
  }
}

extension OperationBudget: ExpressibleByArgument {
  /// `<operation>=<ms>`, split at the last `=`, as an operation's name is the app's own words.
  init?(argument: String) {
    guard let equals = argument.lastIndex(of: "="),
      let milliseconds = Int64(argument[argument.index(after: equals)...]), milliseconds > 0
    else { return nil }
    let operation = String(argument[..<equals])
    guard !operation.isEmpty else { return nil }
    self.init(operation: operation, milliseconds: milliseconds)
  }
}

struct ServiceCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "service",
    abstract: "List a project's services, or set what one is sampled and judged by.",
    discussion: """
      A service is one of the project's programs: an app's, named by its platform (ios, android), or a \
      server's. Its first record or registration makes it, sampled at 1, every install or trace.
      """,
    subcommands: [List.self, SetSettings.self])

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List the project's services with their settings, by name.")

    @Argument(help: "The project's name.")
    var project: String

    func run() async throws {
      let services = try await admin { service throws(AdminRefusal) in
        try await service.services(slug: project)
      }
      if services.isEmpty {
        print("\(project) has no service yet: its first record or registration makes one")
      }
      for service in services {
        print(
          "\(service.name)  \(service.kind.rawValue)  \(settingsWords(service.settings, at: now()))"
        )
      }
    }
  }

  struct SetSettings: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "set",
      abstract: "Set a service's sampling rate, log threshold or operations' time budgets.",
      discussion: "What each later record of the service is sampled and judged by.")

    @Argument(help: "The project's name.")
    var project: String

    @Argument(help: "The service's name, as vigil service list names it.")
    var service: String

    @Option(help: "The share of installs or traces that send what is no problem, in (0, 1].")
    var rate: SamplingRate?

    @Option(help: "The severity a line is a logged error at: info, warn, error or fatal.")
    var threshold: Severity?

    @Option(
      help: "An operation's time budget, <operation>=<ms>: one that runs longer is a problem.")
    var budget: [OperationBudget] = []

    func run() async throws {
      let change = SettingsChange(rate: rate, threshold: threshold, budgets: budget)
      let settings = try await admin { admin throws(AdminRefusal) in
        try await admin.setService(service, of: project, changing: change, now: now())
      }
      print("\(project) \(service): \(settingsWords(settings, at: now()))")
    }
  }
}

/// A service's settings as `service list` and `service set` print them at `now`: beside the rate, each rate ingest
/// still takes, and until when.
func settingsWords(_ settings: ServiceSettings, at now: Timestamp) -> String {
  var words = "rate \(settings.rate.rawValue)"
  for replaced in settings.replacedRates where replaced.isHeld(at: now) {
    words +=
      " (\(replaced.rate.rawValue) taken until \(iso8601(replaced.replacedAt.adding(rateHeldFor))))"
  }
  words += "  threshold \(settings.threshold.rawValue)"
  for budget in settings.budgets {
    words += "  budget \(budget.operation)=\(budget.milliseconds)ms"
  }
  return words
}

struct TokenCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "token", abstract: "Create, list or revoke an API token.",
    subcommands: [Create.self, List.self, Revoke.self])

  struct Create: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Create a token and print it: it is shown this once.")

    @Argument(help: "Who uses it (daily-agent, shop-ci).")
    var name: String

    @Option(help: "agent for the tools, ci for the release step.")
    var scope: TokenScope = .agent

    func run() async throws {
      let secret = try await admin { service throws(AdminRefusal) in
        try await service.createToken(
          name: TokenName(rawValue: name), scope: scope, now: now())
      }
      print(
        "token \(name) (\(scope.rawValue)): \(secret)\nIt is shown this once: vigil keeps only its hash."
      )
    }
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List the tokens by name, never their secrets.")

    func run() async throws {
      for token in try await admin({ service throws(AdminRefusal) in try await service.tokens() }) {
        print(
          "\(token.name.rawValue)  \(token.scope.rawValue)  created \(iso8601(token.createdAt))")
      }
    }
  }

  struct Revoke: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Revoke a token by its name.")

    @Argument(help: "The token's name.")
    var name: String

    func run() async throws {
      try await admin { service throws(AdminRefusal) in
        try await service.revokeToken(name: TokenName(rawValue: name))
      }
      print("revoked \(name)")
    }
  }
}

struct ToolCalls: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "tool-calls",
    abstract:
      "Print each tool's calls over the last \(keptDays) days, a tool no agent called among them."
  )

  func run() async throws {
    let counts = try await admin { service throws(AdminRefusal) in
      try await service.toolCalls(days: keptDays, now: now())
    }
    for tool in tools.map(\.name.rawValue).sorted() {
      let calls = counts.filter { $0.tool == tool }
      let total = calls.reduce(0) { $0 + $1.calls }
      let byToken = calls.map { "\($0.token) \($0.calls)" }.joined(separator: ", ")
      print("\(tool)  \(total)" + (byToken.isEmpty ? "" : "  (\(byToken))"))
    }
  }
}

func iso8601(_ time: Timestamp) -> String {
  Date(timeIntervalSince1970: Double(time.rawValue) / 1_000_000).formatted(.iso8601)
}
