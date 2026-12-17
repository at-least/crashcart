import Foundation
import Testing
import VigilHarness
import VigilWire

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

/// A time `milliseconds` since the epoch, as the API carries one.
func at(_ milliseconds: Int64) -> Date {
  Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
}

extension API.Platform {
  static func ios(executableUUID: UUID, appBinaries: [String]) -> Self {
    .ios(
      API.IOSBuild(
        executableUUID: executableUUID.uuidString.lowercased(), appBinaries: appBinaries))
  }

  static func android(r8MapID: String?) -> Self {
    .android(API.AndroidBuild(r8MapID: r8MapID))
  }
}

/// A line of `severity` at `milliseconds`, sent of itself by a sampled install, or as the context of the record at
/// `contextOf`.
func log(
  _ milliseconds: Int64, _ severity: API.LogSeverity, _ message: String,
  attributes: [API.Attribute] = [], contextOf: Int? = nil
) -> API.LogLine {
  API.LogLine(
    at: at(milliseconds), severity: severity, message: message, attributes: attributes,
    traceID: nil, spanID: nil, contextOf: contextOf)
}

/// An operation the app ended, its span told from another's by `span`.
func operation(
  _ name: String = "checkout", span: Int, outcome: API.OperationOutcome = .ok,
  reason: String? = nil
) -> API.Operation {
  // 16 lowercase hex digits; String(format:) takes a CVarArg, which macOS's strict memory safety refuses unmarked
  let hex = String(span, radix: 16)
  return API.Operation(
    name: name, traceID: "4bf92f3577b34da6a3ce929d0e0e4736",
    spanID: String(repeating: "0", count: 16 - hex.count) + hex, parentSpanID: nil,
    start: at(runStartMilliseconds - 5_000),
    durationMs: 120, outcome: outcome, reason: reason, attributes: [], count: 1)
}

/// A batch as an SDK sends it: the launch's first when `start`. Its records are the lines, then the operations, the
/// exit records, the diagnostics and the logged errors, in that order, which a `contextOf` counts places by.
func makeBatch(
  start: Bool = false, logs: [API.LogLine] = [], operations: [API.Operation] = [],
  exits: [API.AndroidExit] = [], diagnostics: [String] = [], logged: [API.LoggedError] = [],
  install: UUID = UUID(), batchID: UUID = UUID(), environment: API.Environment = .production,
  platform: API.Platform = .android(r8MapID: nil), version: String = "1.4.0",
  build: String = "212", sampled: Bool = true, rate: Double = 1,
  threshold: API.LogSeverity = .error
) throws -> Data {
  let launch = API.Launch(
    installID: install.uuidString.lowercased(), version: version, build: build,
    environment: environment, osVersion: "14", deviceModel: "Pixel 8", platform: platform,
    sampled: sampled, rate: rate, threshold: threshold)
  let records: [API.BatchRecord] =
    logs.map { .line($0) } + operations.map { .operation($0) } + exits.map { .androidExit($0) }
    + diagnostics.map { .metricKitDiagnostic(API.MetricKitDiagnostic(payloadJSON: $0)) }
    + logged.map { .loggedError($0) }
  return try OneRPCWire.encoder.encode(
    API.SendRecords.Input(
      batchID: batchID.uuidString.lowercased(), launch: launch, launchStart: start,
      records: records))
}

func sendRecords(_ server: Server, key: String, _ body: Data, gzipped: Bool = false) async throws
  -> Response
{
  var headers = [(name: "Authorization", value: "Bearer \(key)")]
  if gzipped {
    headers.append((name: "Content-Encoding", value: "gzip"))
  }
  return try await server.send(
    .post, "/" + API.SendRecords.path, headers: headers, body: gzipped ? try gzip(body) : body)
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
    return unsafe FileManager.default.fileExists(
      atPath: root.appending(path: path).path, isDirectory: &folder)
      && !folder.boolValue
  }.sorted()
}
