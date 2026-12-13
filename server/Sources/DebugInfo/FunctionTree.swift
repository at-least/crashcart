// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import Budget

enum Language: Hashable {
  /// A DWARF language code this reader does not list, C++17 and later among them.
  case unknown
  case c
  case cpp
  case d
  case go
  case objC
  case objCpp
  case rust
  case swift

  init(dwarf code: Int64) {
    switch code {
    case 0x0001, 0x0002, 0x000c, 0x001d: self = .c
    case 0x0004, 0x0019, 0x001a, 0x0021: self = .cpp
    case 0x0013: self = .d
    case 0x0016: self = .go
    case 0x0010: self = .objC
    case 0x0011: self = .objCpp
    case 0x001c: self = .rust
    case 0x001e: self = .swift
    default: self = .unknown
    }
  }
}

struct LineInfo {
  var address: UInt64
  /// Nil for a line table's last row: the line covers one byte.
  var size: UInt64?
  var file: String?
  /// Nil for a call site whose entry gives no DW_AT_call_line.
  var line: UInt64?
}

/// A function with the calls inlined into it, in one array: a tree as deep as the input nests is built, walked and
/// released without a stack frame per level.
struct FunctionTree {
  struct Node {
    let address: UInt64
    let size: UInt64
    let name: String?
    let language: Language
    var lines: [LineInfo] = []
    /// Indexes into `nodes`, by address.
    var inlinees: [Int] = []

    var end: UInt64 { saturatingAdd(address, size) }
  }

  static let root = 0

  /// `nodes[root]` is the function; every other node is a call inlined into it.
  private(set) var nodes: [Node]

  fileprivate init(_ function: Node) {
    nodes = [function]
  }

  fileprivate mutating func add(_ node: Node) -> Int {
    nodes.append(node)
    return nodes.count - 1
  }

  fileprivate mutating func appendLine(_ line: LineInfo, to node: Int) {
    nodes[node].lines.append(line)
  }

  fileprivate mutating func appendInlinee(_ inlinee: Int, to node: Int) {
    nodes[node].inlinees.append(inlinee)
  }
}

func saturatingAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
  let (sum, overflow) = a.addingReportingOverflow(b)
  return overflow ? .max : sum
}

/// A call inlined into a function, at `depth` calls below it.
struct Inlinee {
  var depth: Int
  var name: String?
  var language: Language
  var address: UInt64
  var size: UInt64
  var callFile: String?
  var callLine: UInt64?

  func precedes(_ other: Inlinee) -> Bool {
    (address, depth) < (other.address, other.depth)
  }
}

struct FunctionBuilder {
  private let name: String?
  private let language: Language
  private let address: UInt64
  private let size: UInt64
  private var inlinees = InlineeHeap()
  private var lines: [LineInfo] = []

  init(name: String?, language: Language, address: UInt64, size: UInt64) {
    self.name = name
    self.language = language
    self.address = address
    self.size = size
  }

  /// One starting before the function is left out.
  mutating func addInlinee(_ inlinee: Inlinee) {
    guard inlinee.address >= address else {
      return
    }
    inlinees.push(inlinee)
  }

  /// One starting before the function is left out.
  mutating func addLine(_ line: LineInfo) {
    guard line.address >= address else {
      return
    }
    lines.append(line)
  }

  /// Each line goes to the innermost call covering it, split where a call starts or ends inside it.
  func build(budget: inout WorkBudget) throws(ParseError) -> FunctionTree {
    let inlinees = try properlyNested(self.inlinees, budget: &budget)
    // stable: equal addresses keep their order
    var lines = self.lines.enumerated().sorted {
      ($0.element.address, $0.offset) < ($1.element.address, $1.offset)
    }.map(\.element)[...]

    var tree = FunctionTree(
      FunctionTree.Node(address: address, size: size, name: name, language: language))
    let outerEnd = saturatingAdd(address, size)
    var open = [FunctionTree.root]
    func close() {
      let node = open.removeLast()
      tree.appendInlinee(node, to: open[open.count - 1])
    }
    func close(endingBy address: UInt64) throws(ParseError) {
      while open.count > 1, tree.nodes[open[open.count - 1]].end <= address {
        try budget.draw()
        close()
      }
    }
    func close(deeperThan depth: Int) throws(ParseError) {
      while open.count > depth + 1 {
        try budget.draw()
        close()
      }
    }

    var next = inlinees[...]
    while true {
      try budget.draw()
      if let inlinee = next.first, lines.first.map({ inlinee.address <= $0.address }) ?? true {
        try close(endingBy: inlinee.address)
        try close(deeperThan: inlinee.depth)
        if inlinee.address >= outerEnd {
          break
        }
        tree.appendLine(
          LineInfo(
            address: inlinee.address, size: inlinee.size, file: inlinee.callFile,
            line: inlinee.callLine),
          to: open[open.count - 1])
        open.append(
          tree.add(
            FunctionTree.Node(
              address: inlinee.address, size: inlinee.size, name: inlinee.name,
              language: inlinee.language)))
        next.removeFirst()
        continue
      }
      guard var line = lines.first else {
        break
      }
      try close(endingBy: line.address)
      if line.address >= outerEnd {
        break
      }
      if let size = line.size {
        let lineEnd = saturatingAdd(line.address, size)
        var split = tree.nodes[open[open.count - 1]].end
        if let inlinee = next.first {
          split = min(inlinee.address, split)
        }
        if split < lineEnd {
          var rest = line
          rest.address = split
          rest.size = lineEnd - split
          line.size = split - line.address
          tree.appendLine(line, to: open[open.count - 1])
          lines[lines.startIndex] = rest
          continue
        }
      }
      tree.appendLine(line, to: open[open.count - 1])
      lines.removeFirst()
    }
    while open.count > 1 {
      try budget.draw()
      close()
    }
    return tree
  }
}

/// Drops or trims an inlinee that overlaps its earlier sibling or reaches past its caller.
private func properlyNested(_ heap: InlineeHeap, budget: inout WorkBudget) throws(ParseError)
  -> [Inlinee]
{
  var heap = heap
  var result: [Inlinee] = []
  var endStack: [UInt64] = []
  while var inlinee = heap.pop() {
    try budget.draw()
    let depth = inlinee.depth
    let start = inlinee.address
    let (sum, overflow) = start.addingReportingOverflow(inlinee.size)
    if overflow || endStack.count < depth {
      continue
    }
    var end = sum
    if depth < endStack.count {
      let previousSiblingEnd = endStack[depth]
      if end <= previousSiblingEnd {
        continue
      }
      if start < previousSiblingEnd {
        inlinee.address = previousSiblingEnd
        inlinee.size = end - previousSiblingEnd
        heap.push(inlinee)
        continue
      }
    }
    endStack.removeSubrange(depth...)
    if let callerEnd = endStack.last {
      if start >= callerEnd {
        continue
      }
      if end > callerEnd {
        var split = inlinee
        split.address = callerEnd
        split.size = end - callerEnd
        heap.push(split)
        inlinee.size = callerEnd - start
        end = callerEnd
      }
    }
    result.append(inlinee)
    endStack.append(end)
  }
  return result
}

/// Its exact sift order decides the order in which inlinees that compare equal pop, which the answers depend on.
private struct InlineeHeap {
  private var items: [Inlinee] = []

  private static func isOrderedBefore(_ a: Inlinee, _ b: Inlinee) -> Bool { !a.precedes(b) }

  mutating func push(_ inlinee: Inlinee) {
    items.append(inlinee)
    siftUp(from: items.count - 1)
  }

  private mutating func siftUp(from position: Int) {
    var pos = position
    let element = items[pos]
    // bounded: the heap's depth, a push or pop being drawn by its caller
    while pos > 0 {
      let parent = (pos - 1) / 2
      if Self.isOrderedBefore(element, items[parent]) {
        break
      }
      items[pos] = items[parent]
      pos = parent
    }
    items[pos] = element
  }

  mutating func pop() -> Inlinee? {
    guard var item = items.popLast() else {
      return nil
    }
    if !items.isEmpty {
      swap(&item, &items[0])
      siftDownToBottom()
    }
    return item
  }

  private mutating func siftDownToBottom() {
    let end = items.count
    var pos = 0
    let element = items[pos]
    var child = 1
    // bounded: the heap's depth, a pop being drawn by its caller
    while end >= 2, child <= end - 2 {
      if Self.isOrderedBefore(items[child], items[child + 1]) {
        child += 1
      }
      items[pos] = items[child]
      pos = child
      child = 2 * pos + 1
    }
    if child == end - 1 {
      items[pos] = items[child]
      pos = child
    }
    items[pos] = element
    siftUp(from: pos)
  }
}
