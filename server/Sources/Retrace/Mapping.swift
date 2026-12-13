// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; BSD-3-Clause (THIRD_PARTY_NOTICES.md).

public import Budget
import Foundation

// Kept on purpose, as the upstream parser reads a file: an unreadable line is skipped, text after a class line's ':'
// is the next record, and bytes are read, not Characters, so "\r\n" is two newlines.

/// A name is its UTF-8 bytes, compared byte for byte as retrace compares Java strings: String's == would take a name
/// written two Unicode ways for one name.
public struct Mapping: Sendable {
  var classes: ClassTable

  public init(parsing data: some Collection<UInt8>, budget: inout WorkBudget) throws(TooMuchWork) {
    classes = try Self.classes(
      of: try entries(in: Cursor(rest: ArraySlice(data)), budget: &budget), budget: &budget)
  }

  private static func classes(of entries: [Entry], budget: inout WorkBudget) throws(TooMuchWork)
    -> ClassTable
  {
    var classes: ClassTable = [:]
    // lookup: read by original class name
    var classFacts: [[UInt8]: ClassFacts] = [:]
    // lookup: read by method key
    var methodFacts: [MethodKey: MethodFacts] = [:]
    var current: (obfuscated: [UInt8], original: [UInt8])?
    for entry in entries {
      try budget.step()
      switch entry.line {
      case .class(let original, let obfuscated):
        classes[obfuscated, default: MappedClass(original: original, sourceFile: nil, members: [:])]
          .original = original
        var facts = ClassFacts(sourceFile: nil, isSynthesized: false)
        for header in entry.headers {
          try budget.step()
          switch header {
          case .sourceFile(let fileName):
            facts.sourceFile = Array(fileName.utf8)
          case .synthesized:
            facts.isSynthesized = true
          case .other, .outline, .outlineCallsite, .rewriteFrame:
            break
          }
        }
        classFacts[original] = facts
        current = (obfuscated, original)
      case .method(let method):
        guard let current else {
          // a member before any class empties the whole mapping, as the upstream parser gives up there
          return [:]
        }
        let key = MethodKey(
          className: method.originalClass ?? current.original, name: method.name,
          arguments: method.arguments)
        var facts = methodFacts[key] ?? MethodFacts(isSynthesized: false, isOutline: false)
        var member = Member(
          key: key, originalClass: method.originalClass, minified: method.minified,
          original: method.original, file: nil, isSynthesized: false, isOutline: false,
          outlineCallsites: [:], rewriteRules: [])
        for header in entry.headers {
          try budget.step()
          switch header {
          case .synthesized:
            facts.isSynthesized = true
          case .outline:
            facts.isOutline = true
          case .rewriteFrame(let conditions, let actions):
            if let rule = RewriteRule(conditions: conditions, actions: actions) {
              member.rewriteRules.append(rule)
            }
          case .outlineCallsite(let positions):
            // lookup: read by outline position
            var lines: [Int: Int] = [:]
            for (position, line) in positions {
              try budget.step()
              if let position = decimal(position.utf8) {
                // wraps past Int.max, as the upstream's cast does, rather than dropping the position
                lines[position] = Int(truncatingIfNeeded: line)
              }
            }
            if !lines.isEmpty {
              member.outlineCallsites = lines
            }
          case .other, .sourceFile:
            break
          }
        }
        methodFacts[key] = facts
        classes[current.obfuscated]?.members[method.obfuscated, default: []].append(member)
      }
    }

    // a member's file, synthesized and outline flags come from headers anywhere in the file, so they are set last
    return classes.mapValues { mapped in
      var mapped = mapped
      mapped.sourceFile = classFacts[mapped.original]?.sourceFile
      mapped.members = mapped.members.mapValues { members in
        members.map { member in
          var member = member
          let classFacts = classFacts[member.key.className]
          let facts = methodFacts[member.key]
          member.file = classFacts?.sourceFile
          member.isSynthesized =
            (facts?.isSynthesized ?? false) || (classFacts?.isSynthesized ?? false)
          member.isOutline = facts?.isOutline ?? false
          return member
        }
      }
      return mapped
    }
  }
}

// lookup: read by a frame's obfuscated class name
typealias ClassTable = [[UInt8]: MappedClass]

struct MappedClass: Sendable {
  var original: [UInt8]
  var sourceFile: [UInt8]?
  /// Each name's members in file order.
  // lookup: read by a frame's obfuscated method name
  var members: [[UInt8]: [Member]]
}

struct Member: Sendable {
  var key: MethodKey
  /// nil: the frame's own class.
  var originalClass: [UInt8]?
  var minified: MinifiedLines
  /// One line where the mapping gives one.
  var original: ClosedRange<Int>?
  var file: [UInt8]?
  var isSynthesized: Bool
  var isOutline: Bool
  // lookup: read by outline position
  var outlineCallsites: [Int: Int]
  var rewriteRules: [RewriteRule]
}

/// An entry with no lines, or 0:0, stands for every line, and retrace answers each of the two its own way.
enum MinifiedLines: Equatable, Sendable {
  case unwritten
  case zero
  case lines(ClosedRange<Int>)

  var lines: ClosedRange<Int>? {
    if case .lines(let lines) = self {
      return lines
    }
    return nil
  }
}

struct MethodKey: Hashable, Sendable {
  var className: [UInt8]
  var name: [UInt8]
  var arguments: [UInt8]
}

private struct MethodFacts {
  var isSynthesized: Bool
  var isOutline: Bool
}

private struct ClassFacts {
  var sourceFile: [UInt8]?
  var isSynthesized: Bool
}

struct RewriteRule: Sendable {
  enum Condition: Sendable {
    case throwsException(descriptor: [UInt8])
    /// Never matches.
    case unknown
  }

  var conditions: [Condition]
  /// Actions other than removeInnerFrames are ignored.
  var framesRemoved: Int

  init?(conditions: [String], actions: [String]) {
    if conditions.isEmpty || actions.isEmpty {
      return nil
    }
    self.conditions = []
    framesRemoved = 0
    // bounded: the header's own conditions, whose bytes entries(in:) drew
    for condition in conditions {
      let condition = Array(condition.trimmingCharacters(in: .whitespacesAndNewlines).utf8)[...]
      if condition.isEmpty {
        return nil
      }
      if let descriptor = condition.between(prefix: "throws(", suffix: ")") {
        guard !descriptor.isEmpty else {
          return nil
        }
        self.conditions.append(.throwsException(descriptor: Array(descriptor)))
      } else if condition.starts(with: "throws(".utf8) {
        return nil
      } else {
        self.conditions.append(.unknown)
      }
    }
    // bounded: the header's own actions, whose bytes entries(in:) drew
    for action in actions {
      let action = Array(action.trimmingCharacters(in: .whitespacesAndNewlines).utf8)[...]
      if action.isEmpty {
        return nil
      }
      if action.starts(with: "removeInnerFrames(".utf8) {
        guard let count = action.between(prefix: "removeInnerFrames(", suffix: ")").flatMap(decimal)
        else {
          return nil
        }
        // saturates: a sum past Int.max removes every frame instead of trapping
        let (sum, overflow) = framesRemoved.addingReportingOverflow(count)
        framesRemoved = overflow ? .max : sum
      }
    }
  }
}

extension ArraySlice<UInt8> {
  fileprivate func between(prefix: String, suffix: String) -> ArraySlice<UInt8>? {
    guard starts(with: prefix.utf8), count >= prefix.utf8.count + suffix.utf8.count,
      reversed().starts(with: suffix.utf8.reversed())
    else {
      return nil
    }
    return dropFirst(prefix.utf8.count).dropLast(suffix.utf8.count)
  }
}

/// Digits alone: Int(_:) would take a sign.
func decimal(_ digits: some Collection<UInt8>) -> Int? {
  guard !digits.isEmpty else {
    return nil
  }
  var value = 0
  // bounded: digits whose bytes the caller drew
  for digit in digits {
    guard isDigit(digit) else {
      return nil
    }
    let (times10, overflow) = value.multipliedReportingOverflow(by: 10)
    let (sum, overflowSum) = times10.addingReportingOverflow(Int(digit - UInt8(ascii: "0")))
    if overflow || overflowSum {
      return nil
    }
    value = sum
  }
  return value
}

private struct Entry {
  enum Line {
    case `class`(original: [UInt8], obfuscated: [UInt8])
    case method(MethodLine)
  }

  var line: Line
  /// The R8 headers written right after it.
  var headers: [R8Header]
}

private enum Record {
  case `class`(original: [UInt8], obfuscated: [UInt8])
  case method(MethodLine)
  case r8(R8Header)
  /// A field or a comment: nothing retrace reads, but an R8 header after it belongs to neither.
  case ignored
}

private struct MethodLine {
  var name: [UInt8]
  var obfuscated: [UInt8]
  var originalClass: [UInt8]?
  var arguments: [UInt8]
  var minified: MinifiedLines
  var original: ClosedRange<Int>?
}

/// Draws a step for each byte the records take.
private func entries(in cursor: Cursor, budget: inout WorkBudget) throws(TooMuchWork) -> [Entry] {
  var cursor = cursor
  var entries: [Entry] = []
  var takesHeaders = false
  let decoder = JSONDecoder()
  var drawnUpTo = cursor.rest.count
  while true {
    try budget.step(1 + drawnUpTo - cursor.rest.count)
    drawnUpTo = cursor.rest.count
    cursor.skip(while: isNewline)
    if cursor.rest.isEmpty {
      return entries
    }
    var line = cursor
    guard let record = record(&line, decoder: decoder) else {
      cursor.skipLine()
      continue
    }
    cursor = line
    switch record {
    case .class(let original, let obfuscated):
      entries.append(Entry(line: .class(original: original, obfuscated: obfuscated), headers: []))
      takesHeaders = true
    case .method(let method):
      entries.append(Entry(line: .method(method), headers: []))
      takesHeaders = true
    case .r8(let header):
      if takesHeaders {
        entries[entries.count - 1].headers.append(header)
      }
    case .ignored:
      takesHeaders = false
    }
  }
}

private func record(_ cursor: inout Cursor, decoder: JSONDecoder) -> Record? {
  var comment = cursor
  comment.skip(while: isASCIISpace)
  if comment.skip("#") {
    comment.skip(while: isASCIISpace)
    cursor = comment
    return cursor.rest.first == UInt8(ascii: "{")
      ? r8Header(&cursor, decoder: decoder) : header(&cursor)
  }
  if let first = cursor.rest.first, first == UInt8(ascii: " ") || first == UInt8(ascii: "\t") {
    return member(&cursor)
  }
  return classLine(&cursor)
}

private func header(_ cursor: inout Cursor) -> Record? {
  guard cursor.text(until: { $0 == UInt8(ascii: ":") || isNewline($0) }) != nil else {
    return nil
  }
  if cursor.skip(":"), cursor.text(until: isNewline) == nil {
    return nil
  }
  return .ignored
}

private func r8Header(_ cursor: inout Cursor, decoder: JSONDecoder) -> Record? {
  guard let json = cursor.text(until: isNewline),
    let header = try? decoder.decode(R8Header.self, from: Data(json))
  else {
    return nil
  }
  return .r8(header)
}

/// `[start:end:]type name[(arguments)[:originalStart[:originalEnd]]] -> obfuscated`, a method where it has arguments.
private func member(_ cursor: inout Cursor) -> Record? {
  cursor.skip(while: isASCIISpace)
  var minified = MinifiedLines.unwritten
  if let start = cursor.number() {
    guard cursor.skip(":"), let end = cursor.number(), cursor.skip(":") else {
      return nil
    }
    minified = start == 0 && end == 0 ? .zero : .lines(min(start, end)...max(start, end))
  }
  guard cursor.textOnLine(until: { $0 == UInt8(ascii: " ") }) != nil, cursor.skip(" "),
    let qualifiedName = cursor.textOnLine(until: {
      $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "(")
    })
  else {
    return nil
  }
  guard cursor.skip("(") else {
    guard cursor.skip(" -> "), cursor.text(until: isNewline) != nil else {
      return nil
    }
    return .ignored
  }
  guard let arguments = cursor.textOnLine(until: { $0 == UInt8(ascii: ")") }), cursor.skip(")")
  else {
    return nil
  }
  var original: ClosedRange<Int>?
  switch minified {
  case .lines(let lines):
    original = lines
  case .zero:
    original = 0...0
  case .unwritten:
    break
  }
  if cursor.skip(":") {
    guard let start = cursor.number() else {
      return nil
    }
    var end = start
    if cursor.skip(":") {
      guard let written = cursor.number() else {
        return nil
      }
      end = written
    }
    original = min(start, end)...max(start, end)
  }
  guard cursor.skip(" -> "), let obfuscated = cursor.text(until: isNewline) else {
    return nil
  }
  let dot = qualifiedName.lastIndex(of: UInt8(ascii: "."))
  return .method(
    MethodLine(
      name: dot.map { Array(qualifiedName[($0 + 1)...]) } ?? qualifiedName, obfuscated: obfuscated,
      originalClass: dot.map { Array(qualifiedName[..<$0]) }, arguments: arguments,
      minified: minified, original: original))
}

/// `original -> obfuscated:`; what follows the colon is read as the next record.
private func classLine(_ cursor: inout Cursor) -> Record? {
  guard let original = cursor.textOnLine(until: { $0 == UInt8(ascii: " ") }), cursor.skip(" -> "),
    let obfuscated = cursor.textOnLine(until: { $0 == UInt8(ascii: ":") }), cursor.skip(":")
  else {
    return nil
  }
  return .class(original: original, obfuscated: obfuscated)
}

private func isNewline(_ byte: UInt8) -> Bool {
  byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n")
}

/// Leaves \v, which the upstream parser does not count as whitespace.
private func isASCIISpace(_ byte: UInt8) -> Bool {
  byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == 0x0C || isNewline(byte)
}

private func isDigit(_ byte: UInt8) -> Bool {
  byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
}

private struct Cursor {
  var rest: ArraySlice<UInt8>

  mutating func skip(while predicate: (UInt8) -> Bool) {
    rest = rest.drop(while: predicate)
  }

  mutating func skip(_ literal: String) -> Bool {
    guard rest.starts(with: literal.utf8) else {
      return false
    }
    rest = rest.dropFirst(literal.utf8.count)
    return true
  }

  mutating func skipLine() {
    rest = rest.firstIndex(where: isNewline).map { rest[($0 + 1)...] } ?? rest[rest.endIndex...]
  }

  /// The bytes up to the first `stop` or the end, if they are UTF-8.
  mutating func text(until stop: (UInt8) -> Bool) -> [UInt8]? {
    let end = rest.firstIndex(where: stop) ?? rest.endIndex
    let text = rest[..<end]
    guard String(validating: text, as: UTF8.self) != nil else {
      return nil
    }
    rest = rest[end...]
    return Array(text)
  }

  /// As `text(until:)`, nil where a newline comes before `stop`.
  mutating func textOnLine(until stop: (UInt8) -> Bool) -> [UInt8]? {
    guard let text = text(until: { isNewline($0) || stop($0) }),
      !(rest.first.map(isNewline) ?? false)
    else {
      return nil
    }
    return text
  }

  mutating func number() -> Int? {
    let end = rest.firstIndex(where: { !isDigit($0) }) ?? rest.endIndex
    guard let value = decimal(rest[..<end]) else {
      return nil
    }
    rest = rest[end...]
    return value
  }
}

private enum R8Header: Decodable {
  case other
  case sourceFile(String)
  case synthesized
  case outline
  // lookup: read into a table by position
  case outlineCallsite([String: UInt64])
  case rewriteFrame(conditions: [String], actions: [String])

  private struct Key: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }

  /// The variant named by "id" needs its own fields, null standing for empty, and ignores others; an unknown id is other;
  /// a repeated key takes its first, a position may be written 1.0 or 1e2, and a lone surrogate fails the header.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    func field<T: Decodable>(_ name: String, empty: T) throws -> T {
      let key = Key(stringValue: name)
      // decodeNil throws for an absent key, which fails the header
      return try container.decodeNil(forKey: key) ? empty : container.decode(T.self, forKey: key)
    }
    switch try field("id", empty: "") {
    case "sourceFile":
      self = .sourceFile(try field("fileName", empty: ""))
    case "com.android.tools.r8.synthesized":
      self = .synthesized
    case "com.android.tools.r8.outline":
      self = .outline
    case "com.android.tools.r8.outlineCallsite":
      // lookup: read into a table by position
      let positions = try field("positions", empty: [String: UInt64]())
      if container.contains(Key(stringValue: "outline")) {
        _ = try field("outline", empty: "")
      }
      self = .outlineCallsite(positions)
    case "com.android.tools.r8.rewriteFrame":
      self = .rewriteFrame(
        conditions: try field("conditions", empty: [String]()),
        actions: try field("actions", empty: [String]()))
    default:
      self = .other
    }
  }
}
