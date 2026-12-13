// Hazard 3: the gate (server/Gate/Sources/gate/ServerPart.swift) typechecks this file against the built Store, once as it
// is and once with -D PLANT, and expects the planted await to be refused at its line.
import Store

func send() async {}

func plant(_ store: Store) async throws {
  _ = try await store.write { tx in
    #if PLANT
      await send()
    #endif
    return try tx.insertProject(slug: "a")
  }
}
