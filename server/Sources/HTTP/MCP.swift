import Domain
import Foundation
import Hummingbird
import NIOCore
import Tools

/// MCP's protocol versions, newest first: initialize answers the client's when it is one of these.
let mcpVersions = ["2025-11-25", "2025-06-18"]

/// A JSON-RPC id, a number or a string, answered as it came.
enum RPCID: Codable, Equatable {
  case number(Int64)
  case text(String)

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let number = try? container.decode(Int64.self) {
      self = .number(number)
    } else {
      self = .text(try container.decode(String.self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .number(let number): try container.encode(number)
    case .text(let text): try container.encode(text)
    }
  }
}

/// A request's id, left out in a notification.
struct RPCRequestID: Decodable {
  var id: RPCID?
}

/// A request's method, read apart from its id, so a method that does not read is answered with the request's id.
struct RPCRequestMethod: Decodable {
  var method: String?
}

/// The methods answered.
enum RPCMethod: String, CaseIterable {
  case initialize
  case ping
  case toolsList = "tools/list"
  case toolsCall = "tools/call"
}

/// Where a request's JSON did not read, in the request's own keys (`params.arguments.project`), and what was wrong
/// there: never the decoder's own words, which name the server's types.
func placeNotRead(_ error: any Error) -> String {
  func place(_ path: [any CodingKey]) -> String {
    let keys = path.map { key in key.intValue.map { "[\($0)]" } ?? ".\(key.stringValue)" }.joined()
    return keys.isEmpty ? "the request" : String(keys.drop { $0 == "." })
  }
  switch error as? DecodingError {
  case .keyNotFound(let key, let context):
    return "\(place(context.codingPath + [key])) is missing"
  case .typeMismatch(_, let context), .valueNotFound(_, let context),
    .dataCorrupted(let context):
    return "\(place(context.codingPath)) does not read"
  case nil:
    return "the request does not read"
  @unknown default:
    return "the request does not read"
  }
}

struct RPCError: Error, Encodable {
  var code: Int
  var message: String
}

/// A key read from a JSON object's own keys.
struct AnyKey: CodingKey {
  var stringValue: String
  var intValue: Int? { nil }

  init(stringValue: String) {
    self.stringValue = stringValue
  }

  init?(intValue: Int) {
    nil
  }
}

/// tools/call's arguments: each value as text, a number as it was written, in key order.
struct CallArguments: Decodable {
  var arguments: Arguments

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    var all: [Arguments.Argument] = []
    for key in container.allKeys.sorted(by: { $0.stringValue < $1.stringValue }) {
      all.append(.init(name: key.stringValue, value: try Self.text(container, key)))
    }
    arguments = Arguments(all)
  }

  /// A Bool as true or false; a whole number decoded as Int64, which reads its digits exactly; another number
  /// through Decimal, which keeps its digits; text as it is.
  static func text(_ container: KeyedDecodingContainer<AnyKey>, _ key: AnyKey) throws -> String {
    if let flag = try? container.decode(Bool.self, forKey: key) {
      return String(flag)
    }
    if let whole = try? container.decode(Int64.self, forKey: key) {
      return String(whole)
    }
    if let number = try? container.decode(Decimal.self, forKey: key) {
      return "\(number)"
    }
    return try container.decode(String.self, forKey: key)
  }
}

struct ToolsCallParameters: Decodable {
  struct Parameters: Decodable {
    var name: String
    var arguments: CallArguments?
  }
  var params: Parameters
}

extension Routes {
  /// Streamable HTTP with one JSON answer per request; no SSE stream.
  func mcp(_ request: Request, token: APIToken) async throws -> Response {
    let body: Data
    do {
      body = Data(try await request.body.collect(upTo: 1 << 20).readableBytesView)
    } catch is NIOTooManyBytesError {
      throw APIError(status: .badRequest, code: .invalid, detail: "an MCP request is at most 1 MiB")
    }
    let shape =
      #"a request is one JSON object of "jsonrpc": "2.0", an "id" that is a number or a string, and a "method", "#
      + "one of " + RPCMethod.allCases.map(\.rawValue).joined(separator: ", ")
    let id: RPCID?
    do {
      id = try JSONDecoder().decode(RPCRequestID.self, from: body).id
    } catch DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty {
      return rpc(
        nil,
        error: RPCError(
          code: -32_700,
          message:
            #"parse error: the body is not JSON: send one JSON-RPC request, {"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        ))
    } catch {
      return rpc(
        nil,
        error: RPCError(code: -32_600, message: "invalid request: \(placeNotRead(error)): \(shape)")
      )
    }
    let named: String?
    do {
      named = try JSONDecoder().decode(RPCRequestMethod.self, from: body).method
    } catch {
      return rpc(
        id,
        error: RPCError(code: -32_600, message: "invalid request: \(placeNotRead(error)): \(shape)")
      )
    }
    guard let named else {
      // no notification either: one names its method too
      return rpc(
        id, error: RPCError(code: -32_600, message: "invalid request: method is missing: \(shape)"))
    }
    guard let id else {
      return Response(status: .accepted)
    }
    guard let method = RPCMethod(rawValue: named) else {
      return rpc(
        id,
        error: RPCError(
          code: -32_601,
          message: "method not found: \(named): the methods answered are "
            + RPCMethod.allCases.map(\.rawValue).joined(separator: ", ")))
    }
    switch method {
    case .initialize:
      struct Initialize: Decodable {
        struct Parameters: Decodable {
          var protocolVersion: String?
        }
        var params: Parameters?
      }
      let asked = (try? JSONDecoder().decode(Initialize.self, from: body))?.params?.protocolVersion
      return rpc(
        id,
        result: InitializeResult(
          protocolVersion: mcpVersions.first { $0 == asked } ?? mcpVersions[0],
          serverInfo: .init(name: "vigil", version: version), instructions: instructions))
    case .ping:
      return rpc(id, result: Empty())
    case .toolsList:
      return rpc(id, result: ToolsList(tools: tools.map(ToolsList.Entry.init)))
    case .toolsCall:
      let call: ToolsCallParameters
      do {
        call = try JSONDecoder().decode(ToolsCallParameters.self, from: body)
      } catch {
        return rpc(
          id,
          error: RPCError(
            code: -32_602,
            message:
              #"tools/call: \#(placeNotRead(error)): params is {"name": a tool tools/list names, "arguments": an "#
              + "object whose each value is a string, a number, true or false}"))
      }
      guard let tool = tool(named: call.params.name) else {
        return rpc(
          id,
          error: RPCError(
            code: -32_602,
            message: "no tool is named \(call.params.name): tools/list names them"))
      }
      let answer = await self.call(
        tool, call.params.arguments?.arguments ?? Arguments([]), token: token)
      return rpc(
        id,
        result: CallResult(
          content: [.init(text: String(decoding: answer.body, as: UTF8.self))],
          isError: !(200..<300).contains(Int(answer.status.code))))
    }
  }

  func rpc(_ id: RPCID?, result: some Encodable) -> Response {
    jsonResponse(.ok, encoded(RPCReply(id: id, result: .success(result))))
  }

  func rpc(_ id: RPCID?, error: RPCError) -> Response {
    jsonResponse(.ok, encoded(RPCReply<Empty>(id: id, result: .failure(error))))
  }
}

/// A JSON-RPC answer: its id, null when the request's could not be read, and a result or an error.
struct RPCReply<Answer: Encodable>: Encodable {
  var id: RPCID?
  var result: Result<Answer, RPCError>

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: AnyKey.self)
    try container.encode("2.0", forKey: AnyKey(stringValue: "jsonrpc"))
    try container.encode(id, forKey: AnyKey(stringValue: "id"))
    switch result {
    case .success(let answer): try container.encode(answer, forKey: AnyKey(stringValue: "result"))
    case .failure(let error): try container.encode(error, forKey: AnyKey(stringValue: "error"))
    }
  }
}

struct Empty: Encodable {}

struct InitializeResult: Encodable {
  struct Capabilities: Encodable {
    var tools = Empty()
  }
  struct ServerInfo: Encodable {
    var name: String
    var version: String
  }
  var protocolVersion: String
  var capabilities = Capabilities()
  var serverInfo: ServerInfo
  var instructions: String
}

struct ToolsList: Encodable {
  struct Entry: Encodable {
    struct Schema: Encodable {
      var type = "object"
      var properties: Properties
      var required: [String]
    }
    /// The parameters by name, in the table's order.
    struct Properties: Encodable {
      var parameters: [Parameter]

      func encode(to encoder: any Encoder) throws {
        struct Property: Encodable {
          var type: String
          var description: String
        }
        var container = encoder.container(keyedBy: AnyKey.self)
        for parameter in parameters {
          let type =
            switch parameter.kind {
            case .text: "string"
            case .integer: "integer"
            case .flag: "boolean"
            }
          try container.encode(
            Property(type: type, description: parameter.help),
            forKey: AnyKey(stringValue: parameter.name))
        }
      }
    }
    var name: String
    var description: String
    var inputSchema: Schema

    init(_ tool: Tool) {
      name = tool.name.rawValue
      description = tool.description
      inputSchema = Schema(
        properties: Properties(parameters: tool.parameters),
        required: tool.parameters.filter(\.isRequired).map(\.name))
    }
  }
  var tools: [Entry]
}

struct CallResult: Encodable {
  struct Content: Encodable {
    var type = "text"
    var text: String
  }
  var content: [Content]
  var isError: Bool
}
