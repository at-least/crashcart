public import DebugInfo

public struct Answer: Sendable {
  public let address: UInt64
  public var functions: [String]
}

public struct AnswersError: Error, CustomStringConvertible {
  public let description: String

  public init(description: String) {
    self.description = description
  }
}

public func parseAnswers(_ text: String) throws(AnswersError) -> [Answer] {
  var out: [Answer] = []
  var body = text[...]
  if body.hasSuffix("\n") {
    body.removeLast()
  }
  for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
    if line.hasPrefix("#") {
      continue
    }
    if line.hasPrefix("\t") {
      guard !out.isEmpty else {
        throw AnswersError(description: "a function before any address: \(line)")
      }
      out[out.count - 1].functions.append(String(line.dropFirst()))
      continue
    }
    let hex = line.hasPrefix("0x")
    guard let address = UInt64(hex ? line.dropFirst(2) : line, radix: hex ? 16 : 10) else {
      throw AnswersError(description: "no address: \(line)")
    }
    out.append(Answer(address: address, functions: []))
  }
  return out
}

public enum Judgement: Equatable, Sendable {
  case same
  case known(reason: String)
  case differs(kind: String)
}

public func llvmSymbolizerFrames(_ locations: [Location]) -> [String] {
  locations.map { "\($0.function ?? "??")\t\($0.path ?? "??"):\($0.line ?? 0)" }
}

public func judgeAgainstLLVMSymbolizer(
  _ locations: [Location], want: [String], at offset: UInt64, in file: SymbolFile
) -> Judgement {
  let got = llvmSymbolizerFrames(locations)
  if got == want {
    return .same
  }
  if got.count == want.count {
    // lookup: joined sorted
    var reasons: Set<String> = []
    for (g, w) in zip(got, want) where g != w {
      guard
        let frameReasons = llvmSymbolizerFrameDifference(got: Frame(g), want: Frame(w), in: file)
      else {
        return .differs(kind: kind(got: got, want: want))
      }
      reasons.formUnion(frameReasons)
    }
    return .known(reason: reasons.sorted().joined(separator: ", "))
  }
  // padding has no symbol of its own: at a symbol's first byte no answer is a miss
  let wantFunction = want.first.map { String(Frame($0).function) }
  if got.isEmpty && file.hasDebugInfo && want.count == 1
    && wantFunction.flatMap(file.symbolAddress(named:)) != offset
  {
    // llvm-symbolizer names the symbol before the padding where the debug info says a function has ended
    if want[0].hasSuffix("\t??:0") {
      return .known(reason: "padding after a function")
    }
    // an object file's padding has no symbol, and llvm-symbolizer runs the row before it on to the next row
    if file.isRelocatable && want[0].hasPrefix("??\t") {
      return .known(reason: "padding after an object file's function")
    }
  }
  return .differs(kind: kind(got: got, want: want))
}

private struct Frame {
  var function: Substring
  var path: Substring
  var line: Substring

  init(_ text: String) {
    let parts = text.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
    function = parts[0]
    let place = parts.count > 1 ? parts[1] : ""
    let colon = place.lastIndex(of: ":") ?? place.endIndex
    path = place[..<colon]
    line = place[colon...].dropFirst()
  }
}

private func llvmSymbolizerFrameDifference(got: Frame, want: Frame, in file: SymbolFile)
  -> [String]?
{
  guard got.line == want.line else {
    return nil
  }
  var reasons: [String] = []
  if got.function != want.function {
    func base(_ name: Substring) -> String {
      String(name).replacing("C1E", with: "C2E").replacing("D1E", with: "D2E")
    }
    if base(got.function) == base(want.function) {
      reasons.append("a constructor's or destructor's other name")
    } else if let address = file.symbolAddress(named: String(got.function)),
      file.symbolAddress(named: String(want.function)) == address
    {
      reasons.append("another name of a body several symbols share")
    } else {
      return nil
    }
  }
  if got.path != want.path {
    if want.path.hasSuffix("/" + got.path) && got.path.hasPrefix("<") && got.path.hasSuffix(">") {
      reasons.append("the unit's directory before a file that is no path (<compiler-generated>)")
    } else if lexicallyCleaned(want.path) == got.path {
      reasons.append("a path's . and .. left as the debug info writes them")
    } else if got.path == "??" && got.line == "0" && !want.path.contains("/") {
      // what no debug info covers, llvm-symbolizer places in the symbol table's STT_FILE
      reasons.append("the symbol table's source file of a function without debug info")
    } else {
      return nil
    }
  }
  return reasons
}

// written apart from DebugInfo's cleaning, so a fault in that shows here
private func lexicallyCleaned(_ path: Substring) -> Substring {
  var elements: [Substring] = []
  for element in path.split(separator: "/", omittingEmptySubsequences: true) {
    if element == "." {
      continue
    }
    if element == "..", let last = elements.last, last != ".." {
      elements.removeLast()
    } else if element != ".." || !path.hasPrefix("/") || !elements.isEmpty {
      elements.append(element)
    }
  }
  let joined = elements.joined(separator: "/")
  return Substring(path.hasPrefix("/") ? "/" + joined : joined)
}

nonisolated(unsafe) private let atosLine = /^(.*) \(in [^)]*\)(?: \((.*):(\d+)\)| \+ \d+)$/
  .matchingSemantics(.unicodeScalar)

public func judgeAgainstAtos(_ locations: [Location], want lines: [String]) throws(AnswersError)
  -> Judgement
{
  let got = locations.map {
    "\(($0.function ?? "??").replacing("> >", with: ">>"))\t\(baseName($0.path ?? "")):\($0.line ?? 0)"
  }
  var want: [String] = []
  for line in lines {
    guard let match = unsafe line.wholeMatch(of: atosLine) else {
      throw AnswersError(description: "no line of atos: \(line)")
    }
    let source = match.2.map(String.init) ?? ""
    want.append(
      "\(match.1)\t\(source.isEmpty ? "." : baseName(source)):\(source.isEmpty ? "0" : String(match.3 ?? ""))"
    )
  }
  if got == want {
    return .same
  }
  // atos answers from no symbol where the symbol table and the DWARF both name the function
  if !got.isEmpty && want.count == 1 && want[0].hasPrefix("<deduplicated_symbol>\t") {
    return .known(
      reason: "a function the linker deduplicated, which atos calls <deduplicated_symbol>")
  }
  guard got.count == want.count else {
    return .differs(kind: kind(got: got, want: want))
  }
  // lookup: joined sorted
  var reasons: Set<String> = []
  for (g, w) in zip(got, want) where g != w {
    let gotFrame = Frame(g)
    let wantFrame = Frame(w)
    guard gotFrame.path == wantFrame.path && gotFrame.line == wantFrame.line else {
      return .differs(kind: kind(got: got, want: want))
    }
    guard gotFrame.function.contains("<") && wantFrame.function.hasSuffix(" " + gotFrame.function)
    else {
      return .differs(kind: kind(got: got, want: want))
    }
    // a frame's function leaves out the return type atos prints for a template function
    reasons.insert("a template function's return type")
  }
  return .known(reason: reasons.sorted().joined(separator: ", "))
}

private func kind(got: [String], want: [String]) -> String {
  if got.isEmpty {
    return "no answer where the tool names a function"
  }
  if want.isEmpty {
    return "an answer where the tool names none"
  }
  if got.count != want.count {
    return "another number of inlined frames"
  }
  for (g, w) in zip(got, want) where g != w {
    let gotFrame = Frame(g)
    let wantFrame = Frame(w)
    if gotFrame.function != wantFrame.function {
      return "another function"
    }
    return gotFrame.path != wantFrame.path ? "another file" : "another line"
  }
  return "the same frames"
}

public func baseName(_ path: String) -> String {
  var path = path[...]
  while path.count > 1 && path.hasSuffix("/") {
    path.removeLast()
  }
  if path.isEmpty {
    return "."
  }
  if let slash = path.lastIndex(of: "/"), path != "/" {
    return String(path[path.index(after: slash)...])
  }
  return String(path)
}
