// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Printer {
  /// Prints "<each A, B where A: P>": the parameter counts of each depth come first, then the markers of pack
  /// and value parameters, then the requirements. A marker is matched as swift-demangle 6.4.3 matches it, its
  /// parameter's depth against the index and its index against the depth, so a parameter whose depth and index
  /// differ is printed unmarked (`$s4main1fyyx_q_tRv_r0_lF`, whose B is a pack, prints `<A, B>`); and a value
  /// parameter's type is not printed.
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

    /// Whether one of the markers of `kind` marks the parameter at `index` of `parameterDepth`.
    func isMarked(_ kind: Kind, parameterDepth: UInt32, index: UInt32) throws(Failure) -> Bool {
      for marker in markers where marker.kind == kind {
        let type = try marker.child(at: 0)
        guard type.kind == .type else {
          continue
        }
        let parameter = try type.child(at: 0)
        if parameter.kind == .dependentGenericParamType,
          try UInt64(index) == parameter.child(at: 0).index,
          try UInt64(parameterDepth) == parameter.child(at: 1).index
        {
          return true
        }
      }
      return false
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
        if try isMarked(
          .dependentGenericParamPackMarker, parameterDepth: depthOfParameter, index: index)
        {
          output.write("each ")
        }
        if try isMarked(
          .dependentGenericParamValueMarker, parameterDepth: depthOfParameter, index: index)
        {
          output.write("let ")
        }
        output.write(genericParameterName(depth: UInt64(parameterDepth), index: UInt64(index)))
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
