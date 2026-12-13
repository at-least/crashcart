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

struct RPCEnvelope: Decodable {
  var id: RPCID?
  var method: String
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
  func mcp(_ request: Request) async throws -> Response {
    let token = try await token(request, scope: .agent)
    let body: Data
    do {
      body = Data(try await request.body.collect(upTo: 1 << 20).readableBytesView)
    } catch is NIOTooManyBytesError {
      throw APIError(status: .badRequest, code: .invalid, detail: "an MCP request is at most 1 MiB")
    }
    let envelope: RPCEnvelope
    do {
      envelope = try JSONDecoder().decode(RPCEnvelope.self, from: body)
    } catch {
      return rpc(nil, error: RPCError(code: -32_700, message: "parse error: \(error)"))
    }
    guard let id = envelope.id else {
      return Response(status: .accepted)
    }
    switch envelope.method {
    case "initialize":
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
          serverInfo: .init(name: "crashcart", version: version), instructions: instructions))
    case "ping":
      return rpc(id, result: Empty())
    case "tools/list":
      return rpc(id, result: ToolsList(tools: tools.map(ToolsList.Entry.init)))
    case "tools/call":
      let call: ToolsCallParameters
      do {
        call = try JSONDecoder().decode(ToolsCallParameters.self, from: body)
      } catch {
        return rpc(id, error: RPCError(code: -32_602, message: "tools/call: \(error)"))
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
    default:
      return rpc(
        id, error: RPCError(code: -32_601, message: "method not found: \(envelope.method)"))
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
