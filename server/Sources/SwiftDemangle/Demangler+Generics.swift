// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Demangler {
  /// "Q" and the letter after it: an associated type, an opaque type or a pack.
  mutating func parseArchetype() throws(Failure) -> Node {
    switch cursor.next() {
    case "a":
      let name = try pop(.identifier)
      let base = try popTypeContent()
      return makeReusable(try .type(Node(.associatedTypeRef, children: [base, name])))
    case "O":
      return try Node(.opaqueReturnTypeOf, children: [popContext()])
    case "o":
      return try parseOpaqueType()
    case "r":
      return try .type(Node(.opaqueReturnType))
    case "R":
      let ordinal = try required(cursor.readIndex(), "an opaque return type's ordinal")
      return try .type(
        Node(.opaqueReturnType, children: [Node(.opaqueReturnTypeIndex, index: UInt64(ordinal))]))
    case "x":
      return makeReusable(try popAssociatedType(of: nil))
    case "X":
      return makeReusable(try popNestedAssociatedType(of: nil))
    case "y":
      return makeReusable(try popAssociatedType(of: parseGenericParameterIfPresent()))
    case "Y":
      return makeReusable(try popNestedAssociatedType(of: parseGenericParameterIfPresent()))
    case "z":
      return makeReusable(try popAssociatedType(of: .genericParameter(depth: 0, index: 0)))
    case "Z":
      return makeReusable(try popNestedAssociatedType(of: .genericParameter(depth: 0, index: 0)))
    case "p":
      let count = try popTypeContent()
      let pattern = try popTypeContent()
      return try .type(Node(.packExpansion, children: [pattern, count]))
    case "e":
      let pack = try popTypeContent()
      let level = try required(cursor.readIndex(), "a pack element's level")
      return try .type(
        Node(.packElement, children: [pack, Node(.packElementLevel, index: UInt64(level))]))
    case "P":
      return try popPack()
    case "S":
      return try popSILPack()
    default:
      throw .malformed("an archetype")
    }
  }

  mutating func parseOpaqueType() throws(Failure) -> Node {
    let index = cursor.readIndex() ?? malformedIndex
    let (typeLists, retroactiveConformances) = try popBoundGenericArguments()
    let name = try pop()
    var opaque = try Node(
      .opaqueType, children: [name, Node(.index, index: UInt64(bitPattern: Int64(index)))])
    try opaque.append(Node(.typeList, children: typeLists.reversed()))
    if let retroactiveConformances {
      try opaque.append(retroactiveConformances)
    }
    return makeReusable(try .type(opaque))
  }

  /// The associated type of `base`, or of the type on the stack where there is no base.
  mutating func popAssociatedType(of base: Node?) throws(Failure) -> Node {
    let name = try popAssociatedTypeName()
    let baseType = try popType(orTypeOf: base)
    return try .type(Node(.dependentMemberType, children: [baseType, name]))
  }

  mutating func popNestedAssociatedType(of base: Node?) throws(Failure) -> Node {
    var names: [Node] = []
    var isFirst = false
    repeat {
      isFirst = popIfPresent(.firstElementMarker) != nil
      names.append(try popAssociatedTypeName())
    } while !isFirst
    var type = try popType(orTypeOf: base)
    for name in names.reversed() {
      type = try .type(Node(.dependentMemberType, children: [type, name]))
    }
    return type
  }

  /// The type of `base`, or the type on the stack where there is no base.
  mutating func popType(orTypeOf base: Node?) throws(Failure) -> Node {
    if let base {
      return try .type(base)
    }
    return try pop(.type)
  }

  mutating func popAssociatedTypeName() throws(Failure) -> Node {
    var conformedProtocol = popIfPresent(.type)
    if let type = conformedProtocol, !type.isProtocol {
      throw .malformed("an associated type's protocol is no protocol")
    }
    if conformedProtocol == nil {
      conformedProtocol =
        popIfPresent(.protocolSymbolicReference)
        ?? popIfPresent(.objectiveCProtocolSymbolicReference)
    }
    var name = try Node(.dependentAssociatedTypeRef, children: [pop(.identifier)])
    if let conformedProtocol {
      try name.append(conformedProtocol)
    }
    return name
  }

  mutating func popAssociatedTypePath() throws(Failure) -> Node {
    var names: [Node] = []
    var isFirst = false
    repeat {
      isFirst = popIfPresent(.firstElementMarker) != nil
      names.append(try popAssociatedTypeName())
    } while !isFirst
    return try Node(.assocTypePath, children: names.reversed())
  }

  mutating func parseGenericParameter() throws(Failure) -> Node {
    try required(parseGenericParameterIfPresent(), "a generic parameter")
  }

  /// A generic parameter, or nil where its index is malformed, which an associated type reads as no base.
  mutating func parseGenericParameterIfPresent() throws(Failure) -> Node? {
    if cursor.skip("d") {
      let depth = cursor.readIndex()
      let index = cursor.readIndex()
      guard let depth, let index else {
        return nil
      }
      return try .genericParameter(depth: depth + 1, index: index)
    }
    if cursor.skip("z") {
      return try .genericParameter(depth: 0, index: 0)
    }
    if cursor.skip("s") {
      return Node(.constrainedExistentialSelf)
    }
    guard let index = cursor.readIndex() else {
      return nil
    }
    return try .genericParameter(depth: 0, index: index + 1)
  }

  mutating func parseGenericSignature(hasParameterCounts: Bool) throws(Failure) -> Node {
    var signature = Node(.dependentGenericSignature)
    if hasParameterCounts {
      while !cursor.skip("l") {
        var count = 0
        if !cursor.skip("z") {
          count = try required(cursor.readIndex(), "a generic parameter count") + 1
        }
        try signature.append(Node(.dependentGenericParamCount, index: UInt64(count)))
      }
    } else {
      try signature.append(Node(.dependentGenericParamCount, index: 1))
    }
    var requirements: [Node] = []
    while let requirement = popIfPresent(where: \.isRequirement) {
      requirements.append(requirement)
    }
    for requirement in requirements.reversed() {
      try signature.append(requirement)
    }
    return signature
  }

  mutating func parseGenericRequirement() throws(Failure) -> Node {
    enum Subject {
      case parameter, associatedType, associatedTypePath, substitution
    }
    enum Constraint {
      case conformance, baseClass, sameType, sameShape, layout, packMarker, inverse, valueMarker
    }
    let subject: Subject
    let constraint: Constraint
    var inverse: Node?
    switch cursor.next() {
    case "V":
      (constraint, subject) = (.valueMarker, .parameter)
    case "v":
      (constraint, subject) = (.packMarker, .parameter)
    case "c":
      (constraint, subject) = (.baseClass, .associatedType)
    case "C":
      (constraint, subject) = (.baseClass, .associatedTypePath)
    case "b":
      (constraint, subject) = (.baseClass, .parameter)
    case "B":
      (constraint, subject) = (.baseClass, .substitution)
    case "t":
      (constraint, subject) = (.sameType, .associatedType)
    case "T":
      (constraint, subject) = (.sameType, .associatedTypePath)
    case "s":
      (constraint, subject) = (.sameType, .parameter)
    case "S":
      (constraint, subject) = (.sameType, .substitution)
    case "m":
      (constraint, subject) = (.layout, .associatedType)
    case "M":
      (constraint, subject) = (.layout, .associatedTypePath)
    case "l":
      (constraint, subject) = (.layout, .parameter)
    case "L":
      (constraint, subject) = (.layout, .substitution)
    case "p":
      (constraint, subject) = (.conformance, .associatedType)
    case "P":
      (constraint, subject) = (.conformance, .associatedTypePath)
    case "Q":
      (constraint, subject) = (.conformance, .substitution)
    case "h":
      (constraint, subject) = (.sameShape, .parameter)
    case let letter? where letter == "i" || letter == "I" || letter == "j" || letter == "J":
      constraint = .inverse
      switch letter {
      case "i":
        subject = .parameter
      case "I":
        subject = .substitution
      case "j":
        subject = .associatedType
      default:
        subject = .associatedTypePath
      }
      inverse = try parseNumber()
    default:
      (constraint, subject) = (.conformance, .parameter)
      try cursor.stepBack()
    }

    let constrained: Node
    switch subject {
    case .parameter:
      constrained = try .type(parseGenericParameter())
    case .associatedType:
      constrained = makeReusable(try popAssociatedType(of: parseGenericParameterIfPresent()))
    case .associatedTypePath:
      constrained = makeReusable(try popNestedAssociatedType(of: parseGenericParameterIfPresent()))
    case .substitution:
      constrained = try pop(.type)
    }

    switch constraint {
    case .valueMarker:
      return try Node(.dependentGenericParamValueMarker, children: [constrained, pop(.type)])
    case .packMarker:
      return try Node(.dependentGenericParamPackMarker, children: [constrained])
    case .conformance:
      return try Node(
        .dependentGenericConformanceRequirement, children: [constrained, popProtocol()])
    case .inverse:
      return try Node(
        .dependentGenericInverseConformanceRequirement,
        children: [constrained, required(inverse, "an inverse requirement's kind")])
    case .baseClass:
      return try Node(.dependentGenericConformanceRequirement, children: [constrained, pop(.type)])
    case .sameType:
      return try Node(.dependentGenericSameTypeRequirement, children: [constrained, pop(.type)])
    case .sameShape:
      return try Node(.dependentGenericSameShapeRequirement, children: [constrained, pop(.type)])
    case .layout:
      let letter = try required(cursor.next(), "a layout")
      var sizeAndAlignment: [Node] = []
      switch letter {
      case "U", "R", "N", "C", "D", "T", "B":
        break
      case "E", "M":
        sizeAndAlignment.append(try parseNumber())
        if let alignment = parseNumberIfPresent() {
          sizeAndAlignment.append(alignment)
        }
      case "e", "m", "S":
        sizeAndAlignment.append(try parseNumber())
      default:
        throw .malformed("a layout \(letter)")
      }
      return try Node(
        .dependentGenericLayoutRequirement,
        children: [constrained, Node(.identifier, text: String(letter))] + sizeAndAlignment)
    }
  }

  mutating func parseGenericType() throws(Failure) -> Node {
    let signature = try pop(.dependentGenericSignature)
    return try .type(Node(.dependentGenericType, children: [signature, pop(.type)]))
  }

  /// The subject of an associated conformance: a generic parameter's type, or a path of associated types.
  mutating func popAssociatedConformanceSubject() throws(Failure) -> Node {
    if let type = popIfPresent(.type) {
      if type.isGenericParameter {
        return type
      }
      push(type)
    }
    return try popAssociatedTypePath()
  }
}

extension Node {
  /// A generic parameter, or a type that is one.
  var isGenericParameter: Bool {
    var node = self
    while node.kind == .type {
      guard let content = node.childIfPresent(at: 0) else {
        return false
      }
      node = content
    }
    return node.kind == .dependentGenericParamType
  }
}
