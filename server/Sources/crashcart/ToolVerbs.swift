import CrashcartWire
import Foundation
import Outbound
import Tools

/// Runs `crashcart <tool> --<parameter> <value> …`: the request the table makes, sent to CRASHCART_URL. Prints the
/// answer and exits 0, or prints the refusal and exits 2 for the call's mistake (a 4xx), 1 for the server's.
func runTool(_ tool: Tool, _ arguments: [String], settings: Settings) async -> Int32 {
  if arguments == ["--help"] || arguments == ["-h"] {
    print(usage(of: tool))
    return 0
  }
  let given: Arguments
  switch parse(arguments, for: tool) {
  case .success(let parsed): given = parsed
  case .failure(let mistake):
    FileHandle.standardError.write(
      Data("crashcart \(tool.name.rawValue): \(mistake.words)\n\n\(usage(of: tool))\n".utf8))
    return 2
  }
  guard let base = settings.crashcartURL, var url = URLComponents(string: base + tool.path) else {
    FileHandle.standardError.write(
      Data("crashcart: CRASHCART_URL is required: the address of crashcart's server\n".utf8))
    return 2
  }
  guard let token = settings.crashcartToken else {
    FileHandle.standardError.write(
      Data(
        "crashcart: CRASHCART_TOKEN is required: an agent token (crashcart token create <name>)\n"
          .utf8))
    return 2
  }
  // a verb's arguments are its body, so a long text is refused in the tool table's words and not by a URL's length
  var body: Data?
  if tool.method == .post {
    do {
      body = try OneRPCWire.encoder.encode(given)
    } catch {
      preconditionFailure("an object of strings always encodes: \(error)")
    }
  } else {
    url.queryItems = given.all.isEmpty ? nil : given.queryItems
  }
  guard let target = url.url else {
    FileHandle.standardError.write(Data("crashcart: CRASHCART_URL \(base) is not a URL\n".utf8))
    return 2
  }
  let response: OutboundResponse
  do {
    response = try await send(
      OutboundRequest(
        method: tool.method == .post ? .post : .get, url: target,
        headers: [(name: "Authorization", value: "Bearer \(token)")], body: body))
  } catch {
    FileHandle.standardError.write(Data("crashcart: \(error)\n".utf8))
    return 1
  }
  if (300..<400).contains(response.status) {
    FileHandle.standardError.write(
      Data(
        ("crashcart: \(target.absoluteString) answered \(response.status), a redirect to "
          + "\(response.header("Location") ?? "another address"), which is not followed: set CRASHCART_URL to "
          + "the address crashcart itself answers at\n").utf8))
    return 1
  }
  FileHandle.standardOutput.write(response.body + Data("\n".utf8))
  switch response.status {
  case 200..<300: return 0
  case 400..<500: return 2
  default: return 1
  }
}

/// `--name value`, `--name=value`, and `--flag` for a flag; a name the tool does not take is sent on, for the server
/// to refuse in the one error shape.
func parse(_ arguments: [String], for tool: Tool) -> Result<Arguments, Mistake> {
  var parsed: [Arguments.Argument] = []
  var rest = arguments[...]
  while let word = rest.popFirst() {
    guard word.hasPrefix("--"), word.count > 2 else {
      return .failure(
        Mistake(words: "\(word) is not --<parameter>: the tool takes no positional argument"))
    }
    let name = String(word.dropFirst(2))
    if let equals = name.firstIndex(of: "=") {
      parsed.append(
        .init(name: String(name[..<equals]), value: String(name[name.index(after: equals)...])))
    } else if tool.parameter(named: name)?.kind == .flag {
      parsed.append(.init(name: name, value: "true"))
    } else if let value = rest.popFirst() {
      parsed.append(.init(name: name, value: value))
    } else {
      return .failure(Mistake(words: "--\(name) takes a value"))
    }
  }
  return .success(Arguments(parsed))
}

func usage(of tool: Tool) -> String {
  var lines = [
    "usage: crashcart \(tool.name.rawValue)"
      + tool.parameters.map { parameter in
        let word =
          parameter.kind == .flag
          ? "--\(parameter.name)" : "--\(parameter.name) <\(parameter.name)>"
        return parameter.isRequired ? " \(word)" : " [\(word)]"
      }.joined()
  ]
  lines.append("")
  lines.append(tool.description)
  for parameter in tool.parameters {
    lines.append(
      "  --\(parameter.name)  \(parameter.help)\(parameter.isRequired ? " (required)" : "")")
  }
  return lines.joined(separator: "\n")
}
