// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Demangler {
  /// "I": a SIL function type, its attributes, then a convention letter for each parameter, result, yield and error,
  /// whose types the stack holds in the same order.
  mutating func parseImplFunctionType() throws(Failure) -> Node {
    var function = Node(.implFunctionType)

    if cursor.skip("s") {
      let (typeLists, retroactiveConformances) = try popBoundGenericArguments()
      let signature = try pop(.dependentGenericSignature)
      try check(typeLists.count == 1, "pattern substitutions are one list")
      var substitutions = try Node(.implPatternSubstitutions, children: [signature, typeLists[0]])
      if let retroactiveConformances {
        try substitutions.append(retroactiveConformances)
      }
      try function.append(substitutions)
    }
    if cursor.skip("I") {
      let (typeLists, retroactiveConformances) = try popBoundGenericArguments()
      guard typeLists.count == 1 else {
        throw .malformed("invocation substitutions are \(typeLists.count) lists")
      }
      var substitutions = try Node(.implInvocationSubstitutions, children: [typeLists[0]])
      if let retroactiveConformances {
        try substitutions.append(retroactiveConformances)
      }
      try function.append(substitutions)
    }

    var signature = popIfPresent(.dependentGenericSignature)
    if let generic = signature, cursor.skip("P") {
      signature = Node(.dependentPseudogenericSignature, contentsOf: generic)
    }
    if cursor.skip("e") {
      try function.append(Node(.implEscaping))
    }
    if cursor.skip("A") {
      try function.append(Node(.implErasedIsolation))
    }
    if cursor.skip("N") {
      try function.append(Node(.implNonisolatedNonsendingIsolation))
    }
    if let differentiability = Differentiability(mangled: cursor.peek()) {
      cursor.next()
      try function.append(
        Node(.implDifferentiabilityKind, index: UInt64(differentiability.rawValue)))
    }

    let callee: String
    switch cursor.next() {
    case "y":
      callee = "@callee_unowned"
    case "g":
      callee = "@callee_guaranteed"
    case "x":
      callee = "@callee_owned"
    case "t":
      callee = "@convention(thin)"
    default:
      throw .malformed("a SIL function's callee convention")
    }
    try function.append(Node(.implConvention, text: callee))

    if let convention = try parseImplFunctionConvention() {
      try function.append(convention)
    }

    let coroutineKind: String? =
      if cursor.skip("A") {
        "yield_once"
      } else if cursor.skip("I") {
        "yield_once_2"
      } else if cursor.skip("G") {
        "yield_many"
      } else {
        nil
      }
    if let coroutineKind {
      try function.append(Node(.implCoroutineKind, text: coroutineKind))
    }
    if cursor.skip("h") {
      try function.append(Node(.implFunctionAttribute, text: "@Sendable"))
    }
    if cursor.skip("H") {
      try function.append(Node(.implFunctionAttribute, text: "@async"))
    }
    if cursor.skip("T") {
      try function.append(Node(.implSendingResult))
    }
    if let signature {
      try function.append(signature)
    }

    var typedCount = 0
    while var parameter = try parseImplParameterConvention(.implParameter) {
      try parameter.append(parseImplDifferentiability())
      if cursor.skip("T") {
        try parameter.append(Node(.implParameterSending, text: "sending"))
      }
      if cursor.skip("I") {
        try parameter.append(Node(.implParameterIsolated, text: "isolated"))
      }
      if cursor.skip("L") {
        try parameter.append(
          Node(.implParameterImplicitLeading, text: "sil_implicit_leading_param"))
      }
      try function.append(parameter)
      typedCount += 1
    }
    while var result = try parseImplResultConvention(.implResult) {
      try result.append(parseImplDifferentiability())
      try function.append(result)
      typedCount += 1
    }
    while cursor.skip("Y") {
      try function.append(
        required(parseImplParameterConvention(.implYield), "a yield's convention"))
      typedCount += 1
    }
    if cursor.skip("z") {
      try function.append(
        required(parseImplResultConvention(.implErrorResult), "an error's convention"))
      typedCount += 1
    }
    if !cursor.skip("_") {
      throw .malformed("a SIL function type is not closed")
    }

    // The types are on the stack in the order of their conventions, so the last convention's comes off first.
    let childCount = function.children.count
    for offset in 0..<typedCount {
      let type = try pop(.type)
      try function.updateChild(at: childCount - offset - 1) { (convention) throws(Failure) in
        try convention.append(type)
      }
    }
    return try .type(function)
  }

  mutating func parseImplFunctionConvention() throws(Failure) -> Node? {
    let name: String
    var hasClangType = false
    switch cursor.next() {
    case "B":
      name = "block"
    case "C":
      name = "c"
    case "z":
      switch cursor.next() {
      case "B":
        (name, hasClangType) = ("block", true)
      case "C":
        (name, hasClangType) = ("c", true)
      default:
        try cursor.stepBack()
        try cursor.stepBack()
        return nil
      }
    case "M":
      name = "method"
    case "O":
      name = "objc_method"
    case "K":
      name = "closure"
    case "W":
      name = "witness_method"
    default:
      try cursor.stepBack()
      return nil
    }
    var convention = try Node(
      .implFunctionConvention, children: [Node(.implFunctionConventionName, text: name)])
    if hasClangType, let clangType = parseClangType() {
      try convention.append(clangType)
    }
    return convention
  }

  /// A parameter's convention, or nil where the next letter is none, which ends the parameters.
  mutating func parseImplParameterConvention(_ kind: Kind) throws(Failure) -> Node? {
    let convention: String
    switch cursor.next() {
    case "i":
      convention = "@in"
    case "c":
      convention = "@in_constant"
    case "l":
      convention = "@inout"
    case "b":
      convention = "@inout_aliasable"
    case "n":
      convention = "@in_guaranteed"
    case "X":
      convention = "@in_cxx"
    case "x":
      convention = "@owned"
    case "g":
      convention = "@guaranteed"
    case "e":
      convention = "@deallocating"
    case "y":
      convention = "@unowned"
    case "v":
      convention = "@pack_owned"
    case "p":
      convention = "@pack_guaranteed"
    case "m":
      convention = "@pack_inout"
    default:
      try cursor.stepBack()
      return nil
    }
    return try Node(kind, children: [Node(.implConvention, text: convention)])
  }

  /// A result's convention, or nil where the next letter is none, which ends the results.
  mutating func parseImplResultConvention(_ kind: Kind) throws(Failure) -> Node? {
    let convention: String
    switch cursor.next() {
    case "r":
      convention = "@out"
    case "o":
      convention = "@owned"
    case "d":
      convention = "@unowned"
    case "u":
      convention = "@unowned_inner_pointer"
    case "a":
      convention = "@autoreleased"
    case "k":
      convention = "@pack_out"
    case "l":
      convention = "@guaranteed_address"
    case "g":
      convention = "@guaranteed"
    case "m":
      convention = "@inout"
    default:
      try cursor.stepBack()
      return nil
    }
    return try Node(kind, children: [Node(.implConvention, text: convention)])
  }

  mutating func parseImplDifferentiability() -> Node {
    Node(.implParameterResultDifferentiability, text: cursor.skip("w") ? "@noDerivative" : "")
  }

  /// A Clang type's mangling, or nil where none is written, which leaves the function without one.
  mutating func parseClangType() -> Node? {
    guard let length = cursor.readNatural(), length > 0, let mangling = cursor.take(length) else {
      return nil
    }
    return Node(.clangType, text: String(decoding: mangling, as: UTF8.self))
  }

  mutating func parseDifferentiableFunctionType() throws(Failure) -> Node {
    let kind = try required(Differentiability(mangled: cursor.next()), "a differentiability")
    return Node(.differentiableFunctionType, index: UInt64(kind.rawValue))
  }
}
