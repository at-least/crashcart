import CrashcartHarness
import Foundation
import Testing

/// Serves with its journal `journal`, and answers whether a batch was stored and health answered, and how serve
/// ended once the harness stopped it.
private func servedWithoutItsJournal(_ journal: UnwritableJournal) async throws -> (
  batch: Int?, health: Int?, end: ChildEnd?
) {
  try await withFolder { folder in
    var batch: Int?
    var health: Int?
    let end = try await withServer(in: folder, unwritable: journal) { server in
      let key = try await createProject(server, "shop")
      batch = try await sendBatch(
        server, key: key, makeBatch(exits: [javaCrash(pid: 1, message: "x")])
      )
      .status
      // a refusal is a line too
      _ = try await server.send(.get, "/nowhere")
      health = try await server.send(.get, "/health").status
    }
    return (batch, health, end)
  }
}

@Test func serveGoesOnWhenItsJournalsReaderIsGone() async throws {
  let served = try await servedWithoutItsJournal(.closedPipe)
  #expect(served.batch == 200)
  #expect(served.health == 200)
  // the harness's SIGTERM, which serve answers by exiting 0: never SIGPIPE's 13
  #expect(served.end == .exited(0))
}

#if os(Linux)
  @Test func serveGoesOnWhenItsJournalCannotBeWritten() async throws {
    let served = try await servedWithoutItsJournal(.fullDisk)
    #expect(served.batch == 200)
    #expect(served.health == 200)
    #expect(served.end == .exited(0))
  }
#endif
