// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Demangler {
  mutating func popProtocol() throws(Failure) -> Node {
    if let type = popIfPresent(.type) {
      guard type.hasChildren, type.isProtocol else {
        throw .malformed("a type that is no protocol")
      }
      return type
    }
    if let reference = popIfPresent(.protocolSymbolicReference)
      ?? popIfPresent(.objectiveCProtocolSymbolicReference)
    {
      return reference
    }
    let name = try pop(where: \.isDeclName)
    let context = try popContext()
    return try .type(Node(.protocol, children: [context, name]))
  }

  /// "H" and the letter after it: a conformance, or a record of one.
  mutating func parseConformance() throws(Failure) -> Node {
    switch cursor.next() {
    case "A":
      let index = try parseDependentConformanceIndex()
      let associated = try popDependentAssociatedConformance()
      let nested = try pop(where: \.isDependentProtocolConformance)
      return try Node(
        .dependentProtocolConformanceAssociated, children: [nested, associated, index])
    case "C":
      return try parseConcreteConformance()
    case "D":
      let index = try parseDependentConformanceIndex()
      let conformedProtocol = try popProtocol()
      return try Node(
        .dependentProtocolConformanceRoot, children: [pop(.type), conformedProtocol, index])
    case "I":
      let index = try parseDependentConformanceIndex()
      let inheritedProtocol = try popProtocol()
      return try Node(
        .dependentProtocolConformanceInherited,
        children: [pop(where: \.isDependentProtocolConformance), inheritedProtocol, index])
    case "O":
      let type = try pop(.type)
      return try Node(
        .dependentProtocolConformanceOpaque,
        children: [pop(where: \.isDependentProtocolConformance), type])
    case "P":
      return try Node(.protocolConformanceRefInTypeModule, children: [popProtocol()])
    case "p":
      return try Node(.protocolConformanceRefInProtocolModule, children: [popProtocol()])
    case "X":
      return try Node(.packProtocolConformance, children: [popAnyConformanceList()])
    case "c":
      return try Node(.protocolConformanceDescriptorRecord, children: [popProtocolConformance()])
    case "n":
      return try Node(.nominalTypeDescriptorRecord, children: [pop(.type)])
    case "o":
      return try Node(.opaqueTypeDescriptorRecord, children: [pop()])
    case "r":
      return try Node(.protocolDescriptorRecord, children: [popProtocol()])
    case "F":
      return Node(.accessibleFunctionRecord)
    default:
      try cursor.stepBack()
      try cursor.stepBack()
      return try parseIdentifier()
    }
  }

  mutating func popAnyConformanceList() throws(Failure) -> Node {
    try Node(
      .anyProtocolConformanceList,
      children: popList { (demangler) throws(Failure) in
        try demangler.pop(where: \.isAnyProtocolConformance)
      })
  }

  mutating func parseConcreteConformance() throws(Failure) -> Node {
    let conditionalConformances = try popAnyConformanceList()
    let reference: Node
    if let inModule = popIfPresent(.protocolConformanceRefInTypeModule)
      ?? popIfPresent(.protocolConformanceRefInProtocolModule)
    {
      reference = inModule
    } else {
      let module = try popModule()
      reference = try Node(.protocolConformanceRefInOtherModule, children: [popProtocol(), module])
    }
    return try Node(
      .concreteProtocolConformance, children: [pop(.type), reference, conditionalConformances])
  }

  mutating func popDependentAssociatedConformance() throws(Failure) -> Node {
    let associatedProtocol = try popProtocol()
    return try Node(.dependentAssociatedConformance, children: [pop(.type), associatedProtocol])
  }

  mutating func parseDependentConformanceIndex() throws(Failure) -> Node {
    // Index 0 is refused, as swift-demangle refuses it.
    guard let index = cursor.readIndex(), index > 0 else {
      throw .malformed("a dependent conformance's index")
    }
    if index == 1 {
      return Node(.unknownIndex)
    }
    return Node(.index, index: UInt64(index - 2))
  }

  mutating func parseRetroactiveConformance() throws(Failure) -> Node {
    let index = try parseNumber()
    return try Node(
      .retroactiveConformance, children: [index, pop(where: \.isAnyProtocolConformance)])
  }

  mutating func popRetroactiveConformances() throws(Failure) -> Node? {
    var conformances: [Node] = []
    while let conformance = popIfPresent(.retroactiveConformance) {
      conformances.append(conformance)
    }
    return conformances.isEmpty ? nil : try Node(.typeList, children: conformances.reversed())
  }

  mutating func popProtocolConformance() throws(Failure) -> Node {
    let signature = popIfPresent(.dependentGenericSignature)
    let module = try popModule()
    let conformedProtocol = try popProtocol()
    var type = popIfPresent(.type)
    var name: Node?
    if type == nil {
      name = popIfPresent(.identifier)
      type = popIfPresent(.type)
    }
    var conformingType = try required(type, "a conforming type")
    if let signature {
      conformingType = try .type(
        Node(.dependentGenericType, children: [signature, conformingType]))
    }
    var conformance = try Node(
      .protocolConformance, children: [conformingType, conformedProtocol, module])
    if let name {
      try conformance.append(name)
    }
    return conformance
  }
}

extension Node {
  /// A protocol, or a type that is one.
  var isProtocol: Bool {
    var node = self
    while node.kind == .type {
      guard let content = node.childIfPresent(at: 0) else {
        return false
      }
      node = content
    }
    switch node.kind {
    case .protocol, .protocolSymbolicReference, .objectiveCProtocolSymbolicReference:
      return true
    default:
      return false
    }
  }
}
