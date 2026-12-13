// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Printer {
  /// The parts of an impl function type, in the order they print.
  private enum ImplPart: Int, Comparable {
    case attributes
    case parameters
    case results

    static func < (lhs: ImplPart, rhs: ImplPart) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  /// Prints "@callee_guaranteed (@in A) -> (@out B)" with its substitutions after it.
  mutating func printImplFunctionType(_ function: Node, depth: Int) throws(Failure) {
    var patternSubstitutions: Node?
    var invocationSubstitutions: Node?
    var sendingResult: Node?
    var part = ImplPart.attributes

    func advance(to next: ImplPart) throws(Failure) {
      try check(next >= part, "an impl function type whose parts go back")
      while part != next {
        switch part {
        case .attributes:
          if let patternSubstitutions {
            output.write("@substituted ")
            try print(patternSubstitutions.childIfPresent(at: 0), depth: depth + 1)
            output.write(" ")
          }
          output.write("(")
          part = .parameters
        case .parameters:
          output.write(") -> ")
          if let sendingResult {
            try print(sendingResult, depth: depth + 1)
            output.write(" ")
          }
          output.write("(")
          part = .results
        case .results:
          throw .malformed("an impl function type with a part after its results")
        }
      }
    }

    for child in function.children {
      switch child.kind {
      case .implParameter:
        if part == .parameters {
          output.write(", ")
        }
        try advance(to: .parameters)
        try print(child, depth: depth + 1)
      case .implResult, .implYield, .implErrorResult:
        if part == .results {
          output.write(", ")
        }
        try advance(to: .results)
        try print(child, depth: depth + 1)
      case .implPatternSubstitutions:
        patternSubstitutions = child
      case .implInvocationSubstitutions:
        invocationSubstitutions = child
      case .implSendingResult:
        sendingResult = child
      default:
        try check(part == .attributes, "an impl function type attribute after its parameters")
        try print(child, depth: depth + 1)
        output.write(" ")
      }
    }
    try advance(to: .results)
    output.write(")")

    if let patternSubstitutions {
      output.write(" for <")
      try printChildren(of: patternSubstitutions.childIfPresent(at: 1), depth: depth)
      output.write(">")
    }
    if let invocationSubstitutions {
      output.write(" for <")
      try printChildren(of: invocationSubstitutions.childIfPresent(at: 0), depth: depth)
      output.write(">")
    }
  }

  mutating func printImplParameter(_ parameter: Node, depth: Int) throws(Failure) {
    try print(parameter.childIfPresent(at: 0), depth: depth + 1)
    output.write(" ")
    if parameter.children.count == 3 {
      try print(parameter.childIfPresent(at: 1), depth: depth + 1)
    }
    if parameter.children.count == 4 {
      try print(parameter.childIfPresent(at: 1), depth: depth + 1)
      try print(parameter.childIfPresent(at: 2), depth: depth + 1)
    }
    try print(parameter.childIfPresent(at: parameter.children.count - 1), depth: depth + 1)
  }

  mutating func printImplAttributed(_ node: Node, attribute: String, depth: Int) throws(Failure) {
    output.write(attribute)
    try printChildren(of: node, depth: depth, separator: " ")
  }

  mutating func printImplDifferentiability(_ node: Node) throws(Failure) {
    output.write("@differentiable")
    switch Differentiability(stored: try node.requiredIndex) {
    case .normal, nil:
      break
    case .linear:
      output.write("(_linear)")
    case .forward:
      output.write("(_forward)")
    case .reverse:
      output.write("(reverse)")
    case .nonDifferentiable:
      throw .malformed("an impl differentiability that is not differentiable")
    }
  }

  mutating func printImplCoroutineKind(_ node: Node) throws(Failure) {
    let kind = try node.requiredText
    if !kind.isEmpty {
      output.write("@")
      output.write(kind)
    }
  }

  mutating func printImplParameterAttribute(_ node: Node) throws(Failure) {
    let attribute = try node.requiredText
    if !attribute.isEmpty {
      output.write(attribute)
      output.write(" ")
    }
  }

  mutating func printImplFunctionConvention(_ convention: Node, depth: Int) throws(Failure) {
    output.write("@convention(")
    switch convention.children.count {
    case 1:
      output.write(try convention.child(at: 0).requiredText)
    case 2:
      output.write(try convention.child(at: 0).requiredText)
      output.write(", mangledCType: \"")
      try print(convention.childIfPresent(at: 1), depth: depth + 1)
      output.write("\"")
    default:
      throw .malformed("an impl function convention of \(convention.children.count) children")
    }
    output.write(")")
  }

  mutating func printImplInvocationSubstitutions(_ node: Node, depth: Int) throws(Failure) {
    output.write("for <")
    try printChildren(of: node.childIfPresent(at: 0), depth: depth, separator: ", ")
    output.write(">")
  }

  mutating func printImplPatternSubstitutions(_ node: Node, depth: Int) throws(Failure) {
    try print("@substituted ", then: node, depth: depth)
    output.write(" for <")
    try printChildren(of: node.childIfPresent(at: 1), depth: depth, separator: ", ")
    output.write(">")
  }
}
