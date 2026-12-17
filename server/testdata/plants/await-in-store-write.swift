// Hazard 3: the gate (Gate/Sources/gate/ServerPart.swift) typechecks this file against the built Store, once as it
// is and once with -D PLANT, and expects the closure holding the planted await to be refused as Store.write's argument.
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
