import Foundation
import Testing
import VigilHarness
import VigilWire

/// The permission bits of the file or folder at `path`.
private func mode(_ path: String) throws -> Int {
  let attributes = try FileManager.default.attributesOfItem(atPath: path)
  return try #require(attributes[.posixPermissions] as? Int, "\(path) has no permissions")
}

@Test func whatVigilCreatesOnlyItsUserAndGroupRead() async throws {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let sent = try await sendRecords(
        server, key: key,
        // a report's body is a file; a line is a row
        try makeBatch(
          start: true, logs: [log(runStartMilliseconds, .info, "a line")],
          exits: [javaCrash(pid: 1, message: "x")]))
      #expect(sent.status == 200)
      let blobs = folder.appending(path: "blobs")
      let bodies = try blobFiles(server)
      #expect(!bodies.isEmpty)
      var made = [folder.appending(path: "vigil.db").path, blobs.path]
      made += ["-wal", "-shm"].map { folder.appending(path: "vigil.db\($0)").path }
      for body in bodies {
        made.append(blobs.appending(path: body).path)
        made.append(blobs.appending(path: body).deletingLastPathComponent().path)
      }
      for path in made {
        // no bit for others, and no write for the group
        let bits = try mode(path)
        #expect(bits & 0o027 == 0, "\(path) is \(String(bits, radix: 8))")
      }
    }
    // a database an earlier build left readable by all is made private by the next command
    let database = folder.appending(path: "vigil.db").path
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: database)
    let unbound = try await withServer(in: folder) { server in
      try await server.run(["token", "list"])
    }
    #expect(unbound.end == .exited(0))
    #expect(try mode(database) == 0o640)
  }
}

@Test func serveDeletesWhatAKilledUploadLeftAtItsStart() async throws {
  try await withFolder { folder in
    let kinds = folder.appending(path: "blobs/symbols/1/elf")
    try FileManager.default.createDirectory(at: kinds, withIntermediateDirectories: true)
    try Data("half a symbol file".utf8).write(to: kinds.appending(path: ".abc.6F1C"))
    try Data("a symbol file".utf8).write(to: kinds.appending(path: "abc"))
    try await withServer(in: folder) { server in
      #expect(try blobFiles(server) == ["symbols/1/elf/abc"])
      let lines = try server.journal().filter {
        $0.contains(#""msg":"serve: interrupted uploads deleted""#)
      }
      #expect(lines.count == 1, "\(lines)")
      #expect(lines.first?.contains(#""files":1"#) == true, "\(lines)")
    }
  }
}
