// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

extension Tree {
  /// `a` with template parameters replaced by their arguments, packs expanded, and qualifiers and references
  /// collapsed.
  mutating func simplify(_ a: NodeID, depth: Int) throws(DemangleError) -> NodeID {
    // lookup: membership of nodes already visited
    var seen = Set<NodeID>()
    return try rewrite(
      a, depth: depth,
      skip: { (a: NodeID, _: Tree) -> Bool in !seen.insert(a).inserted },
      replace: { (a: NodeID, tree: inout Tree, depth: Int) throws(DemangleError) -> NodeID? in
        try tree.simplified(a, depth: depth)
      }) ?? a
  }

  @inline(never)
  private mutating func simplified(_ a: NodeID, depth: Int) throws(DemangleError) -> NodeID? {
    switch self[a] {
    case .templateParam(let index, let template):
      if let template {
        let args = templateArgs(of: template)
        if index < args.count {
          return args[index]
        }
      }
    case .methodWithQualifiers(let method, let qualifiers, let ref):
      if case .methodWithQualifiers(let innerMethod, let innerQualifiers, let innerRef) =
        self[method]
      {
        var merged = ref
        if merged == nil {
          merged = innerRef
        } else if innerRef != nil {
          if merged == .lvalue || innerRef == .lvalue {
            merged = .lvalue
          }
        }
        let q = try mergeOptionalQualifiers(qualifiers, innerQualifiers)
        return try add(.methodWithQualifiers(method: innerMethod, qualifiers: q, ref: merged))
      }
      if case .typeWithQualifiers(let base, let innerQualifiers) = self[method] {
        let q = try mergeOptionalQualifiers(qualifiers, innerQualifiers)
        return try add(.methodWithQualifiers(method: base, qualifiers: q, ref: ref))
      }
    case .typeWithQualifiers(let base, let qualifiers):
      switch self[base] {
      case .function:
        return try add(.methodWithQualifiers(method: base, qualifiers: qualifiers, ref: nil))
      case .typeWithQualifiers(let innerBase, let innerQualifiers):
        let q = try mergeQualifiers(qualifiers, innerQualifiers)
        return try add(.typeWithQualifiers(base: innerBase, qualifiers: q))
      case .methodWithQualifiers(let method, let innerQualifiers, let ref):
        let q = try mergeQualifiers(qualifiers, innerQualifiers)
        return try add(.methodWithQualifiers(method: method, qualifiers: q, ref: ref))
      default:
        break
      }
    case .reference(let base):
      switch self[base] {
      case .reference:
        return base
      case .rvalueReference(let innerBase):
        return try add(.reference(innerBase))
      default:
        break
      }
    case .rvalueReference(let base):
      switch self[base] {
      case .rvalueReference, .reference:
        return base
      default:
        break
      }
    case .array(let dimension, let element):
      if case .typeWithQualifiers(let base, let qualifiers) = self[element] {
        let array = try add(.array(dimension: dimension, element: base))
        return try add(.typeWithQualifiers(base: array, qualifiers: qualifiers))
      }
    case .packExpansion(let base, let pack):
      if let pack {
        return try expand(base, over: pack, depth: depth)
      }
    default:
      break
    }
    return nil
  }

  /// One copy of `base` per argument of `pack`, the argument in place of the pack.
  @inline(never)
  private mutating func expand(_ base: NodeID, over pack: NodeID, depth: Int)
    throws(DemangleError) -> NodeID
  {
    guard case .argumentPack(let args) = self[pack] else {
      preconditionFailure("a pack expansion's pack is no argument pack")
    }
    var exprs: [NodeID] = []
    for arg in args {
      // lookup: membership of nodes already visited
      var seen = Set<NodeID>()
      let copy =
        try rewrite(
          base, depth: depth,
          skip: { (sub: NodeID, tree: Tree) -> Bool in
            if case .packExpansion = tree[sub] {
              return true
            }
            return !seen.insert(sub).inserted
          },
          replace: { (sub: NodeID, _: inout Tree, _: Int) throws(DemangleError) -> NodeID? in
            sub == pack ? arg : nil
          }) ?? base
      exprs.append(try simplify(copy, depth: depth))
    }
    return try add(.expressionList(exprs))
  }

  private mutating func mergeOptionalQualifiers(_ q1: NodeID?, _ q2: NodeID?) throws(DemangleError)
    -> NodeID?
  {
    guard let q1 else {
      return q2
    }
    return try mergeQualifiers(q1, q2)
  }

  /// `q1` with the qualifiers of `q2` it lacks appended, a new node when any is: `q1` may be shared.
  mutating func mergeQualifiers(_ q1: NodeID, _ q2: NodeID?) throws(DemangleError) -> NodeID {
    guard let q2 else {
      return q1
    }
    guard case .qualifiers(let existing) = self[q1], case .qualifiers(let added) = self[q2] else {
      preconditionFailure("mergeQualifiers of a node that is no qualifier list")
    }
    var merged = existing
    // lookup: membership of names already merged
    var names = Set<String>()
    for qualifier in merged {
      if case .qualifier(let name, let exprs) = self[qualifier], exprs.isEmpty {
        names.insert(name)
      }
    }
    for qualifier in added {
      guard case .qualifier(let name, let exprs) = self[qualifier] else {
        preconditionFailure("a qualifier list holds a node that is no qualifier")
      }
      if !exprs.isEmpty || names.insert(name).inserted {
        merged.append(qualifier)
      }
    }
    if merged.count == existing.count {
      return q1
    }
    return try add(.qualifiers(merged))
  }

  /// The argument pack a template parameter in `a` stands for, if any.
  mutating func findArgumentPack(_ a: NodeID, depth: Int) throws(DemangleError) -> NodeID? {
    // lookup: membership of nodes already visited
    var seen = Set<NodeID>()
    var found: NodeID?
    try traverse(a, depth: depth) {
      (id: NodeID, tree: inout Tree, _: Int) throws(DemangleError) -> Bool in
      if found != nil {
        return false
      }
      switch tree[id] {
      case .templateParam(let index, let template):
        guard let template else {
          return true
        }
        let args = tree.templateArgs(of: template)
        guard index < args.count else {
          return true
        }
        if case .argumentPack = tree[args[index]] {
          found = args[index]
          return false
        }
      case .packExpansion, .closure, .name, .tagged, .operator, .builtin, .this, .functionParam,
        .unnamedType, .fixedPoint, .defaultArg:
        return false
      default:
        break
      }
      return seen.insert(id).inserted
    }
    return found
  }
}
