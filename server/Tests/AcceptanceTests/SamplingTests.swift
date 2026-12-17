import Foundation
import Testing
import VigilHarness
import VigilWire

func getSettings(_ server: Server, key: String, _ call: API.GetSettings.Input) async throws
  -> Response
{
  try await server.send(
    .post, "/" + API.GetSettings.path, headers: [(name: "Authorization", value: "Bearer \(key)")],
    body: try OneRPCWire.encoder.encode(call))
}

/// A settings call of an Android install of 1.4.0.
func settingsCall(install: UUID = UUID(), environment: API.Environment = .production)
  -> API.GetSettings.Input
{
  API.GetSettings.Input(
    installID: install.uuidString.lowercased(), version: "1.4.0", build: "212",
    environment: environment, platform: .android(r8MapID: nil))
}

/// The settings a 200 carries; any other answer is thrown.
func answeredSettings(_ response: Response) throws -> API.Settings {
  guard response.status == 200 else {
    throw HarnessError(
      description: "\(response.status): \(String(decoding: response.body, as: UTF8.self))")
  }
  struct Answer: Decodable { var settings: API.Settings }
  return try JSONDecoder().decode(Answer.self, from: response.body).settings
}

/// A sampled batch is weighed by its rate, so its rate must be one its service set: a forged one would be a forged
/// weight, as every app binary holds the key. A rate the service replaced is still taken, as installs take a new one
/// over a day; a batch from outside the sample weighs nothing by its rate, which is not checked. A refused batch
/// leaves nothing of itself, so the same batch sent again at a rate held is stored.
@Test func aSampledBatchAtARateItsServiceNeverHeldIsRefused() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let first = try await sendRecords(server, key: key, try makeBatch(start: true))
    #expect(
      try answeredSettings(first)
        == API.Settings(rate: 1, threshold: .error, budgets: []))
    let refusedID = UUID()
    func refused(at rate: Double) throws -> Data {
      try makeBatch(
        start: true, logs: [log(runStartMilliseconds, .info, "sent at a rate never held")],
        batchID: refusedID, rate: rate)
    }
    let forged = try await sendRecords(server, key: key, try refused(at: 0.3))
    #expect(forged.status == 400)
    let refusal = try errors(forged.body)
    #expect(refusal.map(\.source) == [ErrorItem.Source(parameter: "launch.rate")])
    #expect(
      refusal.first?.detail.contains("a rate the service has not held in the last two days")
        == true, "\(refusal)")
    let outside = try await sendRecords(
      server, key: key,
      try makeBatch(exits: [javaCrash(pid: 3, message: "x")], sampled: false, rate: 0.3))
    #expect(outside.status == 200)
    // the refused batch stored nothing, its id included: sent again at a rate held, it is stored
    #expect(try await sendRecords(server, key: key, try refused(at: 1)).status == 200)
    let token = try await createToken(server, "daily-agent")
    let ran = try await server.run(
      ["logs", "--project", "shop", "--from_ms", String(runStartMilliseconds - 10_000)],
      environment: ["VIGIL_TOKEN=\(token)"])
    #expect(
      try answer(ran.stdout).rows.compactMap(\.untrustedMessage) == ["sent at a rate never held"],
      "\(ran.stdout)")

    let set = try await server.run(["service", "set", "shop", "android", "--rate", "0.3"])
    #expect(set.end == .exited(0), "\(set.stderr)")
    let now = try await sendRecords(server, key: key, try makeBatch(start: true, rate: 0.3))
    #expect(try answeredSettings(now).rate == 0.3)
    let replaced = try await sendRecords(server, key: key, try makeBatch(start: true, rate: 1))
    #expect(replaced.status == 200)
    let again = try await server.run(["service", "set", "shop", "android", "--rate", "0.1"])
    #expect(again.end == .exited(0), "\(again.stderr)")
    // two changes within two days: an install that asked before both still sends at the first
    #expect(try await sendRecords(server, key: key, try makeBatch(rate: 1)).status == 200)
    #expect(try await sendRecords(server, key: key, try makeBatch(rate: 0.3)).status == 200)
  }
}

/// A sampled install's session stands for 1/rate sessions, and its crash for as many crashed ones; an install outside
/// the sample counts no session, so its crash is its group's and ends no session crash_rate reads.
@Test func aSessionCountsByItsInstallsRate() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    #expect(try await sendRecords(server, key: key, try makeBatch(start: true)).status == 200)
    let set = try await server.run(["service", "set", "shop", "android", "--rate", "0.25"])
    #expect(set.end == .exited(0), "\(set.stderr)")
    let sampled = UUID()
    let sent = [
      try makeBatch(start: true, install: sampled, rate: 0.25),
      try makeBatch(
        exits: [javaCrash(pid: 5, message: "outside")], install: UUID(), sampled: false, rate: 0.25),
      try makeBatch(exits: [javaCrash(pid: 6, message: "inside")], install: sampled, rate: 0.25),
    ]
    for batch in sent {
      #expect(try await sendRecords(server, key: key, batch).status == 200)
    }
    try await waitForTheWorker(server)
    let rows = try await ask(server, token: token, ["timeline", "--project", "shop"]).rows
    // the first launch at 1, then one at a quarter
    #expect(rows.compactMap(\.sessionsSampled).reduce(0, +) == 2, "\(rows)")
    #expect(rows.compactMap(\.sessions).reduce(0, +) == 5, "\(rows)")
    #expect(rows.compactMap(\.crashedSampled).reduce(0, +) == 1, "\(rows)")
    #expect(rows.compactMap(\.crashed).reduce(0, +) == 4, "\(rows)")
    let groups = try await ask(server, token: token, ["groups", "--project", "shop"]).rows
    #expect(groups.compactMap(\.events).reduce(0, +) == 2, "\(groups)")
  }
}

/// A settings call answers what `service set` wrote, and counts a production install among its release's, so a
/// release three installs ask about is a deploy though none of them sent a batch; a debug build counts none. A call
/// names no binary: the release's debug ids are its launches'.
@Test func aSettingsCallAnswersTheSettingsAndCountsItsInstall() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let first = try await getSettings(server, key: key, settingsCall())
    #expect(try answeredSettings(first) == API.Settings(rate: 1, threshold: .error, budgets: []))
    let set = try await server.run([
      "service", "set", "shop", "android", "--rate", "0.3", "--threshold", "warn", "--budget",
      "checkout=800",
    ])
    #expect(set.end == .exited(0), "\(set.stderr)")
    for _ in 0..<5 {
      let debug = try await getSettings(server, key: key, settingsCall(environment: .debug))
      #expect(debug.status == 200)
    }
    let answered = try answeredSettings(try await getSettings(server, key: key, settingsCall()))
    #expect(
      answered
        == API.Settings(
          rate: 0.3, threshold: .warn,
          budgets: [API.OperationBudget(operation: "checkout", milliseconds: 800)]))
    // each call is journaled with its release and whether it counted its install
    let answeredLine = #""msg":"settings: answered""#
    try await waitForJournal(server, answeredLine, count: 7)
    let early = try server.journal().filter { $0.contains(answeredLine) }
    let uncounted = early.count { $0.contains(#""counts":false"#) }
    let named = early.allSatisfy { $0.contains(#""version":"1.4.0""#) }
    let deployedEarly = early.contains { $0.contains(#""deploy":"#) }
    #expect(uncounted == 5, "\(early)")
    #expect(named, "\(early)")
    #expect(!deployedEarly, "\(early)")
    #expect(try await getSettings(server, key: key, settingsCall()).status == 200)
    try await waitForJournal(server, answeredLine, count: 8)
    let third = try server.journal().filter { $0.contains(answeredLine) }.last
    #expect(third?.contains(#""deploy":"#) == true, "\(String(describing: third))")
    let bad = try await getSettings(
      server, key: key,
      API.GetSettings.Input(
        installID: "x", version: "1.4.0", build: "212", environment: .production,
        platform: .android(r8MapID: nil)))
    #expect(bad.status == 400)
    #expect(try errors(bad.body).map(\.source) == [ErrorItem.Source(parameter: "installID")])
  }
}

/// The lines an install outside the sample sends before a problem are kept with it, and go with its body: a debug
/// build's report keeps none, so neither are its lines. A report or a failed operation sent again keeps the context
/// it first came with.
@Test func aProblemsContextIsKeptWithItsBodyAlone() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let install = UUID()
    for (environment, pid) in [(API.Environment.production, Int32(7)), (.debug, 8)] {
      let batch = try makeBatch(
        logs: [
          log(
            runStartMilliseconds - 3_000, .info, "\(environment.rawValue) opened the cart",
            contextOf: 2),
          log(
            runStartMilliseconds - 2_000, .warn, "\(environment.rawValue) slow answer", contextOf: 2
          ),
        ],
        exits: [javaCrash(pid: pid, message: "x")], install: install, environment: environment,
        sampled: false)
      #expect(try await sendRecords(server, key: key, batch).status == 200)
    }
    let again = try makeBatch(
      logs: [log(runStartMilliseconds - 1_000, .info, "sent again", contextOf: 1)],
      exits: [javaCrash(pid: 7, message: "x")], install: install, sampled: false)
    #expect(try await sendRecords(server, key: key, again).status == 200)
    let failed = try makeBatch(
      logs: [log(runStartMilliseconds - 500, .info, "tapped pay", contextOf: 1)],
      operations: [operation("pay", span: 1, outcome: .failed, reason: "declined")],
      sampled: false)
    #expect(try await sendRecords(server, key: key, failed).status == 200)
    let failedAgain = try makeBatch(
      logs: [log(runStartMilliseconds - 400, .info, "tapped pay again", contextOf: 1)],
      operations: [operation("pay", span: 1, outcome: .failed, reason: "declined")],
      sampled: false)
    #expect(try await sendRecords(server, key: key, failedAgain).status == 200)
    try await waitForTheWorker(server)
    let ran = try await server.run(
      ["logs", "--project", "shop", "--from_ms", String(runStartMilliseconds - 10_000)],
      environment: ["VIGIL_TOKEN=\(token)"])
    let messages = try answer(ran.stdout).rows.compactMap(\.untrustedMessage)
    #expect(
      messages == ["production opened the cart", "production slow answer", "tapped pay"],
      "\(ran.stdout)")
  }
}
