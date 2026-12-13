// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

/// The sugar a bound generic type prints with when synthesizeSugarOnTypes is set.
private enum Sugar {
  case optional
  case implicitlyUnwrappedOptional
  case array
  case dictionary
}

func needsSpaceBefore(_ type: Node) throws(Failure) -> Bool {
  switch type.kind {
  case .type:
    return try needsSpaceBefore(type.firstChild())
  case .functionType, .noEscapeFunctionType, .uncurriedFunctionType, .dependentGenericType:
    return false
  default:
    return true
  }
}

extension Printer {
  mutating func printDelimited(
    _ node: Node, opening: String, closing: String, separator: String = ", ", depth: Int
  ) throws(Failure) {
    output.write(opening)
    try printChildren(of: node, depth: depth, separator: separator)
    output.write(closing)
  }

  mutating func printEnclosed(_ node: Node?, opening: String, closing: String, depth: Int)
    throws(Failure)
  {
    output.write(opening)
    try print(node, depth: depth + 1)
    output.write(closing)
  }

  mutating func printFunctionType(_ function: Node, labels: Node?, depth: Int) throws(Failure) {
    if function.children.count < 2 {
      isValid = false
      return
    }
    switch function.kind {
    case .functionType, .uncurriedFunctionType, .noEscapeFunctionType:
      break
    case .autoClosureType, .escapingAutoClosureType:
      output.write("@autoclosure ")
    case .thinFunctionType:
      output.write("@convention(thin) ")
    case .cFunctionPointer:
      try printConvention("c", of: function, depth: depth)
    case .escapingObjCBlock:
      output.write("@escaping ")
      try printConvention("block", of: function, depth: depth)
    case .objCBlock:
      try printConvention("block", of: function, depth: depth)
    default:
      throw .malformed("\(function.kind) is not a function type")
    }

    let argumentsPosition = function.children.count - 2
    var position = 0
    var isSendable = false
    var isAsync = false
    var hasSendingResult = false
    var differentiability: Differentiability?
    if try function.child(at: position).kind == .clangType {
      position += 1
    }
    if try function.child(at: position).kind == .sendingResultFunctionType {
      position += 1
      hasSendingResult = true
    }
    if try function.child(at: position).kind == .isolatedAnyFunctionType {
      try print(function.childIfPresent(at: position), depth: depth + 1)
      position += 1
    }
    var nonisolatedCaller: Node?
    if try function.child(at: position).kind == .nonIsolatedCallerFunctionType {
      nonisolatedCaller = function.childIfPresent(at: position)
      position += 1
    }
    if try function.child(at: position).kind == .globalActorFunctionType {
      try print(function.childIfPresent(at: position), depth: depth + 1)
      position += 1
    }
    if try function.child(at: position).kind == .differentiableFunctionType {
      differentiability = try Differentiability(stored: function.child(at: position).index)
      position += 1
    }
    var thrownError: Node?
    switch try function.child(at: position).kind {
    case .throwsAnnotation, .typedThrowsAnnotation:
      thrownError = function.childIfPresent(at: position)
      position += 1
    default:
      break
    }
    if try function.child(at: position).kind == .concurrentFunctionType {
      position += 1
      isSendable = true
    }
    if try function.child(at: position).kind == .asyncAnnotation {
      isAsync = true
    }

    switch differentiability {
    case .forward:
      output.write("@differentiable(_forward) ")
    case .reverse:
      output.write("@differentiable(reverse) ")
    case .linear:
      output.write("@differentiable(_linear) ")
    case .normal:
      output.write("@differentiable ")
    case .nonDifferentiable, nil:
      break
    }
    if let nonisolatedCaller {
      try print(nonisolatedCaller, depth: depth + 1)
    }
    if isSendable {
      output.write("@Sendable ")
    }
    try printParameters(
      of: function.child(at: argumentsPosition), labels: labels, depth: depth,
      showingTypes: options.showFunctionArgumentTypes)
    if !options.showFunctionArgumentTypes {
      return
    }
    if isAsync {
      output.write(" async")
    }
    if let thrownError {
      try print(thrownError, depth: depth + 1)
    }
    output.write(" -> ")
    if hasSendingResult {
      output.write("sending ")
    }
    try print(function.childIfPresent(at: argumentsPosition + 1), depth: depth + 1)
  }

  private mutating func printConvention(_ convention: String, of function: Node, depth: Int)
    throws(Failure)
  {
    output.write("@convention(")
    output.write(convention)
    if try function.firstChild().kind == .clangType {
      output.write(", mangledCType: \"")
      try print(function.firstChild(), depth: depth + 1)
      output.write("\"")
    }
    output.write(") ")
  }

  mutating func printParameters(of arguments: Node, labels: Node?, depth: Int, showingTypes: Bool)
    throws(Failure)
  {
    if arguments.kind != .argumentTuple {
      isValid = false
      return
    }
    var parameters = try arguments.firstChild()
    try check(parameters.kind == .type, "parameters that are not a type")
    parameters = try parameters.firstChild()
    if parameters.kind != .tuple {
      if showingTypes {
        try printEnclosed(parameters, opening: "(", closing: ")", depth: depth)
      } else {
        output.write("(_:)")
      }
      return
    }

    let hasLabels = (labels?.children.count ?? 0) > 0
    output.write("(")
    for (position, parameter) in parameters.children.enumerated() {
      if position > 0 && showingTypes {
        output.write(", ")
      }
      try check(parameter.kind == .tupleElement, "a parameter that is not a tuple element")
      if hasLabels {
        output.write(try label(at: position, in: labels))
        output.write(":")
      } else if !showingTypes {
        if let label = parameter.firstChild(ofKind: .tupleElementName) {
          output.write(try label.requiredText)
          output.write(":")
        } else {
          output.write("_:")
        }
      }
      if hasLabels && showingTypes {
        output.write(" ")
      }
      if showingTypes {
        try print(parameter, depth: depth + 1)
      }
    }
    output.write(")")
  }

  private func label(at position: Int, in labels: Node?) throws(Failure) -> String {
    guard let label = labels?.childIfPresent(at: position) else {
      throw .malformed("no label \(position)")
    }
    switch label.kind {
    case .identifier:
      return try label.requiredText
    case .firstElementMarker:
      return "_"
    default:
      throw .malformed("a label that is a \(label.kind)")
    }
  }

  mutating func printReturnType(_ node: Node, depth: Int) throws(Failure) {
    if node.children.count == 0 {
      output.write(try node.requiredText)
    } else {
      try printChildren(of: node, depth: depth)
    }
  }

  mutating func printTupleElement(_ element: Node, depth: Int) throws(Failure) {
    if let label = element.firstChild(ofKind: .tupleElementName) {
      output.write(try label.requiredText)
      output.write(": ")
    }
    let type = try required(element.firstChild(ofKind: .type), "a tuple element with no type")
    try print(type, depth: depth + 1)
    if element.firstChild(ofKind: .variadicMarker) != nil {
      output.write("...")
    }
  }

  mutating func printPackElement(_ element: Node, depth: Int) throws(Failure) {
    output.write("/* level: ")
    output.write(try element.child(at: 1).requiredIndex)
    output.write(" */ ")
    try print("each ", then: element, depth: depth)
  }

  mutating func printBoundGeneric(_ node: Node, depth: Int) throws(Failure) {
    if node.children.count < 2 {
      return
    }
    if node.children.count != 2 || !options.synthesizeSugarOnTypes
      || node.kind == .boundGenericClass
    {
      try printBoundGenericWithoutSugar(node, depth: depth)
      return
    }
    if node.kind == .boundGenericProtocol {
      try printChildren(of: node.childIfPresent(at: 1), depth: depth)
      output.write(" as ")
      try print(node.childIfPresent(at: 0), depth: depth + 1)
      return
    }
    switch try sugar(of: node) {
    case nil:
      try printBoundGenericWithoutSugar(node, depth: depth)
    case .optional:
      try printParenthesizedIfComplex(node.child(at: 1).childIfPresent(at: 0), depth: depth)
      output.write("?")
    case .implicitlyUnwrappedOptional:
      try printParenthesizedIfComplex(node.child(at: 1).childIfPresent(at: 0), depth: depth)
      output.write("!")
    case .array:
      try printSugaredArray(element: node.child(at: 1).childIfPresent(at: 0), depth: depth)
    case .dictionary:
      let arguments = try node.child(at: 1)
      try printSugaredDictionary(
        key: arguments.childIfPresent(at: 0), value: arguments.childIfPresent(at: 1), depth: depth)
    }
  }

  private mutating func printBoundGenericWithoutSugar(_ node: Node, depth: Int) throws(Failure) {
    let arguments = node.childIfPresent(at: 1)
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write("<")
    try printChildren(of: arguments, depth: depth, separator: ", ")
    output.write(">")
  }

  private func sugar(of node: Node) throws(Failure) -> Sugar? {
    if node.children.count == 1 && node.kind == .type {
      return try sugar(of: node.child(at: 0))
    }
    if node.children.count != 2 {
      return nil
    }
    if node.kind != .boundGenericEnum && node.kind != .boundGenericStructure {
      return nil
    }
    let unbound = try node.child(at: 0).child(at: 0)
    let argumentCount = try node.child(at: 1).children.count

    func isSwiftType(_ name: String) throws(Failure) -> Bool {
      let identifier = try unbound.child(at: 1)
      guard identifier.kind == .identifier && identifier.text == name else {
        return false
      }
      let module = try unbound.child(at: 0)
      return module.kind == .module && module.text == stdlibName
    }

    if node.kind == .boundGenericEnum {
      if try isSwiftType("Optional"), argumentCount == 1 {
        return .optional
      }
      if try isSwiftType("ImplicitlyUnwrappedOptional"), argumentCount == 1 {
        return .implicitlyUnwrappedOptional
      }
      return nil
    }
    if try isSwiftType("Array"), argumentCount == 1 {
      return .array
    }
    if try isSwiftType("Dictionary"), argumentCount == 2 {
      return .dictionary
    }
    return nil
  }

  mutating func printSugaredArray(element: Node?, depth: Int) throws(Failure) {
    try printEnclosed(element, opening: "[", closing: "]", depth: depth)
  }

  mutating func printSugaredInlineArray(_ node: Node, depth: Int) throws(Failure) {
    output.write("[")
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(" of ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write("]")
  }

  mutating func printSugaredDictionary(key: Node?, value: Node?, depth: Int) throws(Failure) {
    output.write("[")
    try print(key, depth: depth + 1)
    output.write(" : ")
    try print(value, depth: depth + 1)
    output.write("]")
  }

  mutating func printParenthesizedIfComplex(_ type: Node?, depth: Int) throws(Failure) {
    if try isSimpleType(required(type, "an optional of no type")) {
      try print(type, depth: depth + 1)
    } else {
      try printEnclosed(type, opening: "(", closing: ")", depth: depth)
    }
  }

  private func isSimpleType(_ node: Node) throws(Failure) -> Bool {
    switch node.kind {
    case .associatedType, .associatedTypeRef, .boundGenericClass, .boundGenericEnum,
      .boundGenericStructure,
      .boundGenericProtocol, .boundGenericOtherNominalType, .boundGenericTypeAlias,
      .boundGenericFunction,
      .builtinTypeName, .builtinTupleType, .builtinFixedArray, .builtinBorrow, .class,
      .dependentGenericType,
      .dependentMemberType, .dependentGenericParamType, .dynamicSelf, .enum, .errorType,
      .existentialMetatype,
      .metatype, .metatypeRepresentation, .module, .tuple, .pack, .silPackDirect, .silPackIndirect,
      .constrainedExistentialRequirementList, .constrainedExistentialSelf, .protocol,
      .protocolSymbolicReference,
      .returnType, .silBoxType, .silBoxTypeWithLayout, .structure, .otherNominalType,
      .tupleElementName,
      .typeAlias, .typeList, .labelList, .typeSymbolicReference, .sugaredOptional, .sugaredArray,
      .sugaredInlineArray, .sugaredDictionary, .sugaredParen, .integer, .negativeInteger:
      return true
    case .type:
      return try isSimpleType(node.child(at: 0))
    case .protocolList:
      return try node.child(at: 0).children.count <= 1
    case .protocolListWithAnyObject:
      return try node.child(at: 0).child(at: 0).children.count == 0
    default:
      return false
    }
  }

  mutating func printMetatype(_ node: Node, depth: Int) throws(Failure) {
    var position = 0
    if node.children.count == 2 {
      try print(node.childIfPresent(at: 0), depth: depth + 1)
      output.write(" ")
      position = 1
    }
    let type = try node.child(at: position).child(at: 0)
    try printParenthesizedIfComplex(type, depth: depth)
    switch type.kind {
    case .existentialMetatype, .protocolList, .protocolListWithClass, .protocolListWithAnyObject:
      output.write(".Protocol")
    default:
      output.write(".Type")
    }
  }

  mutating func printExistentialMetatype(_ node: Node, depth: Int) throws(Failure) {
    var position = 0
    if node.children.count == 2 {
      try print(node.childIfPresent(at: 0), depth: depth + 1)
      output.write(" ")
      position = 1
    }
    try print(node.childIfPresent(at: position), depth: depth + 1)
    output.write(".Type")
  }

  mutating func printConstrainedExistential(_ node: Node, depth: Int) throws(Failure) {
    try print("any ", then: node, depth: depth)
    try printEnclosed(node.childIfPresent(at: 1), opening: "<", closing: ">", depth: depth)
  }

  mutating func printProtocolList(_ node: Node, depth: Int) throws(Failure) {
    guard let protocols = node.childIfPresent(at: 0) else {
      return
    }
    if protocols.children.count == 0 {
      output.write("Any")
    } else {
      try printChildren(of: protocols, depth: depth, separator: " & ")
    }
  }

  mutating func printProtocolListWithClass(_ node: Node, depth: Int) throws(Failure) {
    if node.children.count < 2 {
      return
    }
    let protocols = try node.child(at: 0)
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(" & ")
    if protocols.children.count < 1 {
      return
    }
    try printChildren(of: protocols.childIfPresent(at: 0), depth: depth, separator: " & ")
  }

  mutating func printProtocolListWithAnyObject(_ node: Node, depth: Int) throws(Failure) {
    if node.children.count < 1 {
      return
    }
    let protocols = try node.child(at: 0)
    if protocols.children.count < 1 {
      return
    }
    let typeList = try protocols.child(at: 0)
    if typeList.children.count > 0 {
      try printChildren(of: typeList, depth: depth, separator: " & ")
      output.write(" & ")
    }
    if options.displayStdlibModule {
      output.write(stdlibName)
      output.write(".")
    }
    output.write("AnyObject")
  }

  mutating func printAssociatedTypeReference(_ node: Node, depth: Int) throws(Failure) {
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(".")
    output.write(try node.child(at: 1).requiredText)
  }

  mutating func printBuiltinFixedArray(_ node: Node, depth: Int) throws(Failure) {
    output.write("Builtin.FixedArray<")
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(", ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(">")
  }

  mutating func printBoxTypeWithLayout(_ node: Node, depth: Int) throws(Failure) {
    try check(
      node.children.count == 1 || node.children.count == 3,
      "a box type of other than 1 or 3 children")
    let layout = try node.child(at: 0)
    try check(layout.kind == .silBoxLayout, "a box type whose layout is a \(layout.kind)")
    var genericArguments: Node?
    if node.children.count == 3 {
      let signature = try node.child(at: 1)
      try check(
        signature.kind == .dependentGenericSignature,
        "a box type whose signature is a \(signature.kind)")
      let arguments = try node.child(at: 2)
      try check(arguments.kind == .typeList, "a box type whose arguments are a \(arguments.kind)")
      genericArguments = arguments
      try print(signature, depth: depth + 1)
      output.write(" ")
    }
    try print(layout, depth: depth + 1)
    if let genericArguments {
      output.write(" <")
      for position in genericArguments.children.indices {
        if position > 0 {
          output.write(", ")
        }
        try print(genericArguments.childIfPresent(at: position), depth: depth + 1)
      }
      output.write(">")
    }
  }

  mutating func printBoxLayout(_ layout: Node, depth: Int) throws(Failure) {
    output.write("{")
    for position in layout.children.indices {
      if position > 0 {
        output.write(",")
      }
      output.write(" ")
      try print(layout.childIfPresent(at: position), depth: depth + 1)
    }
    output.write(" }")
  }

  mutating func printBoxField(_ field: Node, introducer: String, depth: Int) throws(Failure) {
    output.write(introducer)
    try check(
      field.children.count == 1 && field.childIfPresent(at: 0)?.kind == .type,
      "a box field that is not one type")
    try print(field.childIfPresent(at: 0), depth: depth + 1)
  }

  mutating func printOpaqueType(_ node: Node, depth: Int) throws(Failure) {
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(".")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
  }

  /// No address precedes the index: only a symbolic reference resolver gives one, and there is none.
  mutating func printSymbolicReference(_ reference: Node, named name: String, ifAny: Bool)
    throws(Failure)
  {
    output.write(name)
    output.write(" symbolic reference 0x")
    if ifAny {
      if let index = reference.index {
        output.write(hex: index)
      }
    } else {
      output.write(hex: try reference.requiredIndex)
    }
  }

  mutating func printSymbolicExtendedExistentialType(_ node: Node, depth: Int) throws(Failure) {
    let shape = try node.child(at: 0)
    output.write("symbolic existential type (")
    if shape.kind != .uniqueExtendedExistentialTypeShapeSymbolicReference {
      output.write("non-")
    }
    output.write("unique) 0x")
    output.write(hex: try shape.requiredIndex)
    output.write(" <")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    if node.children.count > 2 {
      output.write(", ")
      try print(node.childIfPresent(at: 2), depth: depth + 1)
    }
    output.write(">")
  }

  mutating func printExtendedExistentialTypeShape(_ node: Node, depth: Int) throws(Failure) {
    let displayedWhereClauses = options.displayWhereClauses
    options.displayWhereClauses = true
    defer { options.displayWhereClauses = displayedWhereClauses }

    var signature: Node?
    let type: Node?
    // Child 2 of a two-child node, not child 1: it keeps the output equal to swift-demangle's.
    if node.children.count == 2 {
      signature = node.childIfPresent(at: 1)
      type = node.childIfPresent(at: 2)
    } else {
      type = node.childIfPresent(at: 1)
    }
    output.write("existential shape for ")
    if let signature {
      try print(signature, depth: depth + 1)
      output.write(" ")
    }
    output.write("any ")
    try print(type, depth: depth + 1)
  }

  mutating func printDifferentiableFunctionType(_ node: Node) throws(Failure) {
    output.write("@differentiable")
    switch Differentiability(stored: try node.requiredIndex) {
    case .forward:
      output.write("(_forward)")
    case .reverse:
      output.write("(reverse)")
    case .linear:
      output.write("(_linear)")
    case .normal, nil:
      break
    case .nonDifferentiable:
      throw .malformed("a differentiable function type that is not differentiable")
    }
    output.write(" ")
  }

  mutating func printGlobalActor(_ node: Node, depth: Int) throws(Failure) {
    if node.children.count > 0 {
      try printEnclosed(node.childIfPresent(at: 0), opening: "@", closing: " ", depth: depth)
    }
  }

  mutating func printTypedThrows(_ node: Node, depth: Int) throws(Failure) {
    output.write(" throws(")
    if node.children.count == 1 {
      try print(node.childIfPresent(at: 0), depth: depth + 1)
    }
    output.write(")")
  }
}
