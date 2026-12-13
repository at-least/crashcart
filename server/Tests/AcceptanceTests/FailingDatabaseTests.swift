import CrashcartHarness
import Foundation
import Testing

/// DATABASE_FAILS_WHILE's file in a test's folder, and the setting that names it.
private func lever(in folder: URL) -> (file: URL, setting: String) {
  let file = folder.appending(path: "database-fails")
  return (file, "DATABASE_FAILS_WHILE=\(file.path)")
}

@Test func healthAnswers503WhileTheWriterFailsThoughReadersAnswer() async throws {
  try await withFolder { folder in
    let lever = lever(in: folder)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      #expect(try await server.send(.get, "/health").status == 200)
      try Data("writes".utf8).write(to: lever.file)
      let failing = try await server.send(.get, "/health")
      #expect(failing.status == 503)
      #expect(try errors(failing.body).map(\.code) == ["SERVICE_UNAVAILABLE"])
      // the reason is the journal's, never the answer's
      #expect(!String(decoding: failing.body, as: UTF8.self).contains(lever.file.path))
      let reasons = try server.journal().filter {
        $0.contains(#""msg":"api: unexpected""#) && $0.contains(#""path":"/health""#)
      }
      #expect(reasons.count == 1, "\(reasons)")
      #expect(reasons.first?.contains("failingByLever") == true, "\(reasons)")
      try FileManager.default.removeItem(at: lever.file)
      #expect(try await server.send(.get, "/health").status == 200)
    }
  }
}

@Test func aBatchTheServerCannotStoreIsAnswered500AndJournaledOnce() async throws {
  try await withFolder { folder in
    let lever = lever(in: folder)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      let key = try await createProject(server, "shop")
      try Data("writes".utf8).write(to: lever.file)
      let failed = try await sendBatch(server, key: key, makeBatch(start: true))
      #expect(failed.status == 500)
      #expect(try errors(failed.body).map(\.code) == ["UNEXPECTED_ERROR"])
      // one line, the cause's: the SDK sends the batch again, and a second line would count the failure twice
      let lines = try server.journal().filter { $0.contains(#""path":"/v1/SendBatch""#) }
      #expect(lines.count == 1, "\(lines)")
      #expect(lines.first?.contains(#""msg":"api: unexpected""#) == true, "\(lines)")
      #expect(lines.first?.contains("failingByLever") == true, "\(lines)")
    }
  }
}

@Test func aToolTheServerCannotReadForIsAnsweredWithoutTheCauseAndThePassesStop() async throws {
  try await withFolder { folder in
    let lever = lever(in: folder)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      let agent = [
        (name: "Authorization", value: "Bearer \(try await createToken(server, "daily-agent"))")
      ]
      #expect(try await server.send(.get, "/api/v1/attention", headers: agent).status == 200)
      try Data().write(to: lever.file)
      let failed = try await server.send(.get, "/api/v1/attention", headers: agent)
      #expect(failed.status == 500)
      #expect(try errors(failed.body).map(\.code) == ["UNEXPECTED_ERROR"])
      #expect(!String(decoding: failed.body, as: UTF8.self).contains("failingByLever"))
      // the cause is the journal's
      let causes = try server.journal().filter {
        $0.contains(#""msg":"api: unexpected""#) && $0.contains("failingByLever")
      }
      #expect(causes.count == 1, "\(causes)")
      try await waitForJournal(server, #""msg":"verify: stopped""#)
      try await waitForJournal(server, #""msg":"person: stopped""#)
      // a failure of the server's is found by its level, whatever its msg
      let failures = try server.journal().filter {
        $0.contains("failingByLever") && !$0.contains(#""level":"error""#)
      }
      #expect(failures.isEmpty, "\(failures)")
      try FileManager.default.removeItem(at: lever.file)
      #expect(try await server.send(.get, "/api/v1/attention", headers: agent).status == 200)
    }
  }
}

@Test func aReportWaitsWhileTheDatabaseFailsAndIsReadOnceItAnswers() async throws {
  try await withFolder { folder in
    let lever = lever(in: folder)
    try await withServer(in: folder, environment: ["WORKER_OFF=1"]) { server in
      let key = try await createProject(server, "shop")
      let crash = javaCrash(pid: 1, message: "cart is empty")
      #expect(try await sendBatch(server, key: key, makeBatch(exits: [crash])).status == 200)
    }
    try Data("writes".utf8).write(to: lever.file)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      try await waitForJournal(server, #""msg":"worker: stopped""#)
      try await waitForJournal(server, #""msg":"daily: stopped""#)
      let failures = try server.journal().filter {
        $0.contains("failingByLever") && !$0.contains(#""level":"error""#)
      }
      #expect(failures.isEmpty, "\(failures)")
      #expect(try await server.send(.get, "/health").status == 503)
      let key = try #require(
        try await server.run(["key", "list", "shop"]).stdout.split(separator: " ").first)
      // a batch the database cannot take is answered 500, which an SDK sends again, never a 400 it would drop
      let refused = try await sendBatch(
        server, key: String(key), makeBatch(exits: [javaCrash(pid: 2, message: "y")]))
      #expect(refused.status == 500)
      let readWhileFailing = try server.journal().filter {
        $0.contains(#""msg":"worker: symbolicated""#)
      }
      #expect(readWhileFailing.isEmpty, "\(readWhileFailing)")
      try FileManager.default.removeItem(at: lever.file)
      try await waitForJournal(server, #""msg":"worker: symbolicated""#)
      let read = try server.journal().filter { $0.contains(#""msg":"worker: symbolicated""#) }
      #expect(read.count == 1, "\(read)")
    }
  }
}

@Test func aDatabaseLeverThatIsNoAbsolutePathIsRefused() async throws {
  try await withServer { server in
    let run = try await server.run(["version"], environment: ["DATABASE_FAILS_WHILE=fails"])
    #expect(run.end == .exited(2))
    #expect(
      run.stderr.contains("DATABASE_FAILS_WHILE is fails, not an absolute path"), "\(run.stderr)")
  }
}

/// Where a stop finds the server: its daily pass, the first at a start, or its worker, 20 writes on.
@Test(arguments: [(freeWrites: 0, inWorker: false), (freeWrites: 20, inWorker: true)])
func aStopIsNoFailureInTheJournal(freeWrites: Int, inWorker: Bool) async throws {
  try await withFolder { folder in
    try await withServer(in: folder, environment: ["WORKER_OFF=1"]) { server in
      let key = try await createProject(server, "shop")
      let crashes = (1...40).map { javaCrash(pid: Int32($0), message: "cart \($0) is empty") }
      #expect(try await sendBatch(server, key: key, makeBatch(exits: crashes)).status == 200)
    }
    let lever = lever(in: folder)
    try Data("held \(freeWrites)".utf8).write(to: lever.file)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      if inWorker {
        try await waitForJournal(server, #""msg":"worker: symbolicated""#)
      }
      // a refusal a client caused is a notice, never the server's failure
      let refused = try await server.send(.get, "/nowhere")
      #expect(refused.status == 404)
    }
    let journal = try String(contentsOf: folder.appending(path: "serve.out"), encoding: .utf8)
      .split(separator: "\n").map(String.init)
    let read = journal.filter { $0.contains(#""msg":"worker: symbolicated""#) }
    #expect(inWorker ? (1..<40).contains(read.count) : read.isEmpty, "\(read.count) reports read")
    let hasSwept = journal.contains { $0.contains(#""msg":"sweep""#) }
    #expect(hasSwept == inWorker)
    let levels = journal.filter {
      !$0.contains(#""level":"info""#) && !$0.contains(#""msg":"api: refused""#)
        && !$0.contains(#""msg":"serve: test levers set""#)
    }
    #expect(levels.isEmpty, "\(levels)")
    let refusals = journal.filter { $0.contains(#""msg":"api: refused""#) }
    #expect(refusals.count == 1, "\(refusals)")
    #expect(refusals.first?.contains(#""level":"notice""#) == true, "\(refusals)")
  }
}

@Test func theTestLeversSetAreAWarningAtStart() async throws {
  try await withFolder { folder in
    try await withServer(in: folder, environment: ["CLOCK_FROZEN=1", "WORKER_OFF=1"]) { server in
      let lines = try server.journal().filter { $0.contains(#""msg":"serve: test levers set""#) }
      #expect(lines.count == 1, "\(lines)")
      #expect(lines.first?.contains(#""levers":["CLOCK_FROZEN","WORKER_OFF"]"#) == true, "\(lines)")
      #expect(lines.first?.contains(#""level":"warning""#) == true, "\(lines)")
    }
    try await withServer(in: folder) { server in
      let lines = try server.journal().filter { $0.contains(#""msg":"serve: test levers set""#) }
      #expect(lines.isEmpty, "\(lines)")
    }
  }
}

@Test func aLogLevelThatIsNoLevelIsRefused() async throws {
  try await withServer { server in
    for level in ["verbose", "DEBUG"] {
      let run = try await server.run(["version"], environment: ["LOG_LEVEL=\(level)"])
      #expect(run.end == .exited(2))
      #expect(
        run.stderr.contains(
          "LOG_LEVEL is one of trace, debug, info, notice, warning, error, critical"),
        "\(run.stderr)")
    }
    #expect(try await server.run(["version"], environment: ["LOG_LEVEL=debug"]).end == .exited(0))
  }
}

@Test func aQuestionNoReaderWasFreeForIsAnsweredBusyAndToAskAgain() async throws {
  try await withFolder { folder in
    let lever = lever(in: folder)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      _ = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      try Data("crowded".utf8).write(to: lever.file)
      let busy = try await server.run(
        ["groups", "--project", "shop"], environment: ["CRASHCART_TOKEN=\(agent)"])
      #expect(busy.end == .exited(1))
      let refusal = try #require(try errors(Data(busy.stdout.utf8)).first, "\(busy.stdout)")
      #expect(refusal.status == "503")
      #expect(refusal.code == "BUSY")
      // the question is not at fault: a shorter window would wait as long
      #expect(refusal.detail.contains("ask it again"), "\(refusal.detail)")
      #expect(busy.stdout.contains(#""retry_after_seconds":10"#), "\(busy.stdout)")
    }
  }
}

@Test func aQuestionPastItsTimeLimitIsAnsweredQueryTimeout() async throws {
  try await withFolder { folder in
    let lever = lever(in: folder)
    try await withServer(in: folder, environment: [lever.setting]) { server in
      _ = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      try Data("late".utf8).write(to: lever.file)
      let late = try await server.run(
        ["groups", "--project", "shop"], environment: ["CRASHCART_TOKEN=\(agent)"])
      // the server's, not the call's: asking again unchanged takes as long
      #expect(late.end == .exited(1))
      let refusal = try #require(try errors(Data(late.stdout.utf8)).first, "\(late.stdout)")
      #expect(refusal.status == "504")
      #expect(refusal.code == "QUERY_TIMEOUT")
      #expect(refusal.detail.contains("shorter window"), "\(refusal.detail)")
      let byMCP = try await mcpCall(
        server, token: agent, #"{"name":"groups","arguments":{"project":"shop"}}"#)
      #expect(byMCP.isError)
      #expect(byMCP.text.contains("QUERY_TIMEOUT"), "\(byMCP.text)")
      let counted = try server.journal().filter {
        $0.contains(#""msg":"tool""#) && $0.contains(#""outcome":"QUERY_TIMEOUT""#)
      }
      #expect(counted.count == 2, "\(counted)")
      // what no limit times (ingest, the passes) goes on
      #expect(try await server.send(.get, "/health").status == 200)
      try FileManager.default.removeItem(at: lever.file)
      let asked = try await server.run(
        ["groups", "--project", "shop"], environment: ["CRASHCART_TOKEN=\(agent)"])
      #expect(asked.end == .exited(0), "\(asked.stdout)")
    }
  }
}
