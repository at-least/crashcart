// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

/// A tree deeper than this is refused as it is built, so every walk of it, and its release, stays within the stack.
let maxTreeDepth = 4096

/// A subtree up to this height is released the usual way, one frame a level.
let maxRecursiveReleaseHeight = 64

/// One node type for every kind: a substitution puts any earlier node wherever the mangling refers to it, and
/// swift-demangle prints by kind whatever tree a name builds, so the recorded answers pin trees no typed family could
/// hold. A value held in one reference, copied when changed while shared: the printer's frames hold many nodes, and a
/// node of several words made each level of it take kilobytes.
struct Node {
  enum Contents {
    case children([Node])
    case text(String)
    case index(UInt64)
  }

  private final class Storage {
    let kind: Kind
    var contents: Contents
    /// The nodes on the longest path down from this one, this one included.
    var height: Int

    init(_ kind: Kind, _ contents: Contents, height: Int) {
      self.kind = kind
      self.contents = contents
      self.height = height
    }

    /// Takes the children of each deep node it is the last holder of before the node goes, so a deep tree is
    /// released in a loop, and only subtrees of a bounded height one frame a level.
    deinit {
      guard height > maxRecursiveReleaseHeight, case .children(var pending) = contents else {
        return
      }
      contents = .children([])
      while var node = pending.popLast() {
        if node.height > maxRecursiveReleaseHeight, isKnownUniquelyReferenced(&node.storage),
          case .children(let children) = node.storage.contents
        {
          node.storage.contents = .children([])
          pending += children
        }
      }
    }
  }

  private var storage: Storage

  var kind: Kind { storage.kind }
  var contents: Contents { storage.contents }
  var height: Int { storage.height }

  init(_ kind: Kind) {
    storage = Storage(kind, .children([]), height: 1)
  }

  init(_ kind: Kind, text: String) {
    storage = Storage(kind, .text(text), height: 1)
  }

  init(_ kind: Kind, index: UInt64) {
    storage = Storage(kind, .index(index), height: 1)
  }

  init(_ kind: Kind, children: [Node]) throws(Failure) {
    self.init(kind)
    for child in children {
      try append(child)
    }
  }

  /// The same contents under another kind.
  init(_ kind: Kind, contentsOf node: Node) {
    storage = Storage(kind, node.contents, height: node.height)
  }

  private mutating func makeUnique() {
    if !isKnownUniquelyReferenced(&storage) {
      storage = Storage(kind, contents, height: height)
    }
  }

  var children: [Node] {
    if case .children(let children) = contents { children } else { [] }
  }

  var text: String? {
    if case .text(let text) = contents { text } else { nil }
  }

  var index: UInt64? {
    if case .index(let index) = contents { index } else { nil }
  }

  var requiredText: String {
    get throws(Failure) {
      guard let text else {
        throw .malformed("\(kind) has no text")
      }
      return text
    }
  }

  var requiredIndex: UInt64 {
    get throws(Failure) {
      guard let index else {
        throw .malformed("\(kind) has no index")
      }
      return index
    }
  }

  var hasChildren: Bool { !children.isEmpty }

  func child(at position: Int) throws(Failure) -> Node {
    let children = children
    guard children.indices.contains(position) else {
      throw .malformed("no child \(position) of \(kind), which has \(children.count)")
    }
    return children[position]
  }

  func childIfPresent(at position: Int) -> Node? {
    let children = children
    return children.indices.contains(position) ? children[position] : nil
  }

  func firstChild() throws(Failure) -> Node { try child(at: 0) }

  func firstChild(ofKind kind: Kind) -> Node? {
    children.first { $0.kind == kind }
  }

  func lastChild() throws(Failure) -> Node { try child(at: children.count - 1) }

  mutating func append(_ child: Node) throws(Failure) {
    if child.height + 1 > maxTreeDepth {
      throw .tooDeep
    }
    guard case .children = contents else {
      throw .malformed("\(kind) has text or an index and takes no child")
    }
    makeUnique()
    guard case .children(var children) = storage.contents else {
      preconditionFailure("a node's contents changed while it was made unique")
    }
    storage.contents = .children([])
    children.append(child)
    storage.contents = .children(children)
    storage.height = max(storage.height, child.height + 1)
  }

  mutating func removeChild(at position: Int) throws(Failure) {
    guard children.indices.contains(position) else {
      throw .malformed("no child \(position) of \(kind), which has \(children.count)")
    }
    try updateChildren { $0.remove(at: position) }
  }

  mutating func reverseChildren(from start: Int) throws(Failure) {
    guard start >= 0 && start <= children.count else {
      throw .malformed("no child \(start) of \(kind), which has \(children.count)")
    }
    try updateChildren { $0[start...].reverse() }
  }

  /// Changes the child at `position` in place.
  mutating func updateChild(at position: Int, _ change: (inout Node) throws(Failure) -> Void)
    throws(Failure)
  {
    guard children.indices.contains(position) else {
      throw .malformed("no child \(position) of \(kind), which has \(children.count)")
    }
    try updateChildren { (children) throws(Failure) in try change(&children[position]) }
  }

  /// Changes the node `path` leads to, a child position a level.
  mutating func update(at path: ArraySlice<Int>, _ change: (inout Node) throws(Failure) -> Void)
    throws(Failure)
  {
    guard let first = path.first else {
      try change(&self)
      return
    }
    try updateChild(at: first) { (child) throws(Failure) in
      try child.update(at: path.dropFirst(), change)
    }
  }

  mutating func update(at path: [Int], _ change: (inout Node) throws(Failure) -> Void)
    throws(Failure)
  {
    try update(at: path[...], change)
  }

  /// Takes the children out of `contents` while `change` runs, so the array is not copied.
  private mutating func updateChildren(_ change: (inout [Node]) throws(Failure) -> Void)
    throws(Failure)
  {
    guard case .children = contents else {
      throw .malformed("\(kind) has text or an index and takes no child")
    }
    makeUnique()
    guard case .children(var children) = storage.contents else {
      preconditionFailure("a node's contents changed while it was made unique")
    }
    storage.contents = .children([])
    defer {
      storage.contents = .children(children)
      storage.height = 1 + (children.map(\.height).max() ?? 0)
    }
    try change(&children)
    if 1 + (children.map(\.height).max() ?? 0) > maxTreeDepth {
      throw .tooDeep
    }
  }
}

func required<T>(_ value: T?, _ what: @autoclosure () -> String) throws(Failure) -> T {
  guard let value else {
    throw .malformed("missing: \(what())")
  }
  return value
}
