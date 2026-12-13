// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; BSD-3-Clause (THIRD_PARTY_NOTICES.md).

import Budget

/// R8's catch-all range 0:65535 bounds a span; a wider one is malformed and maps to a single line.
private let maxSpanExpansion = 65535
/// The most frames one obfuscated frame becomes: a mapping of many members over a wide span would make billions.
let maxFramesPerFrame = 1_024

/// A line here may be 0 or below after an outline's callsite; only `OriginalFrame` drops such a line.
struct Lookup {
  var className: [UInt8]
  var method: [UInt8]
  var line: Int?
}

struct MappedFrame {
  var className: [UInt8]
  var method: [UInt8]
  var file: [UInt8]
  var line: Int?
  var isSynthesized: Bool

  var original: OriginalFrame {
    OriginalFrame(
      className: String(decoding: className, as: UTF8.self),
      method: String(decoding: method, as: UTF8.self), file: String(decoding: file, as: UTF8.self),
      line: line.flatMap { $0 > 0 ? $0 : nil })
  }
}

enum Answer {
  case outline
  case unknown
  case known([MappedFrame])
}

extension Mapping {
  /// `rewritingFor`: the thrown class's descriptor while rewrite rules apply; `outlinePosition`: what an outline frame
  /// leaves for the next frame. Draws a step for each member of the method's name, each of which it weighs.
  func remap(
    _ frame: Lookup, rewritingFor thrownDescriptor: [UInt8]?, outlinePosition: inout Int?,
    budget: inout WorkBudget
  ) throws(TooMuchWork) -> Answer {
    if classes[frame.className]?.members[frame.method]?.first?.isOutline == true {
      outlinePosition = frame.line ?? 0
      return .outline
    }
    var frame = frame
    if let position = outlinePosition {
      outlinePosition = nil
      if let line = try callsiteLine(of: frame, position: position, budget: &budget) {
        frame.line = line
      }
    }
    guard let mapped = classes[frame.className] else {
      return .unknown
    }
    let members = mapped.members[frame.method] ?? []
    try budget.step(members.count)
    frame.className = mapped.original
    if members.isEmpty {
      return .known([mapped.classOnlyFrame(frame)])
    }
    let covering = members.filter { $0.covers(frame.line ?? 0) }
    let removed =
      thrownDescriptor.map { thrown in
        // bounded: the covering members' rewrite rules, each drawn when the mapping was parsed
        covering.lazy.flatMap(\.rewriteRules).filter { $0.matches(thrown: thrown) }.reduce(0) {
          let (sum, overflow) = $0.addingReportingOverflow($1.framesRemoved)
          return overflow ? .max : sum
        }
      } ?? 0
    let frames = Array(
      try mapped.frames(frame, members: members, budget: &budget).dropFirst(removed))
    if frames.isEmpty && covering.isEmpty {
      return .unknown
    }
    return .known(frames)
  }

  private func callsiteLine(of frame: Lookup, position: Int, budget: inout WorkBudget)
    throws(TooMuchWork) -> Int?
  {
    for member in classes[frame.className]?.members[frame.method] ?? [] {
      try budget.step()
      if member.covers(frame.line ?? 0), let line = member.outlineCallsites[position] {
        return line
      }
    }
    return nil
  }
}

extension Member {
  func covers(_ line: Int) -> Bool {
    minified.lines.map { $0.contains(line) } ?? true
  }
}

extension RewriteRule {
  func matches(thrown descriptor: [UInt8]) -> Bool {
    conditions.allSatisfy { condition in
      switch condition {
      case .throwsException(let thrown):
        thrown == descriptor
      case .unknown:
        false
      }
    }
  }
}

func descriptor(ofClass className: [UInt8]) -> [UInt8] {
  Array("L".utf8) + className.map { $0 == UInt8(ascii: ".") ? UInt8(ascii: "/") : $0 }
    + Array(";".utf8)
}

private func dollarSegments(of className: [UInt8]) -> [ArraySlice<UInt8>] {
  let simpleName =
    className.lastIndex(of: UInt8(ascii: ".")).map { className[($0 + 1)...] } ?? className[...]
  return simpleName.split(separator: UInt8(ascii: "$"), omittingEmptySubsequences: false)
}

private func outerClassName(of className: [UInt8]) -> [UInt8] {
  dollarSegments(of: className).first.map(Array.init) ?? []
}

private func guessedSourceFile(of className: [UInt8], beside reference: [UInt8]?) -> [UInt8] {
  let segments = dollarSegments(of: className)
  let outer = segments.first.map(Array.init) ?? []
  if let kotlin = segments.first(where: { $0.count > 2 && $0.reversed().starts(with: "tK".utf8) }) {
    return Array(kotlin.dropLast(2)) + Array(".kt".utf8)
  }
  if let reference, let dot = reference.lastIndex(of: UInt8(ascii: ".")) {
    return outer + reference[dot...]
  }
  return outer + Array(".java".utf8)
}

extension MappedClass {
  fileprivate func classOnlyFrame(_ frame: Lookup) -> MappedFrame {
    MappedFrame(
      className: frame.className, method: frame.method,
      file: guessedSourceFile(of: frame.className, beside: sourceFile), line: frame.line,
      isSynthesized: false)
  }

  private func memberFrame(_ frame: Lookup, member: Member, line: Int?) -> MappedFrame {
    let className = member.originalClass ?? frame.className
    return MappedFrame(
      className: className, method: member.key.name,
      file: guessedSourceFile(of: className, beside: sourceFile), line: line,
      isSynthesized: member.isSynthesized)
  }

  fileprivate func frames(_ frame: Lookup, members: [Member], budget: inout WorkBudget)
    throws(TooMuchWork) -> [MappedFrame]
  {
    guard let line = frame.line, line != 0 else {
      return try framesWithoutLine(frame, members: members, budget: &budget)
    }
    let hasLineInfo = members.contains { $0.minified.lines != nil }
    var mapped: [MappedFrame] = []
    for member in members {
      try budget.step()
      guard mapped.count < maxFramesPerFrame else {
        break
      }
      mapped += frames(frame, line: line, member: member, hasLineInfo: hasLineInfo)
        .prefix(maxFramesPerFrame - mapped.count)
    }
    if mapped.isEmpty && hasLineInfo {
      // no entry covers the line: only the class is remapped
      return [classOnlyFrame(frame)]
    }
    return mapped
  }

  private func frames(_ frame: Lookup, line: Int, member: Member, hasLineInfo: Bool)
    -> [MappedFrame]
  {
    guard let minified = member.minified.lines else {
      if hasLineInfo && line > 0 {
        return []
      }
      guard let original = member.original else {
        return [memberFrame(frame, member: member, line: frame.line)]
      }
      if original.lowerBound != original.upperBound,
        original.upperBound - original.lowerBound <= maxSpanExpansion
      {
        return original.prefix(maxFramesPerFrame).map {
          memberFrame(frame, member: member, line: $0)
        }
      }
      return [memberFrame(frame, member: member, line: original.lowerBound)]
    }
    guard minified.contains(line) else {
      return []
    }
    // an inlined frame's parents have no original range and keep its start; past Int.max the line wraps
    var originalLine = member.original?.lowerBound ?? 0
    if let original = member.original, original.lowerBound != original.upperBound {
      originalLine = original.lowerBound &+ line &- minified.lowerBound
    }
    let className = member.originalClass ?? frame.className
    var file = guessedSourceFile(of: className, beside: sourceFile)
    if let memberFile = member.file {
      file =
        memberFile.elementsEqual("R8$$SyntheticClass".utf8)
        ? outerClassName(of: className) : memberFile
    }
    return [
      MappedFrame(
        className: className, method: member.key.name, file: file, line: originalLine,
        isSynthesized: member.isSynthesized)
    ]
  }

  /// At most `maxFramesPerFrame`, the first in the order retrace gives them.
  private func framesWithoutLine(_ frame: Lookup, members: [Member], budget: inout WorkBudget)
    throws(TooMuchWork) -> [MappedFrame]
  {
    let base = members.filter { $0.minified.lines == nil }
    guard !base.isEmpty else {
      // entries sharing the first minified range are one inlined chain; its outermost is the method this class
      // really has
      let chain = members.prefix { $0.minified == members.first?.minified }
      return chain.last.map { [memberFrame(frame, member: $0, line: nil)] } ?? []
    }

    let anyZeroHasRange = base.contains { member in
      member.minified == .zero && member.original.map { $0.lowerBound != $0.upperBound } == true
    }
    let unwritten = base.filter { $0.minified == .unwritten }
    let allUnwrittenSameName = unwritten.allSatisfy { $0.key.name == unwritten.first?.key.name }

    var frames: [MappedFrame] = []
    var unwrittenEmitted = false
    for member in base {
      try budget.step()
      let line = member.original?.lowerBound
      if member.minified == .zero {
        frames.append(memberFrame(frame, member: member, line: anyZeroHasRange ? nil : line))
      } else if !allUnwrittenSameName {
        frames.append(memberFrame(frame, member: member, line: nil))
      } else if !unwrittenEmitted {
        unwrittenEmitted = true
        frames.append(memberFrame(frame, member: member, line: unwritten.count > 1 ? nil : line))
      }
    }
    if !allUnwrittenSameName && unwritten.allSatisfy({ $0.original != nil }) {
      // stable, and by bytes, as retrace orders
      frames = frames.enumerated().sorted { a, b in
        a.element.method == b.element.method
          ? a.offset < b.offset : a.element.method.lexicographicallyPrecedes(b.element.method)
      }.map(\.element)
    }
    return Array(frames.prefix(maxFramesPerFrame))
  }
}
