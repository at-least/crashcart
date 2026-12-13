import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

/// What an upload answers: the ids read from inside the file.
struct Uploaded: Decodable, Equatable {
  struct ID: Decodable, Equatable {
    var kind: String
    var debugID: String

    enum CodingKeys: String, CodingKey {
      case kind
      case debugID = "debug_id"
    }
  }
  var symbolFiles: [ID]

  enum CodingKeys: String, CodingKey {
    case symbolFiles = "symbol_files"
  }
}

@Test func eachKindOfSymbolFileIsFoundByItsId() async throws {
  try await withServer { server in
    _ = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let cases: [(Data, [Uploaded.ID])] = [
      (
        mappingNamed(
          anrMapID, String(decoding: try fixture("symbolicate/mapping.txt"), as: UTF8.self)),
        [.init(kind: "r8Mapping", debugID: anrMapID)]
      ),
      (
        try fixture("symbolicate/libcrasher.so"),
        [.init(kind: "elf", debugID: "ebd996d6f8168c0919d9d8c41867b9bf28f72a65")]
      ),
      (
        try fixture("ios/MXProbe.dwarf"),
        [.init(kind: "machO", debugID: "3aa44474-dc71-3f3c-aded-94c8db9fbbbb")]
      ),
      (
        try fixture("debuginfo/names.dSYM"),
        [
          .init(kind: "machO", debugID: "11f321a8-6fcc-3320-9dc6-537298528d52"),
          .init(kind: "machO", debugID: "7810f301-da4e-3100-8220-8b0b7c9a51d0"),
        ]
      ),
    ]
    for (body, ids) in cases {
      for _ in 0..<2 {
        let response = try await uploadSymbolFile(server, ci: ci, project: "shop", body)
        #expect(response.status == 200, "\(String(decoding: response.body, as: UTF8.self))")
        #expect(try JSONDecoder().decode(Uploaded.self, from: response.body).symbolFiles == ids)
      }
    }
    #expect(try blobFiles(server).count == 5)
  }
}

@Test func aMappingWithoutAMapIdIsRefused() async throws {
  try await withServer { server in
    _ = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    for body in [try fixture("symbolicate/mapping.txt"), Data()] {
      let response = try await uploadSymbolFile(server, ci: ci, project: "shop", body)
      #expect(response.status == 400)
      let refusal = try errors(response.body)
      #expect(refusal.map(\.code) == ["PARAMETER_ERROR.INVALID"])
      #expect(refusal.first?.detail.contains("names no # pg_map_id") == true)
    }
    #expect(try blobFiles(server).isEmpty)
    let refused = try server.journal().filter { $0.contains(#""msg":"api: refused""#) }
    #expect(refused.count == 2)
  }
}

@Test func aDeletedProjectTakesItsFilesAndItsKeys() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let upload = try await uploadSymbolFile(
      server, ci: ci, project: "shop", try fixture("symbolicate/libcrasher.so"))
    #expect(upload.status == 200)
    let batch = try makeBatch(
      start: true, logs: [log(nowMilliseconds, .info, "kept")],
      exits: [
        API.AndroidExit(
          reason: 4, status: 0, importance: 100, pssKB: 0, rssKB: 0,
          at: at(nowMilliseconds - 60_000), processName: "app.crashcart.e2e", pid: 4242,
          javaStackTrace: "java.lang.IllegalStateException\n\tat app.Main.run(Main.kt:1)\n")
      ])
    #expect(try await sendBatch(server, key: key, batch).status == 200)
    let kinds = Set(try blobFiles(server).map { $0.prefix { $0 != "/" } })
    #expect(kinds == ["lines", "reports", "symbols"])
    let deleted = try await server.run(["project", "delete", "shop"])
    #expect(deleted.end == .exited(0), "\(deleted.stderr)")
    #expect(try blobFiles(server).isEmpty)
    #expect(try await sendBatch(server, key: key, batch).status == 401)
    #expect(try await uploadSymbolFile(server, ci: ci, project: "shop", Data()).status == 404)
    let keys = try await server.run(["key", "list", "shop"])
    #expect(keys.end == .exited(2))
  }
}

@Test func symbolFilesOfTwoKindsWithOneIdAreBothKept() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    let library = try fixture("symbolicate/libcrasher.so")
    #expect(try await uploadSymbolFile(server, ci: ci, project: "shop", library).status == 200)
    let mapping = mappingNamed(libcrasher, "com.example.Cart -> a.b:\n")
    #expect(try await uploadSymbolFile(server, ci: ci, project: "shop", mapping).status == 200)
    #expect(
      try await sendBatch(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)])).status
        == 200)
    try await waitForTheWorker(server)
    let frame = try #require(
      try await event(server, token: token, 1).exceptions?.first?.frames.first)
    #expect(frame.naming == "named")
    #expect(frame.function == "write_through_null")
  }
}
