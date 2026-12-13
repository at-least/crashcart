public import Budget

/// The id R8 names one build's mapping by: its header's `# pg_map_id: <id>`, and `r8-map-id-<id>`, the source file R8
/// writes into every class it processes.
public struct MapID: RawRepresentable, Hashable, Sendable {
  public var rawValue: String

  public init?(rawValue: String) {
    guard !rawValue.isEmpty, rawValue.utf8.allSatisfy(isLowerHex) else {
      return nil
    }
    self.rawValue = rawValue
  }

  /// The id a mapping's header names: the `#` lines before its first class. Nil for ProGuard's mapping, which has
  /// none.
  public init?(mapping data: some Collection<UInt8>, budget: inout WorkBudget) throws(TooMuchWork) {
    var rest = data[...]
    while !rest.isEmpty {
      try budget.step()
      let end = rest.firstIndex(of: UInt8(ascii: "\n")) ?? rest.endIndex
      try budget.step(rest.distance(from: rest.startIndex, to: end))
      let text = String(decoding: rest[..<end], as: UTF8.self).trimmingWhitespace
      guard text.hasPrefix("#") else {
        return nil
      }
      let key = "# pg_map_id:"
      if text.hasPrefix(key) {
        self.init(rawValue: String(text.dropFirst(key.count)).trimmingWhitespace)
        return
      }
      rest = end == rest.endIndex ? rest[end...] : rest[rest.index(after: end)...]
    }
    return nil
  }

  /// The id a frame's file name carries; nil for any other file name.
  public init?(sourceFile: String) {
    let prefix = "r8-map-id-"
    guard sourceFile.hasPrefix(prefix) else {
      return nil
    }
    self.init(rawValue: String(sourceFile.dropFirst(prefix.count)))
  }
}

private func isLowerHex(_ byte: UInt8) -> Bool {
  (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
}

extension String {
  fileprivate var trimmingWhitespace: String {
    let isSpace: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\r" }
    return String(drop(while: isSpace).reversed().drop(while: isSpace).reversed())
  }
}
