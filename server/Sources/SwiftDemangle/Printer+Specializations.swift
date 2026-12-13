// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Printer {
  /// Prints "generic specialization <Swift.Int> of ", or "specialized " once when specializations are not displayed.
  mutating func printSpecialization(
    _ specialization: Node, named name: String, parameterPrefix: String = "", depth: Int
  ) throws(Failure) {
    if !options.displayGenericSpecializations {
      if !printedSpecializedPrefix {
        output.write("specialized ")
        printedSpecializedPrefix = true
      }
      return
    }
    if try specialization.firstChild().kind == .representationChanged {
      output.write("representation changed of ")
      return
    }
    output.write(name)
    output.write(" <")
    var separator = ""
    var argumentNumber: Int64 = 0
    for child in specialization.children {
      switch child.kind {
      case .specializationPassID, .droppedArgument:
        break
      case .isSerialized:
        output.write(separator)
        separator = ", "
        try print(child, depth: depth + 1)
      default:
        if child.hasChildren {
          output.write(separator)
          output.write(parameterPrefix)
          separator = ", "
          switch child.kind {
          case .functionSignatureSpecializationParam:
            output.write("Arg[")
            output.write(argumentNumber)
            output.write("] = ")
            try printSpecializedParameter(child, depth: depth)
          case .functionSignatureSpecializationReturn:
            output.write("Return = ")
            try printSpecializedParameter(child, depth: depth)
          default:
            try print(child, depth: depth + 1)
          }
        }
        argumentNumber += 1
      }
    }
    output.write("> of ")
  }

  /// Prints a function signature specialization's parameter: its kinds, each with the payloads it takes.
  private mutating func printSpecializedParameter(_ parameter: Node, depth: Int) throws(Failure) {
    let end = parameter.children.count
    var position = 0
    var payloadPosition = 0

    func printChild() throws(Failure) {
      try print(parameter.childIfPresent(at: position), depth: depth + 1)
      position += 1
    }

    while position < end {
      guard let stored = try parameter.child(at: position).index else {
        return
      }
      guard let kind = FunctionSignatureParameterKind(stored: stored) else {
        try check(
          !FunctionSignatureParameterChanges(stored: stored).isEmpty,
          "a parameter kind of no known value")
        try printChild()
        continue
      }
      switch kind {
      case .boxToValue, .boxToStack, .inOutToOut:
        try printChild()
      case .constantPropagatedFunction, .constantPropagatedGlobal, .constantPropagatedStruct:
        output.write("[")
        try printChild()
        output.write(" : ")
        try printNextPayload(of: parameter, after: &payloadPosition, kind: kind, depth: depth)
        output.write("]")
      case .constantPropagatedInteger, .constantPropagatedFloat:
        if position + 2 > end {
          return
        }
        output.write("[")
        try printChild()
        output.write(" : ")
        try printChild()
        output.write("]")
      case .constantPropagatedString:
        if position + 2 > end {
          return
        }
        output.write("[")
        try printChild()
        output.write(" : ")
        try printChild()
        output.write("'")
        try printNextPayload(of: parameter, after: &payloadPosition, kind: kind, depth: depth)
        output.write("'")
        output.write("]")
      case .constantPropagatedKeyPath:
        output.write("[")
        try printChild()
        output.write(" : ")
        try printNextPayload(of: parameter, after: &payloadPosition, kind: kind, depth: depth)
        output.write("<")
        try printNextPayload(of: parameter, after: &payloadPosition, kind: kind, depth: depth)
        output.write(",")
        try printNextPayload(of: parameter, after: &payloadPosition, kind: kind, depth: depth)
        output.write(">]")
      case .closurePropagated, .escapingClosurePropagated:
        if position + 2 > end {
          return
        }
        output.write("[")
        try printChild()
        output.write(" : ")
        try printChild()
        output.write(", Argument Types : [")
        while position < end {
          let child = try parameter.child(at: position)
          if child.kind != .type {
            break
          }
          try print(child, depth: depth + 1)
          position += 1
          if position < end, try parameter.child(at: position).text != nil {
            output.write(", ")
          }
        }
        output.write("]")
      case .closurePropagatedSameAsArgument:
        if position + 2 > end {
          return
        }
        output.write("[")
        try printChild()
        output.write(" ")
        try printChild()
        output.write("]")
      }
    }
  }

  /// Prints the first child from `position` on that is neither a parameter kind nor a payload, and moves past it.
  private mutating func printNextPayload(
    of parameter: Node, after position: inout Int, kind: FunctionSignatureParameterKind, depth: Int
  ) throws(Failure) {
    while position < parameter.children.count {
      let child = try parameter.child(at: position)
      position += 1
      if child.kind == .functionSignatureSpecializationParamKind
        || child.kind == .functionSignatureSpecializationParamPayload
      {
        continue
      }
      switch kind {
      case .constantPropagatedInteger, .constantPropagatedFloat:
        guard let text = child.text else {
          return
        }
        output.write(try demangleNested(text, depth: depth + 1))
      case .constantPropagatedString:
        if let text = child.text, text.utf8.first == UInt8(ascii: "_") {
          output.write(String(decoding: text.utf8.dropFirst(), as: UTF8.self))
          return
        }
        try print(child, depth: depth + 1)
      case .constantPropagatedFunction, .constantPropagatedGlobal:
        output.write(try demangleNested(child.requiredText, depth: depth + 1))
      case .constantPropagatedStruct, .constantPropagatedKeyPath, .closurePropagated, .boxToValue,
        .boxToStack,
        .inOutToOut,
        .closurePropagatedSameAsArgument, .escapingClosurePropagated:
        try print(child, depth: depth + 1)
      }
      return
    }
  }

  mutating func printDroppedArgument(_ argument: Node) throws(Failure) {
    output.write("param")
    output.write(try argument.requiredIndex)
    output.write("-removed")
  }

  /// Prints "Swift.Int with P and Q": a specialization's argument and its conformances.
  mutating func printSpecializationArgument(_ argument: Node, depth: Int) throws(Failure) {
    try print(argument.childIfPresent(at: 0), depth: depth + 1)
    for position in 1..<max(argument.children.count, 1) {
      output.write(position == 1 ? " with " : " and ")
      try print(argument.childIfPresent(at: position), depth: depth + 1)
    }
  }

  mutating func printSpecializedParameterPayload(_ payload: Node, depth: Int) throws(Failure) {
    if let text = payload.text {
      output.write(try demangleNested(text, depth: depth + 1))
    } else if let index = payload.index {
      output.write(index)
    }
  }

  mutating func printSpecializedParameterKind(_ node: Node) throws(Failure) {
    let stored = try node.requiredIndex
    let changes = FunctionSignatureParameterChanges(stored: stored)
    if !changes.isEmpty {
      let words = FunctionSignatureParameterChanges.printed.filter { changes.contains($0.change) }
      output.write(words.map(\.words).joined(separator: " and "))
    } else if let kind = FunctionSignatureParameterKind(stored: stored) {
      output.write(kind.description)
    }
  }
}
