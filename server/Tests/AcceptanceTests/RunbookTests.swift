import CrashcartHarness
import Foundation
import Testing

/// The `sql` blocks of RUNBOOK.md, in its order.
private func runbookQueries() throws -> [String] {
  let runbook = try String(contentsOf: checkout.appending(path: "RUNBOOK.md"), encoding: .utf8)
  return runbook.components(separatedBy: "```sql\n").dropFirst().compactMap {
    $0.components(separatedBy: "```").first
  }
}

/// RUNBOOK.md's queries are what an operator runs on the box when something is wrong: each runs here with the
/// sqlite3 CLI on a database the server made (two deploys, a finding fixed and gone stale, an unsymbolicated crash,
/// a symbol file, a notification), so a query naming a table or column the schema no longer has fails here.
@Test func theRunbooksQueriesRunOnADatabaseTheServerMade() async throws {
  guard try outcome(["sqlite3", "-version"]).end == .exited(0) else {
    throw HarnessError(
      description: "no sqlite3 CLI is on the PATH, which runs RUNBOOK.md's queries here as on the "
        + "box: install it, on Debian by sudo apt-get install sqlite3")
  }
  let credentials = Credentials()
  try await withFolder { folder in
    let steps = findingOneOfTwo(credentials) { server in
      try await must(
        server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(
        server, key: await credentials.key, version: "3.0", count: 110,
        exits: [try nativeCrash(pid: 7)])
      let uploaded = try await uploadSymbolFile(
        server, ci: await credentials.ci, project: "shop", mappingNamed(anrMapID, "a.b.C -> a:\n"))
      #expect(uploaded.status == 200)
    }
    for (offset, step) in steps + [(3 * hourSeconds, { _ in })] {
      try await withServer(in: folder, clockOffsetSeconds: offset) { server in
        try await waitForTheStartPasses(server)
        try await step(server)
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 2 * hourSeconds + 8 * daySeconds,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        _ = try await waitForMessages(telegram, 1)
      }
    }

    let queries = try runbookQueries()
    // the key's INSERT, the deploy check's read and the fifteen of Diagnosis
    #expect(queries.count == 17)
    // those that answer no row here: no deploy check was sent, no report waits or failed, and an INSERT prints none
    let emptyHere = [
      "dec0de00-0000-4000-8000-000000000001", "next_try_at IS NOT NULL", "INSERT INTO",
    ]
    for query in queries {
      // the project's id, which query 1 answers
      let ran = try outcome([
        "sqlite3", "-bail", folder.appending(path: "crashcart.db").path,
        query.replacingOccurrences(of: "?", with: "1"),
      ])
      #expect(ran.end == .exited(0), "\(query)\n\(ran.text)")
      let readsNothingHere = emptyHere.contains { query.contains($0) }
      #expect(ran.text.isEmpty == readsNothingHere, "\(query)\nanswered: \(ran.text)")
    }
  }
}
