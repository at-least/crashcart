// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).
// Guards from getsentry/symbolic: Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

/// More words than letters can name are not kept.
let maxWordCount = 26
/// A substitution or standard type repeated past this is refused, as a name of a few bytes could push millions.
let maxRepeatCount = 2048
/// Each nested generic context is one more level of boundGenericArguments; past this the stack would overflow.
let maxGenericNesting = 768
/// What swift-demangle's index parser returns for a malformed index, which a few productions keep and print.
let malformedIndex = -1000

extension Demangler {
  mutating func parseBuiltinType() throws(Failure) -> Node {
    let maxTypeSize = 4096
    func size(_ value: Int?) throws(Failure) -> Int {
      guard let value, value > 0, value <= maxTypeSize else {
        throw .malformed("a builtin type's size")
      }
      return value
    }
    let name: String
    switch cursor.next() {
    case "A":
      name = "Builtin.ImplicitActor"
    case "b":
      name = "Builtin.BridgeObject"
    case "B":
      name = "Builtin.UnsafeValueBuffer"
    case "e":
      name = "Builtin.Executor"
    case "f":
      name = "Builtin.FPIEEE" + String(try size(cursor.readIndex().map { $0 - 1 }))
    case "i":
      name = "Builtin.Int" + String(try size(cursor.readIndex().map { $0 - 1 }))
    case "I":
      name = "Builtin.IntLiteral"
    case "v":
      let elements = try size(cursor.readIndex().map { $0 - 1 })
      let element = try popTypeContent()
      guard element.kind == .builtinTypeName, let elementName = element.text,
        elementName.utf8.starts(with: "Builtin.".utf8)
      else {
        throw .malformed("a builtin vector of no builtin type")
      }
      name =
        "Builtin.Vec\(elements)x" + String(decoding: elementName.utf8.dropFirst(8), as: UTF8.self)
    case "V":
      let element = try pop(.type)
      let size = try pop(.type)
      return try .type(Node(.builtinFixedArray, children: [size, element]))
    case "W":
      return try .type(Node(.builtinBorrow, children: [pop(.type)]))
    case "O":
      name = "Builtin.UnknownObject"
    case "o":
      name = "Builtin.NativeObject"
    case "p":
      name = "Builtin.RawPointer"
    case "j":
      name = "Builtin.Job"
    case "D":
      name = "Builtin.DefaultActorStorage"
    case "d":
      name = "Builtin.NonDefaultDistributedActorStorage"
    case "c":
      name = "Builtin.RawUnsafeContinuation"
    case "t":
      name = "Builtin.SILToken"
    case "w":
      name = "Builtin.Word"
    case "P":
      name = "Builtin.PackIndex"
    case "T":
      return try .type(Node(.builtinTupleType))
    default:
      throw .malformed("a builtin type")
    }
    return try .type(Node(.builtinTypeName, text: name))
  }

  mutating func parseNominalType(_ kind: Kind) throws(Failure) -> Node {
    let name = try pop(where: \.isDeclName)
    let context = try popContext()
    return makeReusable(try .type(Node(kind, children: [context, name])))
  }

  mutating func parseIntegerType() throws(Failure) -> Node {
    if cursor.skip("n") {
      let index = cursor.readIndex() ?? malformedIndex
      return try .type(Node(.negativeInteger, index: UInt64(bitPattern: Int64(-index))))
    }
    let index = cursor.readIndex() ?? malformedIndex
    return try .type(Node(.integer, index: UInt64(bitPattern: Int64(index))))
  }

  mutating func popFunctionType(_ kind: Kind, hasClangType: Bool = false) throws(Failure) -> Node {
    var function = Node(kind)
    if hasClangType, let clangType = parseClangType() {
      try function.append(clangType)
    }
    let attributes: [(Kind) -> Bool] = [
      { $0 == .sendingResultFunctionType },
      {
        $0 == .globalActorFunctionType || $0 == .isolatedAnyFunctionType
          || $0 == .nonIsolatedCallerFunctionType
      },
      { $0 == .differentiableFunctionType },
      { $0 == .throwsAnnotation || $0 == .typedThrowsAnnotation },
      { $0 == .concurrentFunctionType },
      { $0 == .asyncAnnotation },
    ]
    for isAttribute in attributes {
      if let attribute = popIfPresent(where: isAttribute) {
        try function.append(attribute)
      }
    }
    try function.append(popFunctionParameters(.argumentTuple))
    try function.append(popFunctionParameters(.returnType))
    return try .type(function)
  }

  mutating func popFunctionParameters(_ kind: Kind) throws(Failure) -> Node {
    if popIfPresent(.emptyList) != nil {
      return try Node(kind, children: [.type(Node(.tuple))])
    }
    return try Node(kind, children: [pop(.type)])
  }

  /// The argument labels of a function type, or nil where its parameters have none or the labels are not as the
  /// mangling writes them, which leaves the function unlabeled rather than malformed. An old mangling's labels are its
  /// tuple elements' names, which move out of `type` into the labels.
  mutating func popFunctionParameterLabels(of type: inout Node?) throws(Failure) -> Node? {
    if !isOldMangling && popIfPresent(.emptyList) != nil {
      return Node(.labelList)
    }
    guard var labeledType = type, labeledType.kind == .type else {
      return nil
    }
    var function = try labeledType.firstChild()
    var pathToTuple = [0]
    if function.kind == .dependentGenericType {
      function = try function.child(at: 1).firstChild()
      pathToTuple += [1, 0]
    }
    guard function.kind == .functionType || function.kind == .noEscapeFunctionType else {
      return nil
    }
    // lookup: membership of kinds
    let attributes: [Set<Kind>] = [
      [.sendingResultFunctionType], [.globalActorFunctionType], [.isolatedAnyFunctionType],
      [.nonIsolatedCallerFunctionType], [.differentiableFunctionType],
      [.throwsAnnotation, .typedThrowsAnnotation], [.concurrentFunctionType], [.asyncAnnotation],
    ]
    var position = 0
    for attribute in attributes where attribute.contains(try function.child(at: position).kind) {
      position += 1
    }
    pathToTuple += [position, 0, 0]
    let argumentTuple = try function.child(at: position)
    try check(argumentTuple.kind == .argumentTuple, "a function's parameters are an argument tuple")
    let parametersType = try argumentTuple.firstChild()
    try check(parametersType.kind == .type, "a function's parameters are a type")
    let parameters = try parametersType.firstChild()
    let parameterCount = parameters.kind == .tuple ? parameters.children.count : 1
    if parameterCount == 0 {
      return nil
    }
    if isOldMangling && parameters.kind != .tuple {
      return Node(.labelList)
    }

    var labels = Node(.labelList)
    var hasLabels = false
    for position in 0..<parameterCount {
      let label: Node
      if isOldMangling {
        var name: Node?
        try labeledType.update(at: pathToTuple + [position]) { (element) throws(Failure) in
          if let nameIndex = element.children.firstIndex(where: { $0.kind == .tupleElementName }) {
            name = try Node(.identifier, text: element.child(at: nameIndex).requiredText)
            try element.removeChild(at: nameIndex)
          }
        }
        type = labeledType
        label = name ?? Node(.firstElementMarker)
      } else {
        guard let popped = popIfPresent() else {
          return nil
        }
        label = popped
      }
      guard label.kind == .identifier || label.kind == .firstElementMarker else {
        return nil
      }
      try labels.append(label)
      hasLabels = hasLabels || label.kind != .firstElementMarker
    }
    if !hasLabels {
      return Node(.labelList)
    }
    if !isOldMangling {
      try labels.reverseChildren(from: 0)
    }
    return labels
  }

  /// Pops the elements of a list the mangling closes with `_` before its first element, or `y` when it is empty, and
  /// returns them first to last.
  mutating func popList(_ popElement: (inout Demangler) throws(Failure) -> Node) throws(Failure)
    -> [Node]
  {
    if popIfPresent(.emptyList) != nil {
      return []
    }
    var elements: [Node] = []
    var isFirst = false
    while !isFirst {
      isFirst = popIfPresent(.firstElementMarker) != nil
      elements.append(try popElement(&self))
    }
    return elements.reversed()
  }

  mutating func popTuple() throws(Failure) -> Node {
    let elements = try popList { (demangler) throws(Failure) in
      var element = Node(.tupleElement)
      if let variadic = demangler.popIfPresent(.variadicMarker) {
        try element.append(variadic)
      }
      if let name = demangler.popIfPresent(.identifier) {
        try element.append(Node(.tupleElementName, text: name.requiredText))
      }
      try element.append(demangler.pop(.type))
      return element
    }
    return try .type(Node(.tuple, children: elements))
  }

  mutating func popPack() throws(Failure) -> Node {
    try .type(
      Node(.pack, children: popList { (demangler) throws(Failure) in try demangler.pop(.type) }))
  }

  mutating func popSILPack() throws(Failure) -> Node {
    let kind: Kind
    switch cursor.next() {
    case "d":
      kind = .silPackDirect
    case "i":
      kind = .silPackIndirect
    default:
      throw .malformed("a SIL pack's directness")
    }
    return try .type(
      Node(kind, children: popList { (demangler) throws(Failure) in try demangler.pop(.type) }))
  }

  mutating func popTypeList() throws(Failure) -> Node {
    try Node(
      .typeList, children: popList { (demangler) throws(Failure) in try demangler.pop(.type) })
  }

  mutating func parseSpecialType() throws(Failure) -> Node {
    let letter = cursor.next()
    switch letter {
    case "E":
      return try popFunctionType(.noEscapeFunctionType)
    case "A":
      return try popFunctionType(.escapingAutoClosureType)
    case "f":
      return try popFunctionType(.thinFunctionType)
    case "K":
      return try popFunctionType(.autoClosureType)
    case "U":
      return try popFunctionType(.uncurriedFunctionType)
    case "L":
      return try popFunctionType(.escapingObjCBlock)
    case "B":
      return try popFunctionType(.objCBlock)
    case "C":
      return try popFunctionType(.cFunctionPointer)
    case "g", "G":
      let type = try pop(.type)
      if letter == "G", let signature = popIfPresent(.dependentGenericSignature) {
        return try Node(.extendedExistentialTypeShape, children: [signature, type])
      }
      return try Node(.extendedExistentialTypeShape, children: [type])
    case "j":
      return try popSymbolicExtendedExistentialType()
    case "z":
      switch cursor.next() {
      case "B":
        return try popFunctionType(.objCBlock, hasClangType: true)
      case "C":
        return try popFunctionType(.cFunctionPointer, hasClangType: true)
      default:
        throw .malformed("a function type with a Clang type")
      }
    case "o":
      return try .type(Node(.unowned, children: [pop(.type)]))
    case "u":
      return try .type(Node(.unmanaged, children: [pop(.type)]))
    case "w":
      return try .type(Node(.weak, children: [pop(.type)]))
    case "b":
      return try .type(Node(.silBoxType, children: [pop(.type)]))
    case "D":
      return try .type(Node(.dynamicSelf, children: [pop(.type)]))
    case "M":
      let representation = try parseMetatypeRepresentation()
      return try .type(Node(.metatype, children: [representation, pop(.type)]))
    case "m":
      let representation = try parseMetatypeRepresentation()
      return try .type(Node(.existentialMetatype, children: [representation, pop(.type)]))
    case "P":
      let requirements = try popConstrainedExistentialRequirements()
      return try .type(Node(.constrainedExistential, children: [pop(.type), requirements]))
    case "p":
      return try .type(Node(.existentialMetatype, children: [pop(.type)]))
    case "c":
      let superclass = try pop(.type)
      return try .type(Node(.protocolListWithClass, children: [parseProtocolList(), superclass]))
    case "l":
      return try .type(Node(.protocolListWithAnyObject, children: [parseProtocolList()]))
    case "X", "x":
      return try popBoxType(hasGenericSignature: letter == "X")
    case "Y":
      return try parseNominalType(.otherNominalType)
    case "Z":
      let types = try popTypeList()
      let name = try pop(.identifier)
      return try Node(.anonymousContext, children: [name, popContext(), types])
    case "e":
      return try .type(Node(.errorType))
    case "S":
      return try parseSugaredType()
    default:
      throw .malformed("a special type")
    }
  }

  mutating func parseSugaredType() throws(Failure) -> Node {
    switch cursor.next() {
    case "q":
      return try .type(Node(.sugaredOptional, children: [pop(.type)]))
    case "a":
      return try .type(Node(.sugaredArray, children: [pop(.type)]))
    case "A":
      let element = try pop(.type)
      return try .type(Node(.sugaredInlineArray, children: [pop(.type), element]))
    case "D":
      let value = try pop(.type)
      return try .type(Node(.sugaredDictionary, children: [pop(.type), value]))
    case "p":
      return try .type(Node(.sugaredParen, children: [pop(.type)]))
    default:
      throw .malformed("a sugared type")
    }
  }

  mutating func popBoxType(hasGenericSignature: Bool) throws(Failure) -> Node {
    var signatureAndArguments: [Node] = []
    if hasGenericSignature {
      let signature = try pop(.dependentGenericSignature)
      signatureAndArguments = [signature, try popTypeList()]
    }
    var layout = Node(.silBoxLayout)
    for var fieldType in try popTypeList().children {
      try check(fieldType.kind == .type, "a box field is a type")
      var fieldKind = Kind.silBoxImmutableField
      if try fieldType.child(at: 0).kind == .inOut {
        fieldKind = .silBoxMutableField
        fieldType = try .type(
          required(fieldType.child(at: 0).childIfPresent(at: 0), "the type of an inout box field"))
      }
      try layout.append(Node(fieldKind, children: [fieldType]))
    }
    return try .type(Node(.silBoxTypeWithLayout, children: [layout] + signatureAndArguments))
  }

  mutating func popSymbolicExtendedExistentialType() throws(Failure) -> Node {
    let retroactiveConformances = try popRetroactiveConformances()
    var arguments: [Node] = []
    while let type = popIfPresent(.type) {
      arguments.append(type)
    }
    let shape = try pop()
    guard
      shape.kind == .uniqueExtendedExistentialTypeShapeSymbolicReference
        || shape.kind == .nonUniqueExtendedExistentialTypeShapeSymbolicReference
    else {
      throw .malformed("an extended existential of no shape")
    }
    let argumentList = try Node(.typeList, children: arguments.reversed())
    return try .type(
      Node(
        .symbolicExtendedExistentialType,
        children: [shape, argumentList] + (retroactiveConformances.map { [$0] } ?? [])))
  }

  mutating func parseMetatypeRepresentation() throws(Failure) -> Node {
    switch cursor.next() {
    case "t":
      return Node(.metatypeRepresentation, text: "@thin")
    case "T":
      return Node(.metatypeRepresentation, text: "@thick")
    case "o":
      return Node(.metatypeRepresentation, text: "@objc_metatype")
    default:
      throw .malformed("a metatype representation")
    }
  }

  mutating func parseProtocolList() throws(Failure) -> Node {
    var protocols: [Node] = []
    if popIfPresent(.emptyList) == nil {
      var isFirst = false
      repeat {
        isFirst = popIfPresent(.firstElementMarker) != nil
        protocols.append(try popProtocol())
      } while !isFirst
    }
    return try Node(.protocolList, children: [Node(.typeList, children: protocols.reversed())])
  }

  mutating func popConstrainedExistentialRequirements() throws(Failure) -> Node {
    var requirements: [Node] = []
    var isFirst = false
    repeat {
      isFirst = popIfPresent(.firstElementMarker) != nil
      requirements.append(try pop(where: \.isRequirement))
    } while !isFirst
    return try Node(.constrainedExistentialRequirementList, children: requirements.reversed())
  }
}
