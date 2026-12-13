// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).
// Guards from getsentry/symbolic: Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

extension Demangler {
  /// "T" and the letter after it: a thunk, a specialization, or an attribute of the function the name ends with.
  mutating func parseThunkOrSpecialization() throws(Failure) -> Node {
    let letter = cursor.next()
    switch letter {
    case "T":
      guard cursor.next() == "I" else {
        throw .malformed("a thunk")
      }
      return try Node(.silThunkIdentity, children: [pop(where: \.isEntity)])
    case "c":
      return try Node(.curryThunk, children: [pop(where: \.isEntity)])
    case "j":
      return try Node(.dispatchThunk, children: [pop(where: \.isEntity)])
    case "q":
      return try Node(.methodDescriptor, children: [pop(where: \.isEntity)])
    case "o":
      return Node(.objCAttribute)
    case "O":
      return Node(.nonObjCAttribute)
    case "D":
      return Node(.dynamicAttribute)
    case "d":
      return Node(.directMethodReferenceAttribute)
    case "E":
      return Node(.distributedThunk)
    case "F":
      return Node(.distributedAccessor)
    case "a":
      return Node(.partialApplyObjCForwarder)
    case "A":
      return Node(.partialApplyForwarder)
    case "m":
      return Node(.mergedFunction)
    case "X":
      return Node(.dynamicallyReplaceableFunctionVar)
    case "x":
      return Node(.dynamicallyReplaceableFunctionKey)
    case "I":
      return Node(.dynamicallyReplaceableFunctionImpl)
    case "Y", "Q":
      let kind: Kind =
        letter == "Q" ? .asyncAwaitResumePartialFunction : .asyncSuspendResumePartialFunction
      return try Node(kind, children: [parseNumber()])
    case "C":
      return try Node(.coroutineContinuationPrototype, children: [pop(.type)])
    case "z", "Z":
      let flags = parseNumberIfPresent()
      let signature = popIfPresent(.dependentGenericSignature)
      let resultType = popIfPresent(.type)
      let implType = popIfPresent(.type)
      let kind: Kind =
        letter == "z" ? .objCAsyncCompletionHandlerImpl : .checkedObjCAsyncCompletionHandlerImpl
      var handler = try Node(
        kind,
        children: [
          required(implType, "a completion handler's type"), required(resultType, "its result"),
          required(flags, "its flags"),
        ])
      if let signature {
        try handler.append(signature)
      }
      return handler
    case "V":
      let base = try pop(where: \.isEntity)
      return try Node(.vTableThunk, children: [pop(where: \.isEntity), base])
    case "W":
      let entity = try pop(where: \.isEntity)
      return try Node(.protocolWitness, children: [popProtocolConformance(), entity])
    case "S":
      return try Node(.protocolSelfConformanceWitness, children: [pop(where: \.isEntity)])
    case "R", "r", "y":
      let kind: Kind =
        switch letter {
        case "R": .reabstractionThunkHelper
        case "y": .reabstractionThunkHelperWithSelf
        default: .reabstractionThunk
        }
      // Each of these operands is left out where the stack lacks it.
      var thunk = Node(kind)
      if let signature = popIfPresent(.dependentGenericSignature) {
        try thunk.append(signature)
      }
      for _ in 0..<(kind == .reabstractionThunkHelperWithSelf ? 3 : 2) {
        if let type = popIfPresent(.type) {
          try thunk.append(type)
        }
      }
      return thunk
    case "g":
      return try parseGenericSpecialization(.genericSpecialization)
    case "G":
      return try parseGenericSpecialization(.genericSpecializationNotReAbstracted)
    case "B":
      return try parseGenericSpecialization(.genericSpecializationInResilienceDomain)
    case "t":
      return try parseGenericSpecializationWithDroppedArguments()
    case "s":
      return try parseGenericSpecialization(.genericSpecializationPrespecialized)
    case "i":
      return try parseGenericSpecialization(.inlinedGenericFunction)
    case "p", "P":
      var specialization = try parseSpecializationAttributes(
        letter == "p" ? .genericPartialSpecialization : .genericPartialSpecializationNotReAbstracted
      )
      try specialization.append(Node(.genericSpecializationParam, children: [pop(.type)]))
      return specialization
    case "f":
      return try parseFunctionSignatureSpecialization()
    case "K", "k":
      return try parseKeyPathAccessorThunk(isGetter: letter == "K")
    case "l":
      return try Node(.associatedTypeDescriptor, children: [popAssociatedTypeName()])
    case "L":
      return try Node(.protocolRequirementsBaseDescriptor, children: [popProtocol()])
    case "M":
      return try Node(.defaultAssociatedTypeMetadataAccessor, children: [popAssociatedTypeName()])
    case "n", "N":
      let requirement = try popProtocol()
      let subject = try popAssociatedConformanceSubject()
      let kind: Kind =
        letter == "n" ? .associatedConformanceDescriptor : .defaultAssociatedConformanceAccessor
      return try Node(kind, children: [pop(.type), subject, requirement])
    case "b":
      let requirement = try popProtocol()
      return try Node(.baseConformanceDescriptor, children: [pop(.type), requirement])
    case "H", "h":
      return try parseKeyPathEqualityThunk(isEquals: letter == "H")
    case "v":
      let index = try required(cursor.readIndex(), "an outlined variable's index")
      // The letter after the index is read even where it is not "r".
      let kind: Kind = cursor.next() == "r" ? .outlinedReadOnlyObject : .outlinedVariable
      return Node(kind, index: UInt64(index))
    case "e":
      return Node(.outlinedBridgedMethod, text: try parseBridgedMethodParameters())
    case "u":
      return Node(.asyncFunctionPointer)
    case "U":
      let globalActor = try pop(.type)
      return try Node(.reabstractionThunkHelperWithGlobalActor, children: [pop(), globalActor])
    case "J":
      switch cursor.peek() {
      case "S":
        cursor.next()
        return try parseAutoDiffSubsetParametersThunk()
      case "O":
        cursor.next()
        return try parseAutoDiffSelfReorderingReabstractionThunk()
      case "V":
        cursor.next()
        return try parseAutoDiffFunction(.autoDiffDerivativeVTableThunk)
      default:
        return try parseAutoDiffFunction(.autoDiffFunction)
      }
    case "w":
      switch cursor.next() {
      case "b":
        return Node(.backDeploymentThunk)
      case "B":
        return Node(.backDeploymentFallback)
      case "c":
        return Node(.coroFunctionPointer)
      case "d":
        return Node(.defaultOverride)
      case "S":
        return Node(.hasSymbolQuery)
      default:
        throw .malformed("a function attribute")
      }
    default:
      throw .malformed("a thunk or specialization")
    }
  }

  mutating func parseKeyPathAccessorThunk(isGetter: Bool) throws(Failure) -> Node {
    let kind: Kind =
      if cursor.skip("mu") {
        .keyPathUnappliedMethodThunkHelper
      } else if cursor.skip("MA") {
        .keyPathAppliedMethodThunkHelper
      } else if isGetter {
        .keyPathGetterThunkHelper
      } else {
        .keyPathSetterThunkHelper
      }
    let isSerialized = cursor.skip("q")
    var types: [Node] = []
    var node = try pop()
    guard node.kind == .type else {
      throw .malformed("a key path thunk without a type")
    }
    while node.kind == .type {
      types.append(node)
      node = try pop()
    }
    var thunk =
      if node.kind == .dependentGenericSignature {
        try Node(kind, children: [pop(), node])
      } else {
        try Node(kind, children: [node])
      }
    for type in types.reversed() {
      try thunk.append(type)
    }
    if isSerialized {
      try thunk.append(Node(.isSerialized))
    }
    return thunk
  }

  mutating func parseKeyPathEqualityThunk(isEquals: Bool) throws(Failure) -> Node {
    let isSerialized = cursor.skip("q")
    var signature: Node?
    var types: [Node] = []
    let first = try pop()
    switch first.kind {
    case .dependentGenericSignature:
      signature = first
    case .type:
      types.append(first)
    default:
      throw .malformed("a key path equality thunk of a \(first.kind)")
    }
    while let node = popIfPresent() {
      guard node.kind == .type else {
        throw .malformed("a key path equality thunk of a \(node.kind)")
      }
      types.append(node)
    }
    var thunk = try Node(
      isEquals ? .keyPathEqualsThunkHelper : .keyPathHashThunkHelper, children: types.reversed())
    if let signature {
      try thunk.append(signature)
    }
    if isSerialized {
      try thunk.append(Node(.isSerialized))
    }
    return thunk
  }

  /// A bridged method's parameter letters: its kind, then a letter a parameter.
  mutating func parseBridgedMethodParameters() throws(Failure) -> String {
    if cursor.skip("_") {
      throw .malformed("a bridged method without parameters")
    }
    guard let kind = cursor.next(), kind == "o" || kind == "p" || kind == "a" || kind == "m" else {
      throw .malformed("a bridged method's kind")
    }
    var parameters = String(kind)
    while !cursor.skip("_") {
      guard let letter = cursor.next(), letter == "n" || letter == "b" || letter == "g" else {
        throw .malformed("a bridged method's parameter")
      }
      parameters.unicodeScalars.append(letter)
    }
    return parameters
  }

  mutating func parseSpecializationAttributes(_ kind: Kind) throws(Failure) -> Node {
    // Swift before 6.3 wrote 'm' here for MetatypeParamsRemoved; skipping it keeps those names demangling.
    _ = cursor.skip("m")
    let isSerialized = cursor.skip("q")
    let asyncRemoved = cursor.skip("a")
    let representationChanged = cursor.skip("r")
    guard let pass = cursor.next(), isDigit(pass) else {
      throw .malformed("a specialization's pass")
    }
    var specialization = Node(kind)
    if isSerialized {
      try specialization.append(Node(.isSerialized))
    }
    if asyncRemoved {
      try specialization.append(Node(.asyncRemoved))
    }
    if representationChanged {
      try specialization.append(Node(.representationChanged))
    }
    try specialization.append(
      Node(.specializationPassID, index: UInt64(pass.value - UInt32(UInt8(ascii: "0")))))
    return specialization
  }

  mutating func parseGenericSpecialization(_ kind: Kind, droppedArguments: [Node] = [])
    throws(Failure) -> Node
  {
    var specialization = try parseSpecializationAttributes(kind)
    for argument in droppedArguments {
      try specialization.append(argument)
    }
    for type in try popTypeList().children {
      try specialization.append(Node(.genericSpecializationParam, children: [type]))
    }
    return specialization
  }

  mutating func parseGenericSpecializationWithDroppedArguments() throws(Failure) -> Node {
    try cursor.stepBack()
    var droppedArguments: [Node] = []
    while cursor.skip("t") {
      let index = cursor.readNatural().map { UInt64($0 + 1) } ?? 0
      droppedArguments.append(Node(.droppedArgument, index: index))
    }
    let kind: Kind
    switch cursor.next() {
    case "g":
      kind = .genericSpecialization
    case "G":
      kind = .genericSpecializationNotReAbstracted
    case "B":
      kind = .genericSpecializationInResilienceDomain
    default:
      throw .malformed("a specialization with dropped arguments")
    }
    return try parseGenericSpecialization(kind, droppedArguments: droppedArguments)
  }

  /// "Tf": a parameter a letter until "_", then the result's unless "n"; a parameter whose values were propagated
  /// takes the types and names of those values from the stack.
  mutating func parseFunctionSignatureSpecialization() throws(Failure) -> Node {
    var specialization = try parseSpecializationAttributes(.functionSignatureSpecialization)
    if try specialization.firstChild().kind == .representationChanged {
      return specialization
    }
    while !cursor.skip("_") {
      try specialization.append(parseSpecializedParameter(.functionSignatureSpecializationParam))
    }
    if !cursor.skip("n") {
      try specialization.append(parseSpecializedParameter(.functionSignatureSpecializationReturn))
    }

    for position in specialization.children.indices.reversed() {
      try specialization.updateChild(at: position) { (parameter) throws(Failure) in
        guard parameter.kind == .functionSignatureSpecializationParam else {
          return
        }
        let fixedCount = parameter.children.count
        for kindNode in parameter.children.reversed()
        where kindNode.kind == .functionSignatureSpecializationParamKind {
          switch kindNode.index.flatMap(FunctionSignatureParameterKind.init(rawValue:)) {
          case .closurePropagated, .escapingClosurePropagated:
            while let type = popIfPresent(.type) {
              try parameter.append(type)
            }
          case .constantPropagatedKeyPath:
            try parameter.append(pop(.type))
            try parameter.append(pop(.type))
          case .constantPropagatedStruct:
            try parameter.append(pop(.type))
            continue
          case .constantPropagatedFunction, .constantPropagatedGlobal, .constantPropagatedString:
            break
          default:
            continue
          }
          try parameter.append(pop(.identifier))
        }
        try parameter.reverseChildren(from: fixedCount)
      }
    }
    return specialization
  }

  mutating func parseSpecializedParameter(_ kind: Kind) throws(Failure) -> Node {
    var parameter = Node(kind)
    func change(_ kind: FunctionSignatureParameterKind) -> Node {
      Node(.functionSignatureSpecializationParamKind, index: kind.rawValue)
    }
    switch cursor.next() {
    case "n":
      break
    case "c":
      try parameter.append(change(.closurePropagated))
    case "E":
      try parameter.append(change(.escapingClosurePropagated))
    case "C":
      try parameter.append(change(.closurePropagatedSameAsArgument))
      let argument = try required(cursor.readNatural(), "the argument a closure is the same as")
      try parameter.append(
        Node(.functionSignatureSpecializationParamPayload, index: UInt64(argument)))
    case "p":
      try parseConstantPropagations(into: &parameter)
    case "e":
      try parameter.append(
        parseParameterChanges(
          .existentialToGeneric, then: [.dead, .ownedToGuaranteed, .guaranteedToOwned, .exploded]))
    case "d":
      try parameter.append(
        parseParameterChanges(.dead, then: [.ownedToGuaranteed, .guaranteedToOwned, .exploded]))
    case "g":
      try parameter.append(parseParameterChanges(.ownedToGuaranteed, then: [.exploded]))
    case "o":
      try parameter.append(parseParameterChanges(.guaranteedToOwned, then: [.exploded]))
    case "x":
      try parameter.append(parseParameterChanges(.exploded, then: []))
    case "i":
      try parameter.append(change(.boxToValue))
    case "s":
      try parameter.append(change(.boxToStack))
    case "r":
      try parameter.append(change(.inOutToOut))
    default:
      throw .malformed("a specialized parameter")
    }
    return parameter
  }

  /// "p" and a letter for each constant propagated into the parameter.
  mutating func parseConstantPropagations(into parameter: inout Node) throws(Failure) {
    func change(_ kind: FunctionSignatureParameterKind) -> Node {
      Node(.functionSignatureSpecializationParamKind, index: kind.rawValue)
    }
    // A "p" with no propagation after it keeps the letter it read: stepping back onto it at the name's end would
    // read the same "p" forever.
    var hasPropagation = false
    while true {
      switch cursor.next() {
      case "S":
        try parameter.append(change(.constantPropagatedStruct))
      case "f":
        try parameter.append(change(.constantPropagatedFunction))
      case "g":
        try parameter.append(change(.constantPropagatedGlobal))
      case "i":
        try parameter.append(change(.constantPropagatedInteger))
        try parameter.append(parseDecimalPayload())
      case "d":
        try parameter.append(change(.constantPropagatedFloat))
        try parameter.append(parseDecimalPayload())
      case "s":
        let encoding: String
        switch cursor.next() {
        case "b":
          encoding = "u8"
        case "w":
          encoding = "u16"
        case "c":
          encoding = "objc"
        default:
          throw .malformed("a constant string's encoding")
        }
        try parameter.append(change(.constantPropagatedString))
        try parameter.append(Node(.functionSignatureSpecializationParamPayload, text: encoding))
      case "k":
        try parameter.append(change(.constantPropagatedKeyPath))
      default:
        if hasPropagation {
          try cursor.stepBack()
        }
        return
      }
      hasPropagation = true
    }
  }

  mutating func parseDecimalPayload() throws(Failure) -> Node {
    var digits = ""
    while let character = cursor.peek(), isDigit(character) {
      digits.unicodeScalars.append(character)
      cursor.next()
    }
    if digits.isEmpty {
      throw .malformed("a propagated constant's digits")
    }
    return Node(.functionSignatureSpecializationParamPayload, text: digits)
  }

  mutating func parseParameterChanges(
    _ first: FunctionSignatureParameterChanges, then later: [FunctionSignatureParameterChanges]
  ) -> Node {
    var changes = first
    for change in later where cursor.skip(change.mangledLetter) {
      changes.insert(change)
    }
    return Node(.functionSignatureSpecializationParamKind, index: changes.rawValue)
  }

  mutating func parseAutoDiffFunction(_ kind: Kind) throws(Failure) -> Node {
    var operands: [Node] = []
    while let operand = popIfPresent() {
      operands.append(operand)
    }
    var function = try Node(kind, children: operands.reversed())
    try function.append(parseAutoDiffFunctionKind())
    try function.append(parseIndexSubset())
    try expect("p")
    try function.append(parseIndexSubset())
    try expect("r")
    return function
  }

  mutating func parseAutoDiffSubsetParametersThunk() throws(Failure) -> Node {
    // A thunk with no operands would have the printer count its children down from index -1.
    var operands = [try pop()]
    while let operand = popIfPresent() {
      operands.append(operand)
    }
    var thunk = try Node(.autoDiffSubsetParametersThunk, children: operands.reversed())
    try thunk.append(parseAutoDiffFunctionKind())
    try thunk.append(parseIndexSubset())
    try expect("p")
    try thunk.append(parseIndexSubset())
    try expect("r")
    try thunk.append(parseIndexSubset())
    try expect("P")
    return thunk
  }

  mutating func parseAutoDiffSelfReorderingReabstractionThunk() throws(Failure) -> Node {
    var operands: [Node] = []
    if let signature = popIfPresent(.dependentGenericSignature) {
      operands.append(signature)
    }
    operands.append(try pop(.type))
    operands.append(try pop(.type))
    var thunk = try Node(.autoDiffSelfReorderingReabstractionThunk, children: operands.reversed())
    try thunk.append(parseAutoDiffFunctionKind())
    return thunk
  }

  mutating func parseDifferentiabilityWitness() throws(Failure) -> Node {
    let signature = popIfPresent(.dependentGenericSignature)
    var operands: [Node] = []
    while let operand = popIfPresent() {
      operands.append(operand)
    }
    var witness = try Node(.differentiabilityWitness, children: operands.reversed())
    let differentiability = try required(
      Differentiability(mangled: cursor.next()), "a differentiability")
    try witness.append(Node(.index, index: UInt64(differentiability.rawValue)))
    try witness.append(parseIndexSubset())
    try expect("p")
    try witness.append(parseIndexSubset())
    try expect("r")
    if let signature {
      try witness.append(signature)
    }
    return witness
  }

  mutating func parseAutoDiffFunctionKind() throws(Failure) -> Node {
    let kind = try required(
      AutoDiffFunctionKind(mangled: cursor.next()), "an autodiff function kind")
    return Node(.autoDiffFunctionKind, index: UInt64(kind.rawValue))
  }

  mutating func parseIndexSubset() throws(Failure) -> Node {
    var subset = ""
    while let character = cursor.peek(), character == "S" || character == "U" {
      subset.unicodeScalars.append(character)
      cursor.next()
    }
    if subset.isEmpty {
      throw .malformed("an empty index subset")
    }
    return Node(.indexSubset, text: subset)
  }

  mutating func expect(_ letter: Unicode.Scalar) throws(Failure) {
    if !cursor.skip(letter) {
      throw .malformed("\(letter) expected")
    }
  }
}
