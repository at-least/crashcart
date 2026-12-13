// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import Budget

// Which function wins an address where several overlap follows from the order of these steps.

struct FunctionRecord: Hashable {
  var name: String?
  /// Nil for an inlined call.
  var entryAddress: UInt32?
  var language: Language
}

struct SourceLocation: Hashable {
  var file: String?
  /// Nil where no line row covers the address: a function's or a symbol's start alone.
  var line: UInt32?
  var function: FunctionRecord
  /// The call site this location's function was inlined at, an index into the map's call locations.
  var inlinedInto: Int?

  var cleanedPath: String? {
    guard let file else {
      return nil
    }
    let path = cleanPath(file)
    return path.isEmpty ? nil : path
  }
}

/// The source locations of a file's code, by address: the innermost location, then each call site it was inlined at.
struct LocationMap {
  private enum Slot {
    case location(SourceLocation)
    /// A function's or a symbol's end, where no other starts.
    case end
  }

  private let starts: [UInt32]
  private let slots: [Slot]
  private let callLocations: [SourceLocation]

  init(functions: [FunctionTree], symbols: [Symbol], budget: inout WorkBudget) throws(ParseError) {
    var writer = Writer()
    for function in functions {
      try budget.draw()
      try writer.add(function, budget: &budget)
    }
    for symbol in symbols {
      try budget.draw()
      writer.add(symbol)
    }
    if let lastAddress = writer.lastAddress, writer.slots[lastAddress] == nil {
      writer.slots[lastAddress] = .end
    }
    let sorted = writer.slots.sorted { $0.key < $1.key }
    starts = sorted.map(\.key)
    slots = sorted.map(\.value)
    callLocations = writer.callLocations
  }

  func locations(at address: UInt64, budget: inout WorkBudget) throws(TooMuchWork)
    -> [SourceLocation]
  {
    guard address <= UInt32.max else {
      return []
    }
    let i = starts.partitioningIndex { $0 > UInt32(address) } - 1
    guard i >= 0, case .location(let location) = slots[i] else {
      return []
    }
    var out = [location]
    var next = location.inlinedInto
    while let n = next {
      try budget.step()
      out.append(callLocations[n])
      next = callLocations[n].inlinedInto
    }
    return out
  }

  private struct CallSite {
    var address: UInt32
    var location: Int?
  }

  private struct Writer {
    var callLocations: [SourceLocation] = []
    // lookup: read by location
    var callLocationIndex: [SourceLocation: Int] = [:]
    // lookup: read by address, and sorted by address before it is kept
    var slots: [UInt32: Slot] = [:]
    var lastAddress: UInt32?

    /// The end of a range counts as vacant.
    mutating func insertIfVacant(_ location: SourceLocation, at address: UInt32) {
      switch slots[address] {
      case .location: break
      case .end, nil: slots[address] = .location(location)
      }
    }

    mutating func indexOfCallLocation(_ location: SourceLocation) -> Int {
      if let i = callLocationIndex[location] {
        return i
      }
      callLocations.append(location)
      callLocationIndex[location] = callLocations.count - 1
      return callLocations.count - 1
    }

    mutating func add(_ tree: FunctionTree, budget: inout WorkBudget) throws(ParseError) {
      var pending = [(node: FunctionTree.root, calls: [CallSite(address: 0, location: nil)])]
      while let (index, calls) = pending.popLast() {
        try budget.draw()
        let f = tree.nodes[index]
        let isInline = index != FunctionTree.root
        guard f.size != 0, f.address <= UInt32.max else {
          continue
        }
        let record = FunctionRecord(
          name: f.name, entryAddress: isInline ? nil : UInt32(f.address), language: f.language)

        // stable: equal starts keep their order
        let inlineeRanges = f.inlinees.flatMap { tree.nodes[$0].lines.map(lineBoundaries) }
          .enumerated().sorted {
            ($0.element.start, $0.offset) < ($1.element.start, $1.offset)
          }.map(\.element)

        var current = calls[0]
        var callIndex = 1
        var inlineeIndex = 0
        var callees: [CallSite] = []
        var lineIndex = 0
        while lineIndex < f.lines.count {
          try budget.draw()
          let line = f.lines[lineIndex]
          let (start, end) = lineBoundaries(line)
          while callIndex < calls.count, calls[callIndex].address <= start {
            try budget.draw()
            current = calls[callIndex]
            callIndex += 1
          }
          let location = SourceLocation(
            file: line.file, line: line.line.map { UInt32(truncatingIfNeeded: $0) },
            function: record,
            inlinedInto: current.location)
          var address = start
          while address < end {
            try budget.draw()
            if inlineeIndex == inlineeRanges.count || inlineeRanges[inlineeIndex].start > address {
              slots[address] = .location(location)
            }
            if inlineeIndex < inlineeRanges.count, inlineeRanges[inlineeIndex].start < end {
              // a call site is found by its whole location, hashed with its function's name and file
              try budget.draw(
                steps: 1 + (location.function.name?.utf8.count ?? 0)
                  + (location.file?.utf8.count ?? 0))
              callees.append(
                CallSite(
                  address: inlineeRanges[inlineeIndex].start,
                  location: indexOfCallLocation(location)))
              address = inlineeRanges[inlineeIndex].end
              inlineeIndex += 1
            } else {
              address = end
            }
          }
          lineIndex += 1
          while lineIndex < f.lines.count,
            UInt32(truncatingIfNeeded: f.lines[lineIndex].address) < address
          {
            try budget.draw()
            lineIndex += 1
          }
        }
        if let entryAddress = record.entryAddress {
          insertIfVacant(
            SourceLocation(file: nil, line: nil, function: record, inlinedInto: nil),
            at: entryAddress)
        }
        if !callees.isEmpty {
          for inlinee in f.inlinees.reversed() {
            try budget.draw()
            pending.append((inlinee, callees))
          }
        }
        let functionEnd = UInt32(truncatingIfNeeded: f.end)
        lastAddress = max(lastAddress ?? 0, functionEnd)
        if slots[functionEnd] == nil {
          slots[functionEnd] = .end
        }
      }
    }

    mutating func add(_ symbol: Symbol) {
      guard symbol.address <= UInt32.max else {
        return
      }
      let address = UInt32(symbol.address)
      insertIfVacant(
        SourceLocation(
          file: nil, line: nil,
          function: FunctionRecord(name: symbol.name, entryAddress: address, language: .unknown),
          inlinedInto: nil),
        at: address)
      if address >= lastAddress ?? 0 {
        lastAddress = nil
      }
      guard let size = symbol.size, size > 0 else {
        return
      }
      let (end, overflow) = symbol.address.addingReportingOverflow(size)
      if !overflow, end <= UInt32.max, slots[UInt32(end)] == nil {
        slots[UInt32(end)] = .end
      }
    }
  }
}

/// A line without a size covers one byte.
private func lineBoundaries(_ line: LineInfo) -> (start: UInt32, end: UInt32) {
  let start = UInt32(min(line.address, UInt64(UInt32.max)))
  let size = line.size ?? 1
  return (start, UInt32(min(UInt64(start) + min(size, UInt64(UInt32.max)), UInt64(UInt32.max))))
}
