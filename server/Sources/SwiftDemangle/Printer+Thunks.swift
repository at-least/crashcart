// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Printer {
  mutating func printUnlessShortened(_ words: String) {
    if !options.shortenThunk {
      output.write(words)
    }
  }

  mutating func printPartialApply(_ node: Node, forwarder: String, depth: Int) throws(Failure) {
    output.write(options.shortenPartialApply ? "partial apply" : forwarder)
    if node.hasChildren {
      output.write(" for ")
      try printChildren(of: node, depth: depth)
    }
  }

  /// Prints "reabstraction thunk [<generic signature> ]from A to B"; its children are the signature when there are
  /// three, then the target type, then the source type.
  mutating func printReabstractionThunk(_ thunk: Node, named name: String, depth: Int)
    throws(Failure)
  {
    if options.shortenThunk {
      output.write("thunk for ")
      try print(thunk.childIfPresent(at: thunk.children.count - 1), depth: depth + 1)
      return
    }
    output.write(name)
    var position = 0
    if thunk.children.count == 3 {
      try print(thunk.childIfPresent(at: 0), depth: depth + 1)
      output.write(" ")
      position = 1
    }
    output.write("from ")
    try print(thunk.childIfPresent(at: position + 1), depth: depth + 1)
    output.write(" to ")
    try print(thunk.childIfPresent(at: position), depth: depth + 1)
  }

  mutating func printReabstractionThunkWithSelf(_ thunk: Node, depth: Int) throws(Failure) {
    output.write("reabstraction thunk ")
    var position = 0
    if thunk.children.count == 4 {
      try print(thunk.childIfPresent(at: 0), depth: depth + 1)
      output.write(" ")
      position = 1
    }
    output.write("from ")
    try print(thunk.childIfPresent(at: position + 2), depth: depth + 1)
    output.write(" to ")
    try print(thunk.childIfPresent(at: position + 1), depth: depth + 1)
    output.write(" self ")
    try print(thunk.childIfPresent(at: position), depth: depth + 1)
  }

  mutating func printReabstractionThunkWithGlobalActor(_ thunk: Node, depth: Int) throws(Failure) {
    try print(thunk.childIfPresent(at: 0), depth: depth + 1)
    output.write(" with global actor constraint ")
    try print(thunk.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printKeyPathAccessorThunk(_ thunk: Node, named name: String, depth: Int)
    throws(Failure)
  {
    try print(name, then: thunk, depth: depth)
    output.write(" : ")
    for position in 1..<max(thunk.children.count, 1) {
      let child = try thunk.child(at: position)
      if child.kind == .isSerialized {
        output.write(", ")
      }
      try print(child, depth: depth + 1)
    }
  }

  /// Prints "key path index equality operator for <signature>(A, B)": the signature, last but for a serialized
  /// marker, prints before the arguments.
  mutating func printKeyPathIndexThunk(_ thunk: Node, operation: String, depth: Int) throws(Failure)
  {
    output.write("key path index ")
    output.write(operation)
    output.write(" operator for ")
    var argumentCount = thunk.children.count
    var last = try thunk.child(at: argumentCount - 1)
    if last.kind == .isSerialized {
      argumentCount -= 1
      last = try thunk.child(at: argumentCount - 1)
    }
    if last.kind == .dependentGenericSignature {
      try print(last, depth: depth + 1)
      argumentCount -= 1
    }
    output.write("(")
    for position in 0..<max(argumentCount, 0) {
      if position != 0 {
        output.write(", ")
      }
      try print(thunk.childIfPresent(at: position), depth: depth + 1)
    }
    output.write(")")
  }

  mutating func printVTableThunk(_ thunk: Node, depth: Int) throws(Failure) {
    output.write("vtable thunk for ")
    try print(thunk.childIfPresent(at: 1), depth: depth + 1)
    output.write(" dispatching to ")
    try print(thunk.childIfPresent(at: 0), depth: depth + 1)
  }

  /// Its children are the original function's (a signature last among them), then the kind, the parameter indices and
  /// the result indices.
  mutating func printAutoDiffFunction(_ node: Node, isVTableThunk: Bool, depth: Int) throws(Failure)
  {
    let children = node.children
    let kindPosition = children.firstIndex { $0.kind == .autoDiffFunctionKind } ?? children.count
    let parameterIndices = node.childIfPresent(at: kindPosition + 1)
    let resultIndices = node.childIfPresent(at: kindPosition + 2)
    if isVTableThunk {
      output.write("vtable thunk for ")
    }
    try print(node.childIfPresent(at: kindPosition), depth: depth + 1)
    output.write(" of ")
    var signature: Node?
    for position in 0..<kindPosition {
      if position == kindPosition - 1, children[position].kind == .dependentGenericSignature {
        signature = children[position]
        break
      }
      try print(children[position], depth: depth + 1)
    }
    if options.shortenThunk {
      return
    }
    output.write(" with respect to parameters ")
    try print(parameterIndices, depth: depth + 1)
    output.write(" and results ")
    try print(resultIndices, depth: depth + 1)
    if let signature, options.displayWhereClauses {
      output.write(" with ")
      try print(signature, depth: depth + 1)
    }
  }

  mutating func printAutoDiffSelfReorderingThunk(_ thunk: Node, depth: Int) throws(Failure) {
    output.write("autodiff self-reordering reabstraction thunk ")
    let fromType = try thunk.child(at: 0)
    let toType = try thunk.child(at: 1)
    if options.shortenThunk {
      output.write("for ")
      try print(fromType, depth: depth + 1)
      return
    }
    var position = 2
    var signature: Node?
    if try thunk.child(at: position).kind == .dependentGenericSignature {
      signature = try thunk.child(at: position)
      position += 1
    }
    output.write("for ")
    try print(thunk.child(at: position), depth: depth + 1)
    if let signature {
      try print(signature, depth: depth + 1)
      output.write(" ")
    }
    output.write(" from ")
    try print(fromType, depth: depth + 1)
    output.write(" to ")
    try print(toType, depth: depth + 1)
  }

  /// Its last four children are the kind, the parameter indices, the result indices and the indices of the parameters
  /// it maps to; what precedes them is the function and, when there are two or more, its type last.
  mutating func printAutoDiffSubsetParametersThunk(_ thunk: Node, depth: Int) throws(Failure) {
    output.write("autodiff subset parameters thunk for ")
    let count = thunk.children.count
    let toParameterIndices = thunk.childIfPresent(at: count - 1)
    let resultIndices = thunk.childIfPresent(at: count - 2)
    let parameterIndices = thunk.childIfPresent(at: count - 3)
    let functionCount = count - 5
    try print(thunk.childIfPresent(at: count - 4), depth: depth + 1)
    output.write(" from ")
    if functionCount == 0 {
      try print(thunk.childIfPresent(at: 0), depth: depth + 1)
    } else {
      for position in 0..<max(functionCount, 0) {
        try print(thunk.childIfPresent(at: position), depth: depth + 1)
      }
    }
    if options.shortenThunk {
      return
    }
    output.write(" with respect to parameters ")
    try print(parameterIndices, depth: depth + 1)
    output.write(" and results ")
    try print(resultIndices, depth: depth + 1)
    output.write(" to parameters ")
    try print(toParameterIndices, depth: depth + 1)
    if functionCount > 0 {
      output.write(" of type ")
      try print(thunk.childIfPresent(at: functionCount), depth: depth + 1)
    }
  }

  mutating func printDifferentiabilityWitness(_ witness: Node, depth: Int) throws(Failure) {
    let fromEnd = try witness.lastChild().kind == .dependentGenericSignature ? 4 : 3
    switch try Differentiability(stored: witness.child(at: witness.children.count - fromEnd).index)
    {
    case .forward:
      output.write("forward-mode")
    case .reverse:
      output.write("reverse-mode")
    case .normal:
      output.write("normal")
    case .linear:
      output.write("linear")
    case .nonDifferentiable:
      throw .malformed("a differentiability witness that is not differentiable")
    case nil:
      break
    }
    output.write(" differentiability witness for ")
    var position = 0
    let count = witness.children.count
    while position < count, try witness.child(at: position).kind != .index {
      try print(witness.childIfPresent(at: position), depth: depth + 1)
      position += 1
    }
    position += 1
    output.write(" with respect to parameters ")
    try print(witness.childIfPresent(at: position), depth: depth + 1)
    position += 1
    output.write(" and results ")
    try print(witness.childIfPresent(at: position), depth: depth + 1)
    position += 1
    if position < count {
      let signature = try witness.child(at: position)
      try check(
        signature.kind == .dependentGenericSignature,
        "a differentiability witness ending in a \(signature.kind)")
      output.write(" with ")
      try print(signature, depth: depth + 1)
    }
  }

  /// Prints "{0, 2}" for "SUS": the positions of its S letters.
  mutating func printIndexSubset(_ subset: Node) throws(Failure) {
    output.write("{")
    var printedAny = false
    for (position, letter) in try subset.requiredText.utf8.enumerated() {
      if letter != UInt8(ascii: "S") {
        try check(letter == UInt8(ascii: "U"), "an index subset letter other than S or U")
        continue
      }
      if printedAny {
        output.write(", ")
      }
      output.write(UInt64(position))
      printedAny = true
    }
    output.write("}")
  }

  mutating func printAsyncResumePartialFunction(_ node: Node, named name: String, depth: Int)
    throws(Failure)
  {
    if options.showAsyncResumePartial {
      try printEnclosed(node.childIfPresent(at: 0), opening: "(", closing: ")", depth: depth)
      output.write(name)
    }
  }

  mutating func printOutlinedObject(_ node: Node, named name: String) throws(Failure) {
    output.write(name)
    output.write(try node.requiredIndex)
    output.write(" of ")
  }

  mutating func printOutlinedValueOperation(_ node: Node, named name: String, depth: Int)
    throws(Failure)
  {
    try print(name, then: node, depth: depth)
    if node.children.count > 1 {
      try print(node.childIfPresent(at: 1), depth: depth + 1)
    }
  }

  mutating func printCompletionHandlerImplementation(_ node: Node, isChecked: Bool, depth: Int)
    throws(Failure)
  {
    if isChecked {
      output.write("checked ")
    }
    output.write("@objc completion handler block implementation for ")
    if node.children.count >= 4 {
      try print(node.childIfPresent(at: 3), depth: depth + 1)
    }
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(" with result type ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    switch try node.child(at: 2).index {
    case 0:
      break
    case 1:
      output.write(" nonzero on error")
    case 2:
      output.write(" zero on error")
    default:
      output.write(" <invalid error flag>")
    }
  }
}
