// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Demangler {
  mutating func parseExtension() throws(Failure) -> Node {
    let signature = popIfPresent(.dependentGenericSignature)
    let module = try popModule()
    var extensionNode = try Node(.extension, children: [module, popNominalTypeContent()])
    if let signature {
      try extensionNode.append(signature)
    }
    return extensionNode
  }

  mutating func parsePlainFunction() throws(Failure) -> Node {
    let signature = popIfPresent(.dependentGenericSignature)
    var type: Node? = try popFunctionType(.functionType)
    let labels = try popFunctionParameterLabels(of: &type)
    var functionType = try required(type, "a function's type")
    if let signature {
      functionType = try .type(Node(.dependentGenericType, children: [signature, functionType]))
    }
    let name = try pop(where: \.isDeclName)
    let context = try popContext()
    return try Node(
      .function, children: [context, name] + (labels.map { [$0] } ?? []) + [functionType])
  }

  /// An entity of `kind` with a type, such as a variable.
  mutating func popEntity(_ kind: Kind) throws(Failure) -> Node {
    var type = popIfPresent(.type)
    let labels = try popFunctionParameterLabels(of: &type)
    let name = try pop(where: \.isDeclName)
    let context = try popContext()
    return try Node(
      kind,
      children: [context, name] + (labels.map { [$0] } ?? []) + [required(type, "a \(kind)'s type")]
    )
  }

  mutating func parseVariable() throws(Failure) -> Node {
    try parseAccessor(of: popEntity(.variable))
  }

  mutating func parseSubscript() throws(Failure) -> Node {
    let privateName = popIfPresent(.privateDeclName)
    var type = popIfPresent(.type)
    let labels = try popFunctionParameterLabels(of: &type)
    let context = try popContext()
    var subscriptNode = try Node(.subscript, children: [context])
    if let labels {
      try subscriptNode.append(labels)
    }
    try subscriptNode.append(required(type, "a subscript's type"))
    if let privateName {
      try subscriptNode.append(privateName)
    }
    return try parseAccessor(of: subscriptNode)
  }

  /// The accessor of `storage` the next letter names, or `storage` itself for "p", a property.
  mutating func parseAccessor(of storage: Node) throws(Failure) -> Node {
    let kind: Kind
    switch cursor.next() {
    case "m":
      kind = .materializeForSet
    case "s":
      kind = .setter
    case "g":
      kind = .getter
    case "G":
      kind = .globalGetter
    case "w":
      kind = .willSet
    case "W":
      kind = .didSet
    case "r":
      kind = .readAccessor
    case "y":
      kind = .yieldingBorrowAccessor
    case "M":
      kind = .modifyAccessor
    case "x":
      kind = .yieldingMutateAccessor
    case "i":
      kind = .initAccessor
    case "b":
      kind = .borrowAccessor
    case "z":
      kind = .mutateAccessor
    case "a":
      switch cursor.next() {
      case "O":
        kind = .owningMutableAddressor
      case "o":
        kind = .nativeOwningMutableAddressor
      case "P":
        kind = .nativePinningMutableAddressor
      case "u":
        kind = .unsafeMutableAddressor
      default:
        throw .malformed("a mutable addressor")
      }
    case "l":
      switch cursor.next() {
      case "O":
        kind = .owningAddressor
      case "o":
        kind = .nativeOwningAddressor
      case "p":
        kind = .nativePinningAddressor
      case "u":
        kind = .unsafeAddressor
      default:
        throw .malformed("an addressor")
      }
    case "p":
      return storage
    default:
      throw .malformed("an accessor")
    }
    return try Node(kind, children: [storage])
  }

  /// "f" and the letter after it: a function-like entity of a context.
  mutating func parseFunctionEntity() throws(Failure) -> Node {
    enum Operands {
      case none, typeAndMaybePrivateName, typeAndIndex, index
    }
    let operands: Operands
    let kind: Kind
    switch cursor.next() {
    case "D":
      (operands, kind) = (.none, .deallocator)
    case "d":
      (operands, kind) = (.none, .destructor)
    case "Z":
      (operands, kind) = (.none, .isolatedDeallocator)
    case "E":
      (operands, kind) = (.none, .iVarDestroyer)
    case "e":
      (operands, kind) = (.none, .iVarInitializer)
    case "i":
      (operands, kind) = (.none, .initializer)
    case "C":
      (operands, kind) = (.typeAndMaybePrivateName, .allocator)
    case "c":
      (operands, kind) = (.typeAndMaybePrivateName, .constructor)
    case "U":
      (operands, kind) = (.typeAndIndex, .explicitClosure)
    case "u":
      (operands, kind) = (.typeAndIndex, .implicitClosure)
    case "A":
      (operands, kind) = (.index, .defaultArgumentInitializer)
    case "m":
      return try popEntity(.macro)
    case "M":
      return try parseMacroExpansion()
    case "p":
      return try popEntity(.genericTypeParamDecl)
    case "P":
      (operands, kind) = (.none, .propertyWrapperBackingInitializer)
    case "F":
      (operands, kind) = (.none, .propertyWrappedFieldInitAccessor)
    case "W":
      (operands, kind) = (.none, .propertyWrapperInitFromProjectedValue)
    default:
      throw .malformed("a function entity")
    }

    switch operands {
    case .none:
      return try Node(kind, children: [popContext()])
    case .index:
      let index = parseNumberIfPresent()
      return try Node(
        kind, children: [popContext(), required(index, "a default argument's index")])
    case .typeAndIndex:
      let index = parseNumberIfPresent()
      let type = popIfPresent(.type)
      return try Node(
        kind,
        children: [
          popContext(), required(index, "a closure's index"), required(type, "a closure's type"),
        ])
    case .typeAndMaybePrivateName:
      let privateName = popIfPresent(.privateDeclName)
      var type = popIfPresent(.type)
      let labels = try popFunctionParameterLabels(of: &type)
      var entity = try Node(kind, children: [popContext()])
      if let labels {
        try entity.append(labels)
      }
      try entity.append(required(type, "an initializer's type"))
      if let privateName {
        try entity.append(privateName)
      }
      return entity
    }
  }

  mutating func parseMacroExpansion() throws(Failure) -> Node {
    enum Role {
      case attached, freestanding, uniqueName
    }
    let role: Role
    let kind: Kind
    switch cursor.next() {
    case "a":
      (kind, role) = (.accessorAttachedMacroExpansion, .attached)
    case "r":
      (kind, role) = (.memberAttributeAttachedMacroExpansion, .attached)
    case "m":
      (kind, role) = (.memberAttachedMacroExpansion, .attached)
    case "p":
      (kind, role) = (.peerAttachedMacroExpansion, .attached)
    case "c":
      (kind, role) = (.conformanceAttachedMacroExpansion, .attached)
    case "e":
      (kind, role) = (.extensionAttachedMacroExpansion, .attached)
    case "q":
      (kind, role) = (.preambleAttachedMacroExpansion, .attached)
    case "b":
      (kind, role) = (.bodyAttachedMacroExpansion, .attached)
    case "f":
      (kind, role) = (.freestandingMacroExpansion, .freestanding)
    case "u":
      (kind, role) = (.macroExpansionUniqueName, .uniqueName)
    case "X":
      let line = cursor.readIndex() ?? malformedIndex
      let column = cursor.readIndex() ?? malformedIndex
      let buffer = try pop(.identifier)
      let module = try pop(.identifier)
      return try Node(
        .macroExpansionLoc,
        children: [
          module, buffer, Node(.index, index: UInt64(bitPattern: Int64(line))),
          Node(.index, index: UInt64(bitPattern: Int64(column))),
        ])
    default:
      throw .malformed("a macro expansion")
    }

    let macroName = try pop(.identifier)
    let privateDiscriminator = role == .freestanding ? popIfPresent(.privateDeclName) : nil
    let attachedName = role == .attached ? popIfPresent(where: \.isDeclName) : nil
    let context: Node
    if let expansion = popIfPresent(where: \.isMacroExpansion) {
      context = expansion
    } else {
      context = try popContext()
    }
    let discriminator = try parseNumber()
    var expansion = try Node(
      kind,
      children: [context] + (attachedName.map { [$0] } ?? []) + [macroName, discriminator])
    if let privateDiscriminator {
      try expansion.append(privateDiscriminator)
    }
    return expansion
  }
}
