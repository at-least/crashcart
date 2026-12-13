// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Printer {
  /// Prints "<A, each B, let C: Swift.Int where A: P>": the parameter counts of each depth come first, then the
  /// markers of pack and value parameters, then the requirements.
  mutating func printGenericSignature(_ signature: Node, depth: Int) throws(Failure) {
    output.write("<")
    let children = signature.children
    var depthCount = 0
    while depthCount < children.count, children[depthCount].kind == .dependentGenericParamCount {
      depthCount += 1
    }
    var firstRequirement = depthCount
    while firstRequirement < children.count {
      var child = children[firstRequirement]
      if child.kind == .type {
        child = try child.child(at: 0)
      }
      if child.kind != .dependentGenericParamPackMarker
        && child.kind != .dependentGenericParamValueMarker
      {
        break
      }
      firstRequirement += 1
    }
    let markers = children[depthCount..<firstRequirement]

    /// The marker's parameter type when it marks the parameter at `index` of `parameterDepth`.
    func markedType(
      _ marker: Node, kind: Kind, parameterDepth: UInt32, index: UInt32
    ) throws(Failure) -> Node? {
      guard marker.kind == kind else {
        return nil
      }
      let type = try marker.child(at: 0)
      guard type.kind == .type else {
        return nil
      }
      let parameter = try type.child(at: 0)
      guard parameter.kind == .dependentGenericParamType,
        try UInt64(index) == parameter.child(at: 0).index,
        try UInt64(parameterDepth) == parameter.child(at: 1).index
      else {
        return nil
      }
      return type
    }

    for parameterDepth in 0..<depthCount {
      if parameterDepth != 0 {
        output.write("><")
      }
      let count = try UInt32(truncatingIfNeeded: children[parameterDepth].requiredIndex)
      var index: UInt32 = 0
      while index < count {
        if index != 0 {
          output.write(", ")
        }
        // A malformed name can claim a huge count.
        if index >= 128 {
          output.write("...")
          break
        }
        let depthOfParameter = UInt32(parameterDepth)
        for marker in markers {
          if try markedType(
            marker, kind: .dependentGenericParamPackMarker, parameterDepth: depthOfParameter,
            index: index)
            != nil
          {
            output.write("each ")
            break
          }
        }
        var valueType: Node?
        var isValue = false
        for marker in markers {
          if let type = try markedType(
            marker, kind: .dependentGenericParamValueMarker, parameterDepth: depthOfParameter,
            index: index)
          {
            isValue = true
            valueType = type.childIfPresent(at: 1)
            break
          }
        }
        if isValue {
          output.write("let ")
        }
        output.write(genericParameterName(depth: UInt64(parameterDepth), index: UInt64(index)))
        if let valueType {
          output.write(": ")
          try print(valueType, depth: depth + 1)
        }
        index += 1
      }
    }

    if firstRequirement != children.count && options.displayWhereClauses {
      output.write(" where ")
      for position in firstRequirement..<children.count {
        if position > firstRequirement {
          output.write(", ")
        }
        try print(signature.childIfPresent(at: position), depth: depth + 1)
      }
    }
    output.write(">")
  }

  mutating func printRequirement(_ requirement: Node, relation: String, depth: Int) throws(Failure)
  {
    try print(requirement.childIfPresent(at: 0), depth: depth + 1)
    output.write(relation)
    try print(requirement.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printSameShapeRequirement(_ requirement: Node, depth: Int) throws(Failure) {
    try print(requirement.childIfPresent(at: 0), depth: depth + 1)
    output.write(".shape == ")
    try print(requirement.childIfPresent(at: 1), depth: depth + 1)
    output.write(".shape")
  }

  mutating func printInverseRequirement(_ requirement: Node, depth: Int) throws(Failure) {
    try print(requirement.childIfPresent(at: 0), depth: depth + 1)
    output.write(": ~")
    switch try requirement.child(at: 1).index {
    case 0:
      output.write("Swift.Copyable")
    case 1:
      output.write("Swift.Escapable")
    default:
      output.write("Swift.<bit ")
      output.write(try requirement.child(at: 1).requiredIndex)
      output.write(">")
    }
  }

  mutating func printLayoutRequirement(_ requirement: Node, depth: Int) throws(Failure) {
    let layout = try requirement.child(at: 1)
    try print(requirement.childIfPresent(at: 0), depth: depth + 1)
    output.write(": ")
    try check(layout.kind == .identifier, "a layout requirement that is not an identifier")
    let letters = try layout.requiredText.utf8
    try check(letters.count == 1, "a layout requirement that is not one letter")
    switch letters.first {
    case UInt8(ascii: "U"): output.write("_UnknownLayout")
    case UInt8(ascii: "R"): output.write("_RefCountedObject")
    case UInt8(ascii: "N"): output.write("_NativeRefCountedObject")
    case UInt8(ascii: "C"): output.write("AnyObject")
    case UInt8(ascii: "D"): output.write("_NativeClass")
    case UInt8(ascii: "T"), UInt8(ascii: "E"), UInt8(ascii: "e"): output.write("_Trivial")
    case UInt8(ascii: "M"), UInt8(ascii: "m"): output.write("_TrivialAtMost")
    default: break
    }
    if requirement.children.count > 2 {
      output.write("(")
      try print(requirement.childIfPresent(at: 2), depth: depth + 1)
      if requirement.children.count > 3 {
        output.write(", ")
        try print(requirement.childIfPresent(at: 3), depth: depth + 1)
      }
      output.write(")")
    }
  }

  mutating func printGenericParameter(_ parameter: Node) throws(Failure) {
    let index = UInt32(truncatingIfNeeded: try parameter.child(at: 1).requiredIndex)
    let parameterDepth = UInt32(truncatingIfNeeded: try parameter.child(at: 0).requiredIndex)
    output.write(genericParameterName(depth: UInt64(parameterDepth), index: UInt64(index)))
  }

  mutating func printDependentGenericType(_ node: Node, depth: Int) throws(Failure) {
    let dependentType = try node.child(at: 1)
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    if try needsSpaceBefore(dependentType) {
      output.write(" ")
    }
    try print(dependentType, depth: depth + 1)
  }

  mutating func printDependentMemberType(_ node: Node, depth: Int) throws(Failure) {
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(".")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printDependentAssociatedTypeReference(_ node: Node, depth: Int) throws(Failure) {
    if node.children.count > 1 {
      try print(node.childIfPresent(at: 1), depth: depth + 1)
      output.write(".")
    }
    try print(node.childIfPresent(at: 0), depth: depth + 1)
  }
}
