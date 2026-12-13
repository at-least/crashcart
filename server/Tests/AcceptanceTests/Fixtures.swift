import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

/// Creates a project through the CLI and answers its ingest key.
func createProject(_ server: Server, _ slug: String) async throws -> String {
  let run = try await server.run(["project", "create", slug])
  let words = run.stdout.split(separator: " ")
  guard run.end == .exited(0), let index = words.firstIndex(of: "key") else {
    throw HarnessError(
      description: "project create \(slug): \(run.end) \(run.stdout) \(run.stderr)")
  }
  return String(words[index + 1].prefix { !$0.isWhitespace })
}

/// Creates a token through the CLI and answers its secret.
func createToken(_ server: Server, _ name: String, scope: String = "agent") async throws -> String {
  let run = try await server.run(["token", "create", name, "--scope", scope])
  guard run.end == .exited(0), let line = run.stdout.split(separator: "\n").first,
    let secret = line.split(separator: " ").last
  else {
    throw HarnessError(
      description: "token create \(name): \(run.end) \(run.stdout) \(run.stderr)")
  }
  return String(secret)
}

let nowMilliseconds = Int64(Date().timeIntervalSince1970 * 1_000)

/// A time `milliseconds` since the epoch, as the API carries one.
func at(_ milliseconds: Int64) -> Date {
  Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
}

/// The platform a batch's launch ran, with the fields only it sends.
enum Platform {
  case ios(executableUUID: UUID, appBinaries: [String])
  case android(r8MapID: String?)
}

/// A line of `severity` at `milliseconds`.
func log(_ milliseconds: Int64, _ severity: API.LogSeverity, _ message: String) -> API.Log {
  API.Log(at: at(milliseconds), severity: severity, message: message)
}

/// A batch as an SDK sends it: the launch's first when `start`.
func makeBatch(
  start: Bool = false, logs: [API.Log] = [], exits: [API.AndroidExit] = [],
  diagnostics: [String] = [], install: UUID = UUID(), batchID: UUID = UUID(),
  environment: API.Environment = .production, platform: Platform = .android(r8MapID: nil),
  version: String = "1.4.0", build: String = "212"
) throws -> Data {
  var launch = API.Launch(
    installID: install.uuidString.lowercased(), version: version, build: build,
    environment: environment, osVersion: "14", deviceModel: "Pixel 8", platform: .android,
    iosAppBinaries: [])
  switch platform {
  case .ios(let executableUUID, let appBinaries):
    launch.platform = .ios
    launch.iosExecutableUUID = executableUUID.uuidString.lowercased()
    launch.iosAppBinaries = appBinaries
  case .android(let r8MapID):
    launch.androidR8MapID = r8MapID
  }
  return try makeJSONEncoder().encode(
    API.SendBatch.Input(
      batchID: batchID.uuidString.lowercased(), launch: launch, launchStart: start, logs: logs,
      androidExits: exits,
      metricKitDiagnostics: diagnostics.map { API.MetricKitDiagnostic(payloadJSON: $0) }))
}

func sendBatch(_ server: Server, key: String, _ body: Data, gzipped: Bool = false) async throws
  -> Response
{
  var headers = [(name: "Authorization", value: "Bearer \(key)")]
  if gzipped {
    headers.append((name: "Content-Encoding", value: "gzip"))
  }
  return try await server.send(
    .post, "/\(API.pathPrefix)SendBatch", headers: headers, body: gzipped ? try gzip(body) : body)
}

/// A tool's answer as the API writes it.
struct Answer: Decodable {
  struct About: Decodable {
    var noData: Bool
    var fromMs: Int64?
    var toMs: Int64?
    var partialFromMs: Int64?

    enum CodingKeys: String, CodingKey {
      case noData = "no_data"
      case fromMs = "from_ms"
      case toMs = "to_ms"
      case partialFromMs = "partial_from_ms"
    }
  }
  struct Row: Decodable {
    var atMs: Int64?
    var severity: String?
    var untrustedMessage: String?
    var slug: String?

    enum CodingKeys: String, CodingKey {
      case atMs = "at_ms"
      case severity, slug
      case untrustedMessage = "untrusted_message"
    }
  }
  var about: About
  var rows: [Row]
}

func answer(_ text: String) throws -> Answer {
  try JSONDecoder().decode(Answer.self, from: Data(text.utf8))
}

/// MCP's tools/call, answering the result's text and isError.
func mcpCall(_ server: Server, token: String, _ arguments: String) async throws -> (
  text: String, isError: Bool
) {
  struct Reply: Decodable {
    struct Result: Decodable {
      struct Content: Decodable {
        var text: String
      }
      var content: [Content]
      var isError: Bool
    }
    var result: Result
  }
  let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":"# + arguments + "}"
  let response = try await server.send(
    .post, "/mcp", headers: [(name: "Authorization", value: "Bearer \(token)")],
    body: Data(body.utf8))
  let reply = try JSONDecoder().decode(Reply.self, from: response.body)
  return (reply.result.content.map(\.text).joined(), reply.result.isError)
}

let testdata = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata")

func fixture(_ path: String) throws -> Data {
  try Data(contentsOf: testdata.appending(path: path))
}

/// The map id the recorded ANR's frames carry, and an R8 mapping whose header names it.
let anrMapID = "5cb7076925f9237da96d422c5ca8b86b05a41c0103bed12bbbb794f42b022cf5"

func mappingNamed(_ mapID: String, _ body: String) -> Data {
  Data("# compiler: R8\n# pg_map_id: \(mapID)\n\(body)".utf8)
}

func uploadSymbolFile(_ server: Server, ci: String, project: String, _ body: Data) async throws
  -> Response
{
  try await server.send(
    .post, "/api/v1/symbols?project=\(project)",
    headers: [(name: "Authorization", value: "Bearer \(ci)")], body: body)
}

/// Every regular file under the server's blob directory, relative to it.
func blobFiles(_ server: Server) throws -> [String] {
  let root = server.folder.appending(path: "blobs")
  guard let walk = FileManager.default.enumerator(atPath: root.path) else { return [] }
  return walk.allObjects.compactMap { $0 as? String }.filter { path in
    var folder: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: root.appending(path: path).path, isDirectory: &folder)
      && !folder.boolValue
  }.sorted()
}
