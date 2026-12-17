import Foundation
import Testing
import VigilHarness
import VigilWire

@Test func aBatchSentAgainIsStoredOnce() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let batchID = UUID()
    let batch = try makeBatch(
      start: true,
      logs: [
        log(runStartMilliseconds - 1_500, .warn, "cart is empty"),
        log(runStartMilliseconds - 1_000, .error, "checkout failed"),
      ], batchID: batchID)
    let first = try await sendRecords(server, key: key, batch)
    let again = try await sendRecords(server, key: key, batch, gzipped: true)
    for answer in [first, again] {
      #expect(answer.status == 200)
      let output = try JSONDecoder().decode(API.SendRecords.Output.self, from: answer.body)
      #expect(output.batchID == batchID.uuidString.lowercased())
    }
    let logs = try await server.run(
      ["logs", "--project", "shop"], environment: ["VIGIL_TOKEN=\(token)"])
    #expect(logs.end == .exited(0))
    let rows = try answer(logs.stdout).rows
    #expect(rows.map(\.untrustedMessage) == ["cart is empty", "checkout failed"])
    #expect(rows.map(\.severity) == ["warn", "error"])
    let journal = try server.journal()
    let stored = journal.filter { $0.contains(#""msg":"ingest: stored""#) }
    let storedAlready = journal.filter { $0.contains(#""msg":"ingest: already stored""#) }
    #expect(stored.count == 1)
    #expect(storedAlready.count == 1)
  }
}

@Test func aLineOfAnUnknownSeverityIsLeftOut() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let batch = try makeBatch(logs: [
      log(runStartMilliseconds - 1_000, .info, "kept"),
      log(runStartMilliseconds - 900, API.LogSeverity(rawValue: "trace"), "left out"),
    ])
    let response = try await sendRecords(server, key: key, batch)
    #expect(response.status == 200)
    let logs = try await server.run(
      ["logs", "--project", "shop"], environment: ["VIGIL_TOKEN=\(token)"])
    #expect(try answer(logs.stdout).rows.map(\.untrustedMessage) == ["kept"])
    let unreadable = try server.journal().filter { $0.contains(#""unreadable":1"#) }
    #expect(!unreadable.isEmpty)
  }
}

@Test func aBurstPastTheRateLimitIsAnswered429() async throws {
  try await withFolder { folder in
    // serve's clock stands still, so the whole burst falls in one second however slow the machine is
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let statuses = try await withThrowingTaskGroup(of: (Int, Data, String?).self) { group in
        for _ in 0..<250 {
          group.addTask {
            let response = try await sendRecords(server, key: key, Data("{}".utf8))
            return (response.status, response.body, response.header("Retry-After"))
          }
        }
        var all: [(Int, Data, String?)] = []
        for try await answer in group {
          all.append(answer)
        }
        return all
      }
      // the 200 admitted are read, and refused as no batch
      let tooLarge = statuses.filter { $0.0 == 400 }
      #expect(tooLarge.count == 200)
      let refused = statuses.filter { $0.0 == 429 }
      #expect(refused.count == 50)
      let first = try #require(refused.first)
      #expect(try errors(first.1).map(\.code) == ["BUSY"])
      #expect(first.1.range(of: Data(#""retry_after_seconds":1"#.utf8)) != nil)
      #expect(first.2 == "1")
      let logged = try server.journal().filter { $0.contains(#""limit":200"#) }
      #expect(logged.count == 1)
    }
  }
}

@Test func aBatchPastTheBodyLimitIsRefused() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let empty = try makeBatch(logs: [log(runStartMilliseconds, .info, "")])
    let padding = batchLimitBytes - empty.count
    let fits = try makeBatch(logs: [
      log(runStartMilliseconds, .info, String(repeating: "a", count: padding))
    ])
    #expect(fits.count == batchLimitBytes)
    #expect(try await sendRecords(server, key: key, fits).status == 200)
    let past = try makeBatch(logs: [
      log(runStartMilliseconds, .info, String(repeating: "b", count: padding + 1))
    ])
    for gzipped in [false, true] {
      let response = try await sendRecords(server, key: key, past, gzipped: gzipped)
      #expect(response.status == 400)
      let refusal = try errors(response.body)
      #expect(refusal.map(\.code) == ["PARAMETER_ERROR.INVALID"])
      #expect(refusal.first?.detail.contains("\(batchLimitBytes)-byte limit") == true)
    }
  }
}

/// A time outside the years OneRPC's times are in, as no SDK of ours writes it, so the body is edited as text.
@Test func aTimeOutsideTheYearsTheAPITakesIsRefused() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let taken = runStartMilliseconds
    var exit = exitRecord(reason: 4, pid: 1)
    exit.at = at(taken)
    let line = try makeBatch(logs: [log(taken, .info, "x")])
    let record = try makeBatch(exits: [exit])
    for (parameter, batch, time) in [
      ("records[0].line.at", line, "253402300800000"),
      ("records[0].line.at", line, "-377705116800001"),
      ("records[0].androidExit.at", record, "253402300800000"),
    ] {
      let body = String(decoding: batch, as: UTF8.self)
        .replacing(#""at":\#(taken)"#, with: #""at":\#(time)"#)
      #expect(body.contains(time), "\(parameter)")
      let response = try await sendRecords(server, key: key, Data(body.utf8))
      #expect(response.status == 400, "\(parameter)")
      let refusal = try errors(response.body)
      #expect(refusal.map(\.code) == ["PARAMETER_ERROR.INVALID"], "\(parameter)")
      #expect(
        refusal.first?.detail.contains("\(parameter): expected a time") == true,
        "\(refusal.map(\.detail))")
      #expect(refusal.map(\.source) == [ErrorItem.Source(parameter: parameter)])
    }
    #expect(try await server.send(.get, "/health").status == 200)
  }
}

/// A missing field is named as a refused one is. A body that is wrong as a whole has none to name, nor has one with a
/// fraction in an integer field, whose place Foundation's decoder does not give: the answer then has no `source`.
@Test func aBodyThatIsNoBatchIsRefusedWithItsFieldWhereOneIsKnown() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    var exit = exitRecord(reason: 4, pid: 1)
    exit.rssKB = 4_242
    let record = String(decoding: try makeBatch(exits: [exit]), as: UTF8.self)
    let fraction = record.replacing(#""rssKB":4242"#, with: #""rssKB":4242.5"#)
    #expect(fraction != record)
    let taken = runStartMilliseconds
    exit.at = at(taken)
    let untimed = try [makeBatch(logs: [log(taken, .info, "x")]), makeBatch(exits: [exit])].map {
      let body = String(decoding: $0, as: UTF8.self)
      let without = body.replacing(#""at":\#(taken),"#, with: "")
      #expect(without != body)
      return without
    }
    for (body, parameter) in [
      ("{}", "batchID"), ("{", nil), ("[]", nil), ("null", nil), (fraction, nil),
      (untimed[0], "records[0].line.at"), (untimed[1], "records[0].androidExit.at"),
    ] as [(String, String?)] {
      let response = try await sendRecords(server, key: key, Data(body.utf8))
      #expect(response.status == 400, "\(body)")
      let refusal = try errors(response.body)
      #expect(refusal.map(\.code) == ["PARAMETER_ERROR.INVALID"], "\(body)")
      #expect(refusal.map(\.source) == [parameter.map(ErrorItem.Source.init)], "\(body)")
      #expect(
        refusal.first?.detail.hasPrefix("the body is not a batch: \(parameter ?? "the body"): ")
          == true, "\(refusal.map(\.detail))")
    }
  }
}

@Test func everyLineTheServerWritesIsJSONWithTheCommonKeys() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    #expect(
      try await sendRecords(server, key: key, makeBatch(exits: [javaCrash(pid: 1, message: "x")]))
        .status
        == 200)
    try await waitForTheWorker(server)
    // systemd's journal keeps stdout and stderr alike
    let lines = try ["serve.out", "serve.err"].flatMap {
      try String(contentsOf: server.folder.appending(path: $0), encoding: .utf8).split(
        separator: "\n")
    }
    #expect(lines.count >= 3)
    for line in lines {
      let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
      #expect(object != nil, "not JSON: \(line)")
      for key in ["time", "level", "msg"] {
        #expect(object?[key] != nil, "no \(key): \(line)")
      }
    }
  }
}

@Test func anOldSDKsBatchIsAnswered400SoItsBuildDropsIt() async throws {
  try await withFolder { folder in
    // serve's clock stands still, so every refusal falls in one second and the journal says one line of them
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      // an installed build's queue at its cap, which gzip cannot shrink: bytes no pattern repeats in
      let random = try #require(FileHandle(forReadingAtPath: "/dev/urandom"))
      let queue = try #require(try random.read(upToCount: 4 << 20))
      #expect(queue.count == 4 << 20)
      let sent: [(headers: [(name: String, value: String)], body: Data)] = [
        // an old build holds a key this server never made, or none it reads
        ([], Data("{}".utf8)),
        (
          [(name: "Authorization", value: "Bearer 0123456789abcdef0123456789abcdef")],
          Data("{}".utf8)
        ),
        ([(name: "Authorization", value: "Bearer \(key)")], Data("{}".utf8)),
        (
          [
            (name: "Authorization", value: "Bearer not-a-key"),
            (name: "Content-Encoding", value: "gzip"),
          ], try gzip(queue)
        ),
      ]
      for request in sent {
        let answer = try await server.send(
          .post, "/v1/batches", headers: request.headers, body: request.body)
        // the one status an SDK of that route drops its batch on: any other it sends again for good
        #expect(answer.status == 400, "\(request.headers)")
        #expect(try errors(answer.body).map(\.code) == ["PARAMETER_ERROR.INVALID"])
      }
      #expect(try await server.send(.get, "/v1/batches").status == 405)
      let journal = try server.journal()
      let counted = journal.filter { $0.contains(#""msg":"ingest: old format refused""#) }
      #expect(counted.count == 1, "\(journal)")
      #expect(counted.first?.contains(#""answered":1"#) == true, "\(counted)")
      // its own line alone: an `api: refused` a try would be a line a batch for the months old builds live
      let perRequest = journal.filter {
        $0.contains(#""msg":"api: refused""#) && $0.contains(#""method":"POST""#)
      }
      #expect(perRequest.isEmpty, "\(perRequest)")
    }
  }
}
