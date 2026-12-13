// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Demangler {
  /// The generic arguments of each level of a nesting, innermost first, each level's closed by `_` and the last by
  /// `y`, and the retroactive conformances written after them.
  mutating func popBoundGenericArguments() throws(Failure) -> (
    typeLists: [Node], retroactiveConformances: Node?
  ) {
    let retroactiveConformances = try popRetroactiveConformances()
    var typeLists: [Node] = []
    while true {
      var types: [Node] = []
      while let type = popIfPresent(.type) {
        types.append(type)
      }
      typeLists.append(try Node(.typeList, children: types.reversed()))
      if popIfPresent(.emptyList) != nil {
        break
      }
      if popIfPresent(.firstElementMarker) == nil {
        throw .malformed("a generic argument list is not closed")
      }
    }
    return (typeLists, retroactiveConformances)
  }

  mutating func parseBoundGenericType() throws(Failure) -> Node {
    let (typeLists, retroactiveConformances) = try popBoundGenericArguments()
    var bound = try bind(popNominalTypeContent(), to: typeLists, from: 0)
    if let retroactiveConformances {
      try bound.append(retroactiveConformances)
    }
    return makeReusable(try .type(bound))
  }

  /// `nominal` with each level of its nesting bound to its list of `typeLists`, from the list at `first` outwards.
  mutating func bind(_ nominal: Node, to typeLists: [Node], from first: Int)
    throws(Failure) -> Node
  {
    genericNesting += 1
    defer { genericNesting -= 1 }
    if genericNesting > maxGenericNesting {
      throw .tooDeep
    }
    guard typeLists.indices.contains(first) else {
      throw .malformed("no generic arguments for \(nominal.kind)")
    }
    if nominal.kind == .typeSymbolicReference || nominal.kind == .protocolSymbolicReference {
      let remaining = typeLists[first...].reversed().flatMap(\.children)
      return try Node(
        .boundGenericOtherNominalType,
        children: [.type(nominal), Node(.typeList, children: remaining)])
    }
    var nominal = nominal
    let context = try nominal.firstChild()
    let consumesArguments = nominal.kind.consumesGenericArguments
    let arguments = typeLists[first]
    let next = consumesArguments ? first + 1 : first

    if next < typeLists.count {
      var boundParent: Node
      if context.kind == .extension {
        let extended = try required(context.childIfPresent(at: 1), "an extension's type")
        boundParent = try Node(
          .extension,
          children: [
            context.firstChild(), bind(extended, to: typeLists, from: next),
          ])
        if context.children.count == 3 {
          try boundParent.append(context.child(at: 2))
        }
      } else {
        boundParent = try bind(context, to: typeLists, from: next)
      }
      nominal = try Node(nominal.kind, children: [boundParent] + nominal.children.dropFirst())
    }
    if !consumesArguments || !arguments.hasChildren {
      return nominal
    }
    let kind: Kind
    switch nominal.kind {
    case .class:
      kind = .boundGenericClass
    case .structure:
      kind = .boundGenericStructure
    case .enum:
      kind = .boundGenericEnum
    case .protocol:
      kind = .boundGenericProtocol
    case .otherNominalType:
      kind = .boundGenericOtherNominalType
    case .typeAlias:
      kind = .boundGenericTypeAlias
    case .function, .constructor:
      return try Node(.boundGenericFunction, children: [nominal, arguments])
    default:
      throw .malformed("generic arguments for a \(nominal.kind)")
    }
    return try Node(kind, children: [.type(nominal), arguments])
  }
}
