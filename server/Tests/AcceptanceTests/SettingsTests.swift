import CrashcartHarness
import Foundation
import Testing

@Test func aSettingServeCannotStartOnIsRefusedNamingItAndItsFix() async throws {
  try await withServer { server in
    let folder = server.folder
    let files = FileManager.default
    let closed = folder.appending(path: "closed")
    try files.createDirectory(at: closed, withIntermediateDirectories: true)
    // a database there, so what is refused is the directory SQLite keeps its -wal and -shm in
    try files.copyItem(
      at: folder.appending(path: "crashcart.db"), to: closed.appending(path: "crashcart.db"))
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: closed.path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
    let noDatabase = folder.appending(path: "notes.txt")
    try Data(String(repeating: "these are not a database's pages\n", count: 200).utf8).write(
      to: noDatabase)
    let unmade = folder.appending(path: "unmade.db")
    try Data().write(to: unmade)
    let otherSchema = folder.appending(path: "other-schema.db")
    var database = try Data(contentsOf: folder.appending(path: "crashcart.db"))
    // the low byte of PRAGMA user_version in SQLite's file header
    database[63] = 2
    try database.write(to: otherSchema)
    let readOnly = folder.appending(path: "read-only.db")
    try files.copyItem(at: folder.appending(path: "crashcart.db"), to: readOnly)
    try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
    let port = try #require(server.url.port)
    let free = ["LISTEN_ADDR=127.0.0.1:0"]
    let cases: [(settings: [String], words: [String])] = [
      (["DATABASE_PATH="], ["DATABASE_PATH is required"]),
      (
        ["DATABASE_PATH=\(folder.path)/absent/crashcart.db"],
        [
          "DATABASE_PATH is \(folder.path)/absent/crashcart.db", "where no database is",
          "crashcart init",
        ]
      ),
      (
        ["DATABASE_PATH=\(folder.path)"],
        ["DATABASE_PATH is \(folder.path), a directory", "\(folder.path)/crashcart.db"]
      ),
      (
        ["DATABASE_PATH=\(closed.path)/crashcart.db"],
        ["DATABASE_PATH is \(closed.path)/crashcart.db", "cannot write the directory"]
      ),
      (
        ["DATABASE_PATH=\(noDatabase.path)"],
        ["DATABASE_PATH is \(noDatabase.path)", "not a database crashcart made", "move it away"]
      ),
      (
        ["DATABASE_PATH=\(unmade.path)"],
        ["DATABASE_PATH is \(unmade.path)", "not a database crashcart made", "move it away"]
      ),
      (
        ["DATABASE_PATH=\(otherSchema.path)"],
        ["DATABASE_PATH is \(otherSchema.path)", "a database of schema 2", "reads schema 1 alone"]
      ),
      (
        ["DATABASE_PATH=\(readOnly.path)"],
        ["DATABASE_PATH is \(readOnly.path)", "cannot write the file", "chown"]
      ),
      (
        ["BLOB_DIR=\(closed.path)"],
        ["BLOB_DIR is \(closed.path)", "cannot write", "ReadWritePaths="]
      ),
      (
        ["BLOB_DIR=\(folder.path)/absent-blobs"],
        ["BLOB_DIR is \(folder.path)/absent-blobs", "does not exist", "crashcart init"]
      ),
      (
        ["BLOB_DIR=\(noDatabase.path)"],
        ["BLOB_DIR is \(noDatabase.path)", "cannot write", "ReadWritePaths="]
      ),
      (["LISTEN_ADDR=127.0.0.1"], ["LISTEN_ADDR is 127.0.0.1, not <host>:<port>"]),
      (["LISTEN_ADDR=:9003"], ["LISTEN_ADDR is :9003, not <host>:<port>"]),
      (["LISTEN_ADDR=127.0.0.1:99999"], ["LISTEN_ADDR is 127.0.0.1:99999", "0 to 65535"]),
      (
        ["LISTEN_ADDR=127.0.0.1:\(port)"],
        ["LISTEN_ADDR is 127.0.0.1:\(port)", "already listens", "ss -ltnp"]
      ),
      (
        ["LISTEN_ADDR=no-such-host.invalid:0"],
        ["LISTEN_ADDR is no-such-host.invalid:0", "names no address of this machine"]
      ),
      (
        free + [
          "TELEGRAM_BOT_TOKEN=", "TELEGRAM_CHAT_IDS=", "TELEGRAM_API_URL=http://example.com",
        ],
        ["TELEGRAM_API_URL is http://example.com, not an https URL (http only to 127.0.0.1)"]
      ),
      (
        free + ["TELEGRAM_BOT_TOKEN=123:fake", "TELEGRAM_CHAT_IDS=42,x"],
        ["TELEGRAM_CHAT_IDS is 42,x, not chat ids"]
      ),
      (
        free + ["TELEGRAM_BOT_TOKEN=123:fake", "TELEGRAM_CHAT_IDS="],
        ["TELEGRAM_BOT_TOKEN is given without TELEGRAM_CHAT_IDS"]
      ),
      (
        free + ["TELEGRAM_BOT_TOKEN=", "TELEGRAM_CHAT_IDS=42"],
        ["TELEGRAM_CHAT_IDS is given without TELEGRAM_BOT_TOKEN"]
      ),
      (
        free + [
          "TELEGRAM_BOT_TOKEN=123:fake", "TELEGRAM_CHAT_IDS=42",
          "TELEGRAM_API_URL=http://example.com",
        ],
        ["TELEGRAM_API_URL is http://example.com, not an https URL (http only to 127.0.0.1)"]
      ),
      (
        free + [
          "TELEGRAM_BOT_TOKEN=123:fake", "TELEGRAM_CHAT_IDS=42",
          "TELEGRAM_API_URL=http://localhost:1",
        ],
        ["TELEGRAM_API_URL is http://localhost:1, not an https URL (http only to 127.0.0.1)"]
      ),
      (["CLOCK_OFFSET_SECONDS=soon"], ["CLOCK_OFFSET_SECONDS is a whole number of seconds"]),
      (["CLOCK_FROZEN=yes"], ["CLOCK_FROZEN is 1 or left out"]),
      (["WORKER_OFF=true"], ["WORKER_OFF is 1 or left out"]),
      (["DATABASE_FAILS_WHILE=relative"], ["DATABASE_FAILS_WHILE is relative, not an absolute"]),
      (["LOG_LEVEL=verbose"], ["LOG_LEVEL is one of trace, debug"]),
    ]
    for (settings, words) in cases {
      let run = try await server.run(["serve"], environment: settings)
      #expect(run.end == .exited(2), "\(settings): \(run.stderr)")
      for part in words {
        #expect(run.stderr.contains(part), "\(settings) lacks \(part): \(run.stderr)")
      }
      #expect(run.stderr.hasPrefix("crashcart: "), "\(settings): \(run.stderr)")
    }
    // IPv6's brackets hold the host's colons: the port is what follows the last one
    let bracketed = try await server.run(
      ["serve"],
      environment: ["LISTEN_ADDR=[::1]:\(port)", "TELEGRAM_BOT_TOKEN="])
    #expect(
      bracketed.stderr.contains("TELEGRAM_CHAT_IDS is given without TELEGRAM_BOT_TOKEN"),
      "\(bracketed.stderr)")
  }
}

@Test func projectCreateNeedsAPublicURLAppsCanReach() async throws {
  try await withServer { server in
    for (setting, words) in [
      ("PUBLIC_URL=", "PUBLIC_URL is required"),
      ("PUBLIC_URL=junk", "PUBLIC_URL is junk, not an http or https URL"),
      ("PUBLIC_URL=ftp://crashcart.example", "not an http or https URL"),
      ("PUBLIC_URL=https://", "not an http or https URL"),
    ] {
      let run = try await server.run(["project", "create", "shop"], environment: [setting])
      #expect(run.end == .exited(2), "\(setting): \(run.stderr)")
      #expect(run.stderr.contains(words), "\(setting): \(run.stderr)")
    }
    let made = try await server.run(
      ["project", "create", "shop"], environment: ["PUBLIC_URL=https://crashcart.example/"])
    #expect(made.end == .exited(0), "\(made.stderr)")
    #expect(made.stdout.contains(#""https://crashcart.example/api/v1/symbols?project=shop""#))
  }
}

/// SQLite folds the log beside the database into it when the last connection closes: a command that ended without
/// closing would leave its writes in crashcart.db-wal, out of a copy of crashcart.db alone.
@Test func aCommandThatEndsLeavesEveryWriteInTheDatabasesOwnFile() async throws {
  func besideTheDatabase(_ folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter {
      $0.hasPrefix("crashcart.db-")
    }
  }
  try await withFolder { folder in
    let other = folder.appending(path: "other")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let environment = [
      "DATABASE_PATH=\(other.path)/crashcart.db", "BLOB_DIR=\(other.path)/blobs",
    ]
    try await withServer(in: folder) { server in
      _ = try await createProject(server, "shop")
      #expect(try !besideTheDatabase(folder).isEmpty)
      for command in [["init"], ["project", "create", "shop"], ["key", "list", "shop"]] {
        let run = try await server.run(command, environment: environment)
        #expect(run.end == .exited(0), "\(run.stderr)")
        #expect(try besideTheDatabase(other) == [], "\(command)")
      }
      // a start refused after the database was opened
      let refused = try await server.run(["serve"], environment: environment + ["LISTEN_ADDR=9003"])
      #expect(refused.end == .exited(2), "\(refused.stderr)")
      #expect(refused.stderr.contains("LISTEN_ADDR is 9003"), "\(refused.stderr)")
      #expect(try besideTheDatabase(other) == [])
    }
    #expect(try besideTheDatabase(folder) == [])
  }
}

@Test func aPathWrittenWrongIsRefusedAndNeverMadeAnEmptyDatabase() async throws {
  try await withServer { server in
    let folder = server.folder
    let files = FileManager.default
    let wrong = folder.appending(path: "crashcrat.db").path
    for command in [["serve"], ["project", "create", "android"], ["token", "list"]] {
      let run = try await server.run(command, environment: ["DATABASE_PATH=\(wrong)"])
      #expect(run.end == .exited(2), "\(command): \(run.stderr)")
      #expect(
        run.stderr.contains("DATABASE_PATH is \(wrong), where no database is"),
        "\(command): \(run.stderr)")
      #expect(run.stderr.contains("crashcart init"), "\(command): \(run.stderr)")
      #expect(!files.fileExists(atPath: wrong), "\(command) made \(wrong)")
    }
    let wrongBlobs = folder.appending(path: "blbos").path
    let blobs = try await server.run(
      ["project", "create", "android"], environment: ["BLOB_DIR=\(wrongBlobs)"])
    #expect(blobs.end == .exited(2), "\(blobs.stderr)")
    #expect(
      blobs.stderr.contains("BLOB_DIR is \(wrongBlobs), which does not exist"), "\(blobs.stderr)")
    #expect(!files.fileExists(atPath: wrongBlobs), "project create made \(wrongBlobs)")

    // init makes both, refuses a database that is there, and leaves none where it refuses the blob directory
    let new = folder.appending(path: "second/crashcart.db").path
    let noFolder = try await server.run(["init"], environment: ["DATABASE_PATH=\(new)"])
    #expect(noFolder.end == .exited(2), "\(noFolder.stderr)")
    #expect(noFolder.stderr.contains("mkdir -p \(folder.path)/second"), "\(noFolder.stderr)")
    try files.createDirectory(
      at: folder.appending(path: "second"), withIntermediateDirectories: false)
    let shut = folder.appending(path: "shut")
    try files.createDirectory(at: shut, withIntermediateDirectories: false)
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shut.path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shut.path) }
    let unwritable = try await server.run(
      ["init"], environment: ["DATABASE_PATH=\(new)", "BLOB_DIR=\(shut.path)/blobs"])
    #expect(unwritable.end == .exited(2), "\(unwritable.stderr)")
    #expect(
      unwritable.stderr.contains("BLOB_DIR is \(shut.path)/blobs, which crashcart cannot write"),
      "\(unwritable.stderr)")
    #expect(!files.fileExists(atPath: new), "init refused the blob directory and left \(new)")
    let second = ["DATABASE_PATH=\(new)", "BLOB_DIR="]
    let made = try await server.run(["init"], environment: second)
    #expect(made.end == .exited(0), "\(made.stderr)")
    #expect(files.fileExists(atPath: new), "init made no \(new)")
    #expect(
      files.fileExists(atPath: "\(folder.path)/second/blobs"),
      "init made no \(folder.path)/second/blobs")
    let created = try await server.run(["project", "create", "android"], environment: second)
    #expect(created.end == .exited(0), "\(created.stderr)")
    let again = try await server.run(["init"], environment: second)
    #expect(again.end == .exited(2), "\(again.stderr)")
    #expect(
      again.stderr.contains("DATABASE_PATH is \(new), which already holds a file"),
      "\(again.stderr)")
  }
}
