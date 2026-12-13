// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import Budget

/// How many DW_AT_abstract_origin or DW_AT_specification references are followed for a function's name or language;
/// a longer chain, which no compiler writes, refuses the file as a missing entry does.
let maxResolveFunctionDepth = 32

/// Every function the DWARF describes, then those with line rows and no subprogram, named by their symbol. Units that
/// share a line program read it once, and the first of them gives its language.
func dwarfFunctions(
  _ dwarf: DWARF, symbols: [Symbol], loadAddress: UInt64, isRelocatable: Bool,
  budget: inout WorkBudget
) throws(ParseError) -> [FunctionTree] {
  let reader = FunctionReader(
    dwarf: dwarf, symbols: try SymbolMap(namingOrder: symbols, budget: &budget),
    loadAddress: loadAddress, isRelocatable: isRelocatable,
    unitLanguages: try unitLanguages(dwarf, budget: &budget))
  // lookup: membership of ranges already given
  var seenRanges: Set<[UInt64]> = []
  var functions: [FunctionTree] = []
  var tables: [(lines: LineTable, language: Language)] = []
  // lookup: a line program already read, found by what it is read with
  var tableIndex: [LineTable.Key: Int] = [:]
  for unit in dwarf.units {
    try budget.draw()
    var entries = dwarf.entries(of: unit)
    guard let root = try firstEntry(&entries, budget: &budget) else {
      continue
    }
    let lowPC = root.address(.lowPC) ?? 0
    if !isRelocatable && lowPC == 0 && !root.has(.ranges) {
      // lld leaves a unit it eliminated at low_pc 0 without ranges
      continue
    }
    let language = root.constant(.language).map(Language.init(dwarf:)) ?? .unknown
    var lines: LineTable?
    if let key = LineTable.key(root: root, unit: unit) {
      if let known = tableIndex[key] {
        lines = tables[known].lines
      } else {
        do throws(ParseError) {
          lines = try LineTable(dwarf, key: key, isRelocatable: isRelocatable, budget: &budget)
        } catch {
          throw error.within("read DWARF line program")
        }
        if let lines {
          tableIndex[key] = tables.count
          tables.append((lines, language))
        }
      }
    }
    if root.hasChildren {
      functions += try reader.functions(
        in: &entries, language: language, lines: lines, seenRanges: &seenRanges, budget: &budget)
    }
  }
  return functions + (try reader.symbolFunctions(tables, besides: functions, budget: &budget))
}

private func unitLanguages(_ dwarf: DWARF, budget: inout WorkBudget) throws(ParseError)
  -> [Language?]
{
  var languages: [Language?] = []
  for unit in dwarf.units {
    try budget.draw()
    var entries = dwarf.entries(of: unit)
    languages.append(
      try firstEntry(&entries, budget: &budget)?.constant(.language).map(Language.init(dwarf:)))
  }
  return languages
}

/// A unit's root, past any null entry before it.
private func firstEntry(_ entries: inout EntryCursor, budget: inout WorkBudget) throws(ParseError)
  -> Entry?
{
  do throws(ParseError) {
    while let record = try entries.next(budget: &budget) {
      try budget.draw()
      if case .entry(let root) = record {
        return root
      }
    }
    return nil
  } catch {
    throw error.within("read DWARF unit")
  }
}

private struct OpenEntry {
  enum Kind {
    /// No code: a declaration, or a body deduplicated or eliminated; what it holds is left out.
    case noCode
    /// `builders` index the reader's builder stack, one per address range of the function.
    case function(builders: Range<Int>, language: Language)
    /// `owner` indexes the open-entry stack.
    case inlined(Inlined, owner: Int, language: Language)
  }

  struct Inlined {
    let depth: Int
    let ranges: [AddressRange]
    let name: String?
    let callFile: String?
    let callLine: UInt64?
  }

  let kind: Kind
  let entryDepth: Int
}

private struct FunctionReader {
  let dwarf: DWARF
  let symbols: SymbolMap
  let loadAddress: UInt64
  let isRelocatable: Bool
  let unitLanguages: [Language?]

  func relative(_ address: UInt64) -> UInt64 { address &- loadAddress }

  /// The functions of a unit's children; `seenRanges` keeps a function the linker copied into several units once.
  // lookup: membership of ranges already given
  func functions(
    in entries: inout EntryCursor, language: Language, lines: LineTable?,
    seenRanges: inout Set<[UInt64]>, budget: inout WorkBudget
  ) throws(ParseError) -> [FunctionTree] {
    var out: [FunctionTree] = []
    var open: [OpenEntry] = []
    var builders: [(range: AddressRange, builder: FunctionBuilder)] = []
    func close(_ entry: OpenEntry) throws(ParseError) {
      switch entry.kind {
      case .function(let range, _):
        for i in range {
          try budget.draw()
          if let lines {
            for row in lines.rows(in: builders[i].range) {
              try budget.draw()
              builders[i].builder.addLine(
                LineInfo(
                  address: relative(row.address), size: row.size, file: row.file, line: row.line))
            }
          }
          out.append(try builders[i].builder.build(budget: &budget))
        }
        builders.removeLast(range.count)
      case .inlined(let inlined, let owner, let language):
        guard case .function(let range, _) = open[owner].kind else {
          preconditionFailure("an inlined call's owner is a function")
        }
        for callRange in inlined.ranges {
          try budget.draw()
          let i = builders[range].partitioningIndex { $0.range.end > callRange.begin }
          if i == range.upperBound || callRange.begin < builders[i].range.begin {
            continue
          }
          builders[i].builder.addInlinee(
            Inlinee(
              depth: inlined.depth, name: inlined.name, language: language,
              address: relative(callRange.begin), size: callRange.end - callRange.begin,
              callFile: inlined.callFile, callLine: inlined.callLine))
        }
      case .noCode:
        break
      }
    }
    var depth = 1
    while let record = try next(&entries, budget: &budget) {
      try budget.draw()
      let entryDepth = depth
      while let last = open.last, last.entryDepth >= entryDepth {
        try budget.draw()
        open.removeLast()
        try close(last)
      }
      guard case .entry(let e) = record else {
        depth -= 1
        if depth == 0 {
          break
        }
        continue
      }
      if e.hasChildren {
        depth += 1
      }
      if e.tag == .subprogram {
        let first = builders.count
        let function = try subprogram(
          e, unitLanguage: language, seenRanges: &seenRanges, budget: &budget)
        if let made = function.builders {
          builders += made
          open.append(
            OpenEntry(
              kind: .function(builders: first..<builders.count, language: function.language),
              entryDepth: entryDepth))
        } else {
          open.append(OpenEntry(kind: .noCode, entryDepth: entryDepth))
        }
      } else if e.tag == .inlinedSubroutine, let parent = open.last {
        let owner: Int
        let parentLanguage: Language
        switch parent.kind {
        case .noCode:
          continue
        case .function(_, let language):
          owner = open.count - 1
          parentLanguage = language
        case .inlined(_, let parentOwner, let language):
          owner = parentOwner
          parentLanguage = language
        }
        open.append(
          try inlinedSubroutine(
            e, depth: open.count - (owner + 1), owner: owner, parentLanguage: parentLanguage,
            lines: lines, entryDepth: entryDepth, budget: &budget))
      }
    }
    while let last = open.popLast() {
      try budget.draw()
      try close(last)
    }
    return out
  }

  private func next(_ entries: inout EntryCursor, budget: inout WorkBudget) throws(ParseError)
    -> EntryRecord?
  {
    do throws(ParseError) {
      return try entries.next(budget: &budget)
    } catch {
      throw error.within("read DWARF entries")
    }
  }

  /// No builders where none of its ranges is left: no code, or code another unit already gave.
  // lookup: membership of ranges already given
  private func subprogram(
    _ e: Entry, unitLanguage: Language, seenRanges: inout Set<[UInt64]>, budget: inout WorkBudget
  ) throws(ParseError) -> (
    builders: [(range: AddressRange, builder: FunctionBuilder)]?, language: Language
  ) {
    let (ranges, _, _) = try codeRanges(e, budget: &budget)
    // the same function in two units (link-time deduplication) is kept once
    let kept = ranges.filter {
      seenRanges.insert([relative($0.begin), $0.end &- $0.begin]).inserted
    }
    guard let first = kept.first else {
      return (nil, unitLanguage)
    }
    let language = try functionLanguage(e, budget: &budget) ?? unitLanguage
    // the symbol table's name first: debug info's can be worse
    var name = symbols.name(at: relative(first.begin))
    if name == nil {
      name = try functionName(e, budget: &budget)
    }
    let builders = kept.map {
      (
        range: $0,
        builder: FunctionBuilder(
          name: name, language: language, address: relative($0.begin), size: $0.end &- $0.begin)
      )
    }
    return (builders, language)
  }

  private func inlinedSubroutine(
    _ e: Entry, depth: Int, owner: Int, parentLanguage: Language, lines: LineTable?,
    entryDepth: Int, budget: inout WorkBudget
  ) throws(ParseError) -> OpenEntry {
    let (ranges, callFile, callLine) = try codeRanges(e, budget: &budget)
    if ranges.isEmpty {
      return OpenEntry(kind: .noCode, entryDepth: entryDepth)
    }
    let language = try functionLanguage(e, budget: &budget) ?? parentLanguage
    let inlined = OpenEntry.Inlined(
      depth: depth, ranges: ranges, name: try functionName(e, budget: &budget),
      callFile: callFile.flatMap { lines?.file($0) }, callLine: callLine)
    return OpenEntry(
      kind: .inlined(inlined, owner: owner, language: language), entryDepth: entryDepth)
  }

  /// The language of the unit an abstract origin lies in, where that is another unit with a language; following a
  /// chain of origins, the one nearest its end decides.
  private func functionLanguage(_ e: Entry, budget: inout WorkBudget) throws(ParseError)
    -> Language?
  {
    var chain = [e]
    // bounded: at most maxResolveFunctionDepth
    while let origin = chain[chain.count - 1].reference(.abstractOrigin) {
      guard chain.count <= maxResolveFunctionDepth else {
        throw ParseError(
          "read DWARF entry at 0x\(String(e.offset, radix: 16)): more than \(maxResolveFunctionDepth) abstract origins"
        )
      }
      guard let target = try dwarf.entry(at: origin, budget: &budget),
        target.offset != chain[chain.count - 1].offset
      else {
        break
      }
      chain.append(target)
    }
    // bounded: at most maxResolveFunctionDepth
    for (from, to) in zip(chain, chain.dropFirst()).reversed() {
      if let unit = dwarf.unitIndex(containing: to.offset),
        unit != dwarf.unitIndex(containing: from.offset),
        let language = unitLanguages[unit]
      {
        return language
      }
    }
    return nil
  }

  /// The linkage name, else the name, of the entry or of the one its abstract origin or specification refers to.
  private func functionName(_ e: Entry, budget: inout WorkBudget) throws(ParseError) -> String? {
    var entry = e
    // bounded: at most maxResolveFunctionDepth
    for hop in 0...maxResolveFunctionDepth {
      var name: AttributeValue?
      var reference: AttributeValue?
      for (attribute, value) in entry.attributes {
        try budget.draw()
        switch attribute {
        case .linkageName, .mipsLinkageName:
          if case .string(let v) = value { return v }
          return nil
        case .name:
          name = value
        case .abstractOrigin, .specification:
          reference = value
        default:
          break
        }
      }
      if let name {
        if case .string(let v) = name { return v }
        return nil
      }
      guard case .reference(let offset) = reference else {
        return nil
      }
      guard hop < maxResolveFunctionDepth else {
        break
      }
      guard let target = try dwarf.entry(at: offset, budget: &budget), target.offset != entry.offset
      else {
        return nil
      }
      entry = target
    }
    throw ParseError(
      "read DWARF entry at 0x\(String(e.offset, radix: 16)): more than \(maxResolveFunctionDepth) references to its name"
    )
  }

  private func codeRanges(_ e: Entry, budget: inout WorkBudget) throws(ParseError) -> (
    ranges: [AddressRange], callFile: Int64?, callLine: UInt64?
  ) {
    let callFile = e.constant(.callFile)
    let callLine = e.constant(.callLine).map { UInt64(bitPattern: $0) }
    let low = e.address(.lowPC)
    var high: UInt64?
    var highRelative: UInt64?
    switch e.value(.highPC) {
    case .address(let v): high = v
    case .constant(let v): highRelative = UInt64(bitPattern: v)
    default: break
    }
    var ranges: [AddressRange] = []
    if e.has(.ranges) {
      do throws(ParseError) {
        ranges = try dwarf.rangeList(of: e, budget: &budget).filter {
          $0.begin > 0 || isRelocatable
        }
      } catch {
        throw error.within("read DWARF ranges at 0x\(String(e.offset, radix: 16))")
      }
    }
    if ranges.isEmpty, let low, low != 0 || isRelocatable {
      if high == nil, let highRelative {
        high = low &+ highRelative
      }
      if let high, low != high, low != .max, low != .max - 1 {
        guard low <= high else {
          throw ParseError(
            "read DWARF: inverted function range at 0x\(String(e.offset, radix: 16))")
        }
        ranges.append(AddressRange(begin: low, end: high))
      }
    }
    var merged: [AddressRange] = []
    for range in ranges.filter({ $0.end > $0.begin }).sorted(by: {
      ($0.begin, $0.end) < ($1.begin, $1.end)
    }) {
      try budget.draw()
      if let last = merged.last, range.begin < last.end {
        merged[merged.count - 1].end = max(last.end, range.end)
      } else {
        merged.append(range)
      }
    }
    return (merged, callFile, callLine)
  }

  /// Assembly and a Swift macro's closures have line rows and no subprogram, and the tools answer with their lines.
  func symbolFunctions(
    _ tables: [(lines: LineTable, language: Language)], besides functions: [FunctionTree],
    budget: inout WorkBudget
  ) throws(ParseError) -> [FunctionTree] {
    // an object file's sections all start at 0, so a symbol's address does not say which sequence holds it
    guard !isRelocatable else {
      return []
    }
    let covered = functions.map {
      AddressRange(begin: $0.nodes[FunctionTree.root].address, end: $0.nodes[FunctionTree.root].end)
    }.sorted { $0.begin < $1.begin }
    var coveredEnd: [UInt64] = []
    for range in covered {
      try budget.draw()
      coveredEnd.append(max(coveredEnd.last ?? 0, range.end))
    }
    var made:
      [(range: AddressRange, name: String, language: Language, rows: ArraySlice<LineTable.Row>)] =
        []
    for (lines, language) in tables {
      try budget.draw()
      for sequence in lines.sequences {
        try budget.draw()
        let offsets = AddressRange(begin: relative(sequence.start), end: relative(sequence.end))
        for symbol in symbols.symbols(in: offsets) {
          try budget.draw()
          let next = covered.partitioningIndex { $0.begin > symbol.range.begin }
          if next > 0 && coveredEnd[next - 1] > symbol.range.begin {
            continue
          }
          let end =
            next < covered.count ? min(symbol.range.end, covered[next].begin) : symbol.range.end
          let rows = sequence.rows(
            in: AddressRange(begin: symbol.range.begin &+ loadAddress, end: end &+ loadAddress))
          made.append(
            (AddressRange(begin: symbol.range.begin, end: end), symbol.name, language, rows))
        }
      }
    }
    made.sort { $0.range.begin < $1.range.begin }
    var out: [FunctionTree] = []
    var madeEnd: UInt64 = 0
    for function in made {
      try budget.draw()
      guard out.isEmpty || function.range.begin >= madeEnd else {
        continue
      }
      var builder = FunctionBuilder(
        name: function.name, language: function.language, address: function.range.begin,
        size: function.range.end - function.range.begin)
      for row in function.rows {
        try budget.draw()
        builder.addLine(
          LineInfo(address: relative(row.address), size: row.size, file: row.file, line: row.line))
      }
      out.append(try builder.build(budget: &budget))
      madeEnd = function.range.end
    }
    return out
  }
}
