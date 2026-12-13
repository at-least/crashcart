// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Demangler {
  /// "M" and the letter after it: a metadata record of the type or conformance on the stack.
  mutating func parseMetadata() throws(Failure) -> Node {
    switch cursor.next() {
    case "a":
      return try Node(.typeMetadataAccessFunction, children: [pop(.type)])
    case "A":
      return try Node(.reflectionMetadataAssocTypeDescriptor, children: [popProtocolConformance()])
    case "b":
      return try Node(
        .canonicalSpecializedGenericTypeMetadataAccessFunction, children: [pop(.type)])
    case "B":
      return try Node(.reflectionMetadataBuiltinDescriptor, children: [pop(.type)])
    case "c":
      return try Node(.protocolConformanceDescriptor, children: [popProtocolConformance()])
    case "C":
      let type = try pop(.type)
      guard try type.child(at: 0).kind.isAnyGeneric else {
        throw .malformed("a superclass descriptor of no nominal type")
      }
      return try Node(.reflectionMetadataSuperclassDescriptor, children: [type.child(at: 0)])
    case "D", "d":
      return try Node(.typeMetadataDemanglingCache, children: [pop(.type)])
    case "R":
      return try Node(.typeMetadataMangledNameRef, children: [pop(.type)])
    case "f":
      return try Node(.fullTypeMetadata, children: [pop(.type)])
    case "F":
      return try Node(.reflectionMetadataFieldDescriptor, children: [pop(.type)])
    case "g":
      return try Node(.opaqueTypeDescriptorAccessor, children: [pop()])
    case "h":
      return try Node(.opaqueTypeDescriptorAccessorImpl, children: [pop()])
    case "i":
      return try Node(.typeMetadataInstantiationFunction, children: [pop(.type)])
    case "I":
      return try Node(.typeMetadataInstantiationCache, children: [pop(.type)])
    case "j":
      return try Node(.opaqueTypeDescriptorAccessorKey, children: [pop()])
    case "J":
      return try Node(.noncanonicalSpecializedGenericTypeMetadataCache, children: [pop()])
    case "k":
      return try Node(.opaqueTypeDescriptorAccessorVar, children: [pop()])
    case "K":
      return try Node(.metadataInstantiationCache, children: [pop()])
    case "l":
      return try Node(.typeMetadataSingletonInitializationCache, children: [pop(.type)])
    case "L":
      return try Node(.typeMetadataLazyCache, children: [pop(.type)])
    case "m":
      return try Node(.metaclass, children: [pop(.type)])
    case "M":
      return try Node(.canonicalSpecializedGenericMetaclass, children: [pop(.type)])
    case "n":
      return try Node(.nominalTypeDescriptor, children: [pop(.type)])
    case "N":
      return try Node(.noncanonicalSpecializedGenericTypeMetadata, children: [pop(.type)])
    case "o":
      return try Node(.classMetadataBaseOffset, children: [pop(.type)])
    case "p":
      return try Node(.protocolDescriptor, children: [popProtocol()])
    case "P":
      return try Node(.genericTypeMetadataPattern, children: [pop(.type)])
    case "q":
      return try Node(.uniquable, children: [pop()])
    case "Q":
      return try Node(.opaqueTypeDescriptor, children: [pop()])
    case "r":
      return try Node(.typeMetadataCompletionFunction, children: [pop(.type)])
    case "s":
      return try Node(.objCResilientClassStub, children: [pop(.type)])
    case "S":
      return try Node(.protocolSelfConformanceDescriptor, children: [popProtocol()])
    case "t":
      return try Node(.fullObjCResilientClassStub, children: [pop(.type)])
    case "u":
      return try Node(.methodLookupFunction, children: [pop(.type)])
    case "U":
      return try Node(.objCMetadataUpdateFunction, children: [pop(.type)])
    case "V":
      return try Node(.propertyDescriptor, children: [pop(where: \.isEntity)])
    case "X":
      return try parseContextDescriptor()
    case "z":
      return try Node(.canonicalPrespecializedGenericTypeCachingOnceToken, children: [pop(.type)])
    default:
      throw .malformed("a metadata record")
    }
  }

  /// "MX" and the letter after it: the descriptor of a context with no name of its own.
  mutating func parseContextDescriptor() throws(Failure) -> Node {
    switch cursor.next() {
    case "E":
      return try Node(.extensionDescriptor, children: [popContext()])
    case "M":
      return try Node(.moduleDescriptor, children: [popModule()])
    case "Y":
      let discriminator = try pop()
      return try Node(.anonymousDescriptor, children: [popContext(), discriminator])
    case "X":
      return try Node(.anonymousDescriptor, children: [popContext()])
    case "A":
      let path = try popAssociatedTypePath()
      return try Node(.associatedTypeGenericParamRef, children: [pop(.type), path])
    default:
      throw .malformed("a context descriptor")
    }
  }

  /// "W" and the letter after it: a witness table, its accessors, or an outlined value operation.
  mutating func parseWitness() throws(Failure) -> Node {
    let letter = cursor.next()
    switch letter {
    case "C":
      return try Node(.enumCase, children: [pop(where: \.isEntity)])
    case "V":
      return try Node(.valueWitnessTable, children: [pop(.type)])
    case "v":
      let directness: Directness
      switch cursor.next() {
      case "d":
        directness = .direct
      case "i":
        directness = .indirect
      default:
        throw .malformed("a field offset's directness")
      }
      return try Node(
        .fieldOffset,
        children: [Node(.directness, index: directness.rawValue), pop(where: \.isEntity)])
    case "S":
      return try Node(.protocolSelfConformanceWitnessTable, children: [popProtocol()])
    case "P":
      return try Node(.protocolWitnessTable, children: [popProtocolConformance()])
    case "p":
      return try Node(.protocolWitnessTablePattern, children: [popProtocolConformance()])
    case "G":
      return try Node(.genericProtocolWitnessTable, children: [popProtocolConformance()])
    case "I":
      return try Node(
        .genericProtocolWitnessTableInstantiationFunction, children: [popProtocolConformance()])
    case "r":
      return try Node(.resilientProtocolWitnessTable, children: [popProtocolConformance()])
    case "l":
      let conformance = try popProtocolConformance()
      return try Node(.lazyProtocolWitnessTableAccessor, children: [pop(.type), conformance])
    case "L":
      let conformance = try popProtocolConformance()
      return try Node(.lazyProtocolWitnessTableCacheVariable, children: [pop(.type), conformance])
    case "a":
      return try Node(.protocolWitnessTableAccessor, children: [popProtocolConformance()])
    case "t":
      let name = popIfPresent(where: \.isDeclName)
      let conformance = try popProtocolConformance()
      return try Node(
        .associatedTypeMetadataAccessor,
        children: [conformance, required(name, "an associated type's name")])
    case "T":
      let protocolType = popIfPresent(.type)
      let conformingType = try popAssociatedTypePath()
      let conformance = try popProtocolConformance()
      return try Node(
        .associatedTypeWitnessTableAccessor,
        children: [conformance, conformingType, required(protocolType, "a protocol")])
    case "b":
      let protocolType = popIfPresent(.type)
      let conformance = try popProtocolConformance()
      return try Node(
        .baseWitnessTableAccessor, children: [conformance, required(protocolType, "a protocol")])
    case "O":
      return try parseOutlinedOperation()
    case "Z", "z":
      var variables: [Node] = []
      while popIfPresent(.firstElementMarker) != nil {
        variables.append(try pop(where: \.isDeclName))
      }
      let declarations = try Node(.globalVariableOnceDeclList, children: variables.reversed())
      return try Node(
        letter == "Z" ? .globalVariableOnceFunction : .globalVariableOnceToken,
        children: [popContext(), declarations])
    case "J":
      return try parseDifferentiabilityWitness()
    default:
      throw .malformed("a witness")
    }
  }

  /// "WO" and the letter after it: an outlined copy, destroy or enum operation of the type on the stack.
  mutating func parseOutlinedOperation() throws(Failure) -> Node {
    let kind: Kind
    switch cursor.next() {
    case "B":
      kind = .outlinedInitializeWithTakeNoValueWitness
    case "C":
      kind = .outlinedInitializeWithCopyNoValueWitness
    case "D":
      kind = .outlinedAssignWithTakeNoValueWitness
    case "F":
      kind = .outlinedAssignWithCopyNoValueWitness
    case "H":
      kind = .outlinedDestroyNoValueWitness
    case "y":
      kind = .outlinedCopy
    case "e":
      kind = .outlinedConsume
    case "r":
      kind = .outlinedRetain
    case "s":
      kind = .outlinedRelease
    case "b":
      kind = .outlinedInitializeWithTake
    case "c":
      kind = .outlinedInitializeWithCopy
    case "d":
      kind = .outlinedAssignWithTake
    case "f":
      kind = .outlinedAssignWithCopy
    case "h":
      kind = .outlinedDestroy
    case "g":
      kind = .outlinedEnumGetTag
    case let letter? where letter == "i" || letter == "j":
      let enumKind: Kind = letter == "j" ? .outlinedEnumProjectDataForLoad : .outlinedEnumTagStore
      let caseIndex = parseNumberIfPresent()
      let signature = popIfPresent(.dependentGenericSignature)
      return try Node(
        enumKind,
        children: [pop(.type)] + (signature.map { [$0] } ?? []) + [
          required(caseIndex, "an enum case's index")
        ])
    default:
      throw .malformed("an outlined operation")
    }
    let signature = popIfPresent(.dependentGenericSignature)
    return try Node(kind, children: [pop(.type)] + (signature.map { [$0] } ?? []))
  }

  mutating func parseValueWitness() throws(Failure) -> Node {
    guard let first = cursor.next(), let second = cursor.next(),
      let kind = ValueWitnessKind(rawValue: String(first) + String(second))
    else {
      throw .malformed("a value witness")
    }
    return try Node(.valueWitness, children: [Node(.index, index: kind.storedIndex), pop(.type)])
  }
}
