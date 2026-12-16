import ArgumentParser
import CVersion
import Foundation
import Journal
import Logging
import Tools

/// A century: any test's later day, and far from overflowing Int64 microseconds.
let maxClockOffsetSeconds: Int64 = 100 * 366 * 86_400

/// The environment, read here once: every command takes its settings from this.
let entrySettings = Settings(environment: ProcessInfo.processInfo.environment)

/// What `version`, `serve: listening` and MCP's serverInfo say: the commit the build was made from, which the
/// manifest takes from CRASHCART_VERSION, which the release build sets, and `dev` in any other build.
let version = unsafe String(cString: crashcart_version())

@main
struct Main {
  static func main() async {
    // the database holds the keys, the tokens' hashes and users' lines: what any command creates
    // (the database and its -wal, a body, their folders) is its user's and group's to read and no one else's,
    // whatever umask started it
    umask(0o027)
    let arguments = Array(CommandLine.arguments.dropFirst())
    let settings = entrySettings
    guard settings.clockOffsetSeconds != nil else {
      FileHandle.standardError.write(
        Data(
          "crashcart: CLOCK_OFFSET_SECONDS is a whole number of seconds within \(maxClockOffsetSeconds), the tests' clock lever\n"
            .utf8))
      exit(2)
    }
    guard settings.clockFrozen != nil else {
      FileHandle.standardError.write(
        Data(
          "crashcart: CLOCK_FROZEN is 1 or left out, the tests' lever that stops the clock\n".utf8))
      exit(2)
    }
    guard settings.workerOff != nil else {
      FileHandle.standardError.write(
        Data(
          "crashcart: WORKER_OFF is 1 or left out, the tests' lever that leaves reports waiting\n"
            .utf8
        ))
      exit(2)
    }
    if let path = settings.databaseFailsWhile, !path.hasPrefix("/") {
      FileHandle.standardError.write(
        Data(
          "crashcart: DATABASE_FAILS_WHILE is \(path), not an absolute path: the tests' lever, a file whose presence fails every read and write of the database\n"
            .utf8))
      exit(2)
    }
    guard let level = settings.libraryLogLevel else {
      FileHandle.standardError.write(
        Data(
          "crashcart: LOG_LEVEL is one of \(Logger.Level.allCases.map(\.rawValue).joined(separator: ", ")), or left out for notice: the least level a library's record is journaled at\n"
            .utf8))
      exit(2)
    }
    LoggingSystem.bootstrap { label in JournalLogHandler(label: label, logLevel: level) }
    if let name = arguments.first, let tool = tool(named: name) {
      exit(await runTool(tool, Array(arguments.dropFirst()), settings: settings))
    }
    do {
      var command = try Crashcart.parseAsRoot(arguments)
      if var command = command as? any AsyncParsableCommand {
        try await command.run()
      } else {
        try command.run()
      }
    } catch let refusal as Mistake {
      FileHandle.standardError.write(Data("crashcart: \(refusal.words)\n".utf8))
      exit(2)
    } catch {
      let code = Crashcart.exitCode(for: error)
      let message = Crashcart.fullMessage(for: error)
      if code == .success {
        print(message)
        exit(0)
      }
      FileHandle.standardError.write(Data("\(message)\n".utf8))
      // a usage mistake is 2, as a shell's builtins answer one; ArgumentParser's own is EX_USAGE
      exit(code == .validationFailure ? 2 : code.rawValue)
    }
  }
}

/// What the environment sets: the service's settings for serve and the admin commands, the agent's for the tools.
struct Settings: Sendable {
  var databasePath: String?
  var blobDirectory: String?
  var listenAddress: String
  var publicURL: String?
  var crashcartURL: String?
  var crashcartToken: String?
  var telegramBotToken: String?
  var telegramChatIDs: String?
  /// Telegram's Bot API: the tests' fake answers in its place.
  var telegramAPI: String
  /// systemd's notify socket, when systemd started serve.
  var notifySocket: String?
  /// The least level a library's record is journaled at: notice keeps request-by-request records out.
  /// Nil when LOG_LEVEL names no level.
  var libraryLogLevel: Logger.Level?
  /// Seconds the clock reads ahead of the machine's.
  /// Nil when CLOCK_OFFSET_SECONDS is not a whole number of seconds within `maxClockOffsetSeconds`.
  var clockOffsetSeconds: Int64?
  /// Whether every reading of the clock is its first: a test's burst falls in one second however slow the machine.
  /// Nil when CLOCK_FROZEN is neither 1 nor left out.
  var clockFrozen: Bool?
  /// Whether serve runs without its symbolication worker, so every report it stores waits for the next start.
  /// Nil when WORKER_OFF is neither 1 nor left out.
  var workerOff: Bool?
  /// A path: while a file is there, every read and write of the database fails, as a test asks of a running server.
  var databaseFailsWhile: String?

  /// The tests' levers that are set, by their names: none on the box.
  var testLevers: [String] {
    [
      (clockOffsetSeconds ?? 0) != 0 ? "CLOCK_OFFSET_SECONDS" : nil,
      clockFrozen == true ? "CLOCK_FROZEN" : nil, workerOff == true ? "WORKER_OFF" : nil,
      databaseFailsWhile != nil ? "DATABASE_FAILS_WHILE" : nil,
    ].compactMap { $0 }
  }

  // lookup: the environment, read by name
  init(environment: [String: String]) {
    func value(_ name: String) -> String? {
      environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }
    databasePath = value("DATABASE_PATH")
    blobDirectory = value("BLOB_DIR")
    listenAddress = value("LISTEN_ADDR") ?? "127.0.0.1:9003"
    publicURL = value("PUBLIC_URL")
    crashcartURL = value("CRASHCART_URL")
    crashcartToken = value("CRASHCART_TOKEN")
    telegramBotToken = value("TELEGRAM_BOT_TOKEN")
    telegramChatIDs = value("TELEGRAM_CHAT_IDS")
    telegramAPI = value("TELEGRAM_API_URL") ?? "https://api.telegram.org"
    notifySocket = value("NOTIFY_SOCKET")
    libraryLogLevel = value("LOG_LEVEL").map(Logger.Level.init(rawValue:)) ?? .notice
    clockOffsetSeconds =
      value("CLOCK_OFFSET_SECONDS").map { Int64($0) }
      ?? 0
    if let offset = clockOffsetSeconds, offset.magnitude > maxClockOffsetSeconds.magnitude {
      clockOffsetSeconds = nil
    }
    databaseFailsWhile = value("DATABASE_FAILS_WHILE")
    clockFrozen =
      switch value("CLOCK_FROZEN") {
      case nil: false
      case "1": true
      default: nil
      }
    workerOff =
      switch value("WORKER_OFF") {
      case nil: false
      case "1": true
      default: nil
      }
  }
}

/// A mistake in what a command was given, worded for the person or agent who ran them.
struct Mistake: Error {
  var words: String
}

struct Crashcart: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "crashcart",
    abstract: "crashcart verifies the deploys of iOS and Android apps.",
    discussion: """
      The agents' tools, with CRASHCART_URL and CRASHCART_TOKEN (an agent token):
      \(tools.map { "  \($0.name.rawValue)  \($0.summary)" }.joined(separator: "\n"))
      `crashcart <tool> --help` lists a tool's parameters.

      The admin commands read DATABASE_PATH, BLOB_DIR (default: blobs beside the database), LISTEN_ADDR (serve; \
      default 127.0.0.1:9003), PUBLIC_URL (what apps and CI reach crashcart at), and TELEGRAM_BOT_TOKEN and \
      TELEGRAM_CHAT_IDS (serve; the bot and the chats that tell a person of a finding no agent can act on; both left \
      out, serve runs without Telegram).
      """,
    subcommands: [
      Init.self, Serve.self, ProjectCommand.self, KeyCommand.self, TokenCommand.self,
      BinaryCommand.self,
      ToolCalls.self,
      VersionCommand.self,
    ])
}

struct VersionCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "version", abstract: "Print crashcart's version.")

  func run() {
    print("crashcart \(version)")
  }
}
