// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

struct NodeID: Hashable {
  fileprivate let index: Int
}

enum RefQualifier {
  case lvalue
  case rvalue

  var spelling: String {
    switch self {
    case .lvalue: "&"
    case .rvalue: "&&"
    }
  }
}

enum Node {
  case name(String)
  case typed(name: NodeID, type: NodeID)
  case qualified(scope: NodeID, name: NodeID, isLocal: Bool)
  case template(name: NodeID, args: [NodeID])
  /// Nil `template` is a cast operator's parameter, filled in once its template is parsed.
  case templateParam(index: Int, template: NodeID?)
  case lambdaAuto(index: Int)
  case templateParamQualifiedArg(param: NodeID, arg: NodeID)
  case qualifiers([NodeID])
  case qualifier(name: String, exprs: [NodeID])
  case typeWithQualifiers(base: NodeID, qualifiers: NodeID)
  case methodWithQualifiers(method: NodeID, qualifiers: NodeID?, ref: RefQualifier?)
  case builtin(String)
  case pointer(NodeID)
  case reference(NodeID)
  case rvalueReference(NodeID)
  case complex(NodeID)
  case imaginary(NodeID)
  case suffixed(base: NodeID, suffix: String)
  case transformed(name: String, base: NodeID)
  case vendorQualified(qualifier: NodeID, type: NodeID)
  case array(dimension: NodeID?, element: NodeID)
  case function(returnType: NodeID?, parameters: [NodeID], isLocalNameScope: Bool)
  case this
  /// `number` counts from 1, as it is printed.
  case functionParam(number: Int)
  case pointerToMember(classType: NodeID, member: NodeID)
  case fixedPoint(base: NodeID, isAccum: Bool, isSaturating: Bool)
  /// `_Float<bits>`, or `_Float<bits>x`.
  case binaryFloat(bits: Int, isExtended: Bool)
  case bitInt(size: NodeID, isSigned: Bool)
  case vector(dimension: NodeID, base: NodeID)
  case elaborated(keyword: String, type: NodeID)
  case decltype(NodeID)
  case `operator`(String)
  /// An inheriting constructor's `base` is not printed.
  case constructor(name: NodeID, base: NodeID?)
  case destructor(NodeID)
  case globalConstructors(isConstructor: Bool, key: NodeID)
  case tagged(name: NodeID, tag: NodeID)
  case packExpansion(base: NodeID, pack: NodeID?)
  case argumentPack([NodeID])
  case sizeofPack(NodeID)
  case sizeofArgs([NodeID])
  case templateParamName(prefix: String, index: Int)
  case typeTemplateParam(name: NodeID)
  case nonTypeTemplateParam(name: NodeID, type: NodeID)
  case templateTemplateParam(name: NodeID, parameters: [NodeID], constraint: NodeID?)
  case constrainedTypeTemplateParam(name: NodeID, constraint: NodeID)
  case templateParamPack(NodeID)
  case cast(to: NodeID)
  case nullary(op: NodeID)
  case unary(op: NodeID, operand: NodeID, isSuffix: Bool, isSizeofType: Bool)
  case binary(op: NodeID, left: NodeID, right: NodeID)
  case trinary(op: NodeID, first: NodeID, second: NodeID, third: NodeID)
  case fold(isLeft: Bool, op: NodeID, first: NodeID, second: NodeID?)
  case subobject(type: NodeID, expr: NodeID, offset: Int)
  case pointerToMemberCast(type: NodeID, expr: NodeID)
  case new(placement: NodeID?, type: NodeID, initializer: NodeID?)
  case literal(type: NodeID, value: String, isNegative: Bool)
  case stringLiteral(type: NodeID)
  case lambda(closure: NodeID)
  case expressionList([NodeID])
  case initializerList(type: NodeID?, exprs: NodeID)
  case defaultArg(index: Int, arg: NodeID)
  case closure(
    templateArgs: [NodeID], templateArgsConstraint: NodeID?, parameters: [NodeID], number: Int,
    callConstraint: NodeID?)
  case structuredBindings([NodeID])
  case unnamedType(number: Int)
  case unnamedEnum(underlying: NodeID, name: NodeID)
  case clone(base: NodeID, suffix: String)
  case special(prefix: String, NodeID)
  case constructionVTable(base: NodeID, derived: NodeID)
  case enableIf(type: NodeID, args: [NodeID])
  case module(parent: NodeID?, name: NodeID, isPartition: Bool)
  case moduleEntity(module: NodeID, name: NodeID)
  case friend(NodeID)
  case constraint(name: NodeID, requires: NodeID)
  case requires(parameters: [NodeID], requirements: [NodeID])
  case expressionRequirement(expr: NodeID, isNoexcept: Bool, typeRequirement: NodeID?)
  case typeRequirement(NodeID)
  case nestedRequirement(NodeID)
  case explicitObjectParameter(NodeID)
}

/// The deepest arrays, pointers, function pointers, pack expansions, expressions, templates and local names this bound
/// accepts demangle within a 384 KiB stack (the cooperative pool's is 8 MiB); the deepest test name needs 43.
let maxDepth = 256

/// The most nodes one name's tree holds. A substitution's or a pack expansion's copy can hold copies of the one before,
/// and a cast's template arguments are read again by the prefix, so a few hundred bytes could ask for 2^30 nodes; the
/// largest tree of the recorded names holds 582.
let maxNodes = 1 << 16

/// The nodes of one demangled name, addressed by index: substitutions share nodes and make cycles, and a node changed in
/// place is changed for every holder.
struct Tree {
  private var nodes: [Node] = []

  /// Appends `node`, refusing it past `maxNodes`: every node of a name is made here, so no path of the parse, a copy's
  /// or a reading taken back included, makes more.
  mutating func add(_ node: Node) throws(DemangleError) -> NodeID {
    if nodes.count >= maxNodes {
      throw .tooLarge
    }
    nodes.append(node)
    return NodeID(index: nodes.count - 1)
  }

  subscript(_ id: NodeID) -> Node {
    get { nodes[id.index] }
    set { nodes[id.index] = newValue }
  }

  func text(of name: NodeID) -> String {
    guard case .name(let text) = self[name] else {
      preconditionFailure("text(of:) of a node that is no name")
    }
    return text
  }

  func templateArgs(of template: NodeID) -> [NodeID] {
    guard case .template(_, let args) = self[template] else {
      preconditionFailure("templateArgs(of:) of a node that is no template")
    }
    return args
  }

  mutating func appendTemplateArg(_ arg: NodeID, to template: NodeID) {
    guard case .template(let name, var args) = self[template] else {
      preconditionFailure("appendTemplateArg(_:to:) to a node that is no template")
    }
    args.append(arg)
    self[template] = .template(name: name, args: args)
  }

  func isBuiltin(_ id: NodeID, named name: String) -> Bool {
    guard case .builtin(let builtin) = self[id] else {
      return false
    }
    return builtin == name
  }

  func printsNothing(_ a: NodeID) -> Bool {
    switch self[a] {
    case .argumentPack(let args):
      return args.allSatisfy(printsNothing)
    case .expressionList(let exprs):
      return exprs.isEmpty
    case .packExpansion(let base, let pack):
      return pack != nil && printsNothing(base)
    default:
      return false
    }
  }

  /// Visits `id` and, while `visit` answers true, its children; `depth` counts the walks this one is nested in.
  mutating func traverse(
    _ id: NodeID, depth: Int,
    _ visit: (NodeID, inout Tree, Int) throws(DemangleError) -> Bool
  ) throws(DemangleError) {
    let depth = depth + 1
    if depth > maxDepth {
      throw .tooDeep
    }
    guard try visit(id, &self, depth) else {
      return
    }
    _ = try self[id].mappingChildren { (child: NodeID) throws(DemangleError) -> NodeID? in
      try traverse(child, depth: depth, visit)
      return nil
    }
  }

  /// A copy of `id` with each node `replace` answers for replaced, or nil when nothing changed. `skip` answering true
  /// leaves a node and its children as they are; `replace` is offered each node after its children, the copy if they
  /// changed.
  mutating func rewrite(
    _ id: NodeID, depth: Int, skip: (NodeID, Tree) -> Bool,
    replace: (NodeID, inout Tree, Int) throws(DemangleError) -> NodeID?
  ) throws(DemangleError) -> NodeID? {
    let depth = depth + 1
    if depth > maxDepth {
      throw .tooDeep
    }
    if skip(id, self) {
      return nil
    }
    let node = self[id]
    if case .sizeofPack = node {
      let copy = try add(node)
      return try replace(copy, &self, depth) ?? copy
    }
    let changed = try node.mappingChildren { (child: NodeID) throws(DemangleError) -> NodeID? in
      try rewrite(child, depth: depth, skip: skip, replace: replace)
    }
    guard let changed else {
      switch node {
      case .subobject, .pointerToMemberCast:
        return nil
      default:
        return try replace(id, &self, depth)
      }
    }
    let copy = try add(changed)
    return try replace(copy, &self, depth) ?? copy
  }
}

extension Node {
  /// The node with each child `transform` answers for replaced, or nil when it answers nil for every child. Children
  /// are offered in field order; a template parameter's template is no child.
  func mappingChildren(_ transform: (NodeID) throws(DemangleError) -> NodeID?) throws(DemangleError)
    -> Node?
  {
    func map(_ id: NodeID) throws(DemangleError) -> NodeID? {
      try transform(id)
    }
    func map(_ id: NodeID?) throws(DemangleError) -> NodeID?? {
      guard let id else {
        return nil
      }
      return try transform(id).map { .some($0) }
    }
    func map(_ ids: [NodeID]) throws(DemangleError) -> [NodeID]? {
      var copies: [NodeID]?
      for (i, a) in ids.enumerated() {
        if let c = try transform(a) {
          if copies == nil {
            copies = ids
          }
          copies?[i] = c
        }
      }
      return copies
    }

    switch self {
    case .name, .templateParam, .lambdaAuto, .builtin, .this, .functionParam, .binaryFloat,
      .operator,
      .sizeofPack, .templateParamName, .unnamedType:
      return nil
    case .typed(let name, let type):
      let (n, t) = (try map(name), try map(type))
      if n == nil && t == nil { return nil }
      return .typed(name: n ?? name, type: t ?? type)
    case .qualified(let scope, let name, let isLocal):
      let (s, n) = (try map(scope), try map(name))
      if s == nil && n == nil { return nil }
      return .qualified(scope: s ?? scope, name: n ?? name, isLocal: isLocal)
    case .template(let name, let args):
      let (n, a) = (try map(name), try map(args))
      if n == nil && a == nil { return nil }
      return .template(name: n ?? name, args: a ?? args)
    case .templateParamQualifiedArg(let param, let arg):
      let (p, a) = (try map(param), try map(arg))
      if p == nil && a == nil { return nil }
      return .templateParamQualifiedArg(param: p ?? param, arg: a ?? arg)
    case .qualifiers(let list):
      return try map(list).map { .qualifiers($0) }
    case .qualifier(let name, let exprs):
      return try map(exprs).map { .qualifier(name: name, exprs: $0) }
    case .typeWithQualifiers(let base, let qualifiers):
      let (b, q) = (try map(base), try map(qualifiers))
      if b == nil && q == nil { return nil }
      return .typeWithQualifiers(base: b ?? base, qualifiers: q ?? qualifiers)
    case .methodWithQualifiers(let method, let qualifiers, let ref):
      let (m, q) = (try map(method), try map(qualifiers))
      if m == nil && q == nil { return nil }
      return .methodWithQualifiers(method: m ?? method, qualifiers: q ?? qualifiers, ref: ref)
    case .pointer(let base):
      return try map(base).map { .pointer($0) }
    case .reference(let base):
      return try map(base).map { .reference($0) }
    case .rvalueReference(let base):
      return try map(base).map { .rvalueReference($0) }
    case .complex(let base):
      return try map(base).map { .complex($0) }
    case .imaginary(let base):
      return try map(base).map { .imaginary($0) }
    case .suffixed(let base, let suffix):
      return try map(base).map { .suffixed(base: $0, suffix: suffix) }
    case .transformed(let name, let base):
      return try map(base).map { .transformed(name: name, base: $0) }
    case .vendorQualified(let qualifier, let type):
      // The copy keeps the original type even when the type changed: every test's answer depends on it.
      let (q, t) = (try map(qualifier), try map(type))
      if q == nil && t == nil { return nil }
      return .vendorQualified(qualifier: q ?? qualifier, type: type)
    case .array(let dimension, let element):
      let (d, e) = (try map(dimension), try map(element))
      if d == nil && e == nil { return nil }
      return .array(dimension: d ?? dimension, element: e ?? element)
    case .function(let returnType, let parameters, let isLocalNameScope):
      let (r, p) = (try map(returnType), try map(parameters))
      if r == nil && p == nil { return nil }
      return .function(
        returnType: r ?? returnType, parameters: p ?? parameters,
        isLocalNameScope: isLocalNameScope)
    case .pointerToMember(let classType, let member):
      let (c, m) = (try map(classType), try map(member))
      if c == nil && m == nil { return nil }
      return .pointerToMember(classType: c ?? classType, member: m ?? member)
    case .fixedPoint(let base, let isAccum, let isSaturating):
      return try map(base).map {
        .fixedPoint(base: $0, isAccum: isAccum, isSaturating: isSaturating)
      }
    case .bitInt(let size, let isSigned):
      return try map(size).map { .bitInt(size: $0, isSigned: isSigned) }
    case .vector(let dimension, let base):
      let (d, b) = (try map(dimension), try map(base))
      if d == nil && b == nil { return nil }
      return .vector(dimension: d ?? dimension, base: b ?? base)
    case .elaborated(let keyword, let type):
      return try map(type).map { .elaborated(keyword: keyword, type: $0) }
    case .decltype(let expr):
      return try map(expr).map { .decltype($0) }
    case .constructor(let name, let base):
      let (n, b) = (try map(name), try map(base))
      if n == nil && b == nil { return nil }
      return .constructor(name: n ?? name, base: b ?? base)
    case .destructor(let name):
      return try map(name).map { .destructor($0) }
    case .globalConstructors(let isConstructor, let key):
      return try map(key).map { .globalConstructors(isConstructor: isConstructor, key: $0) }
    case .tagged(let name, let tag):
      let (n, t) = (try map(name), try map(tag))
      if n == nil && t == nil { return nil }
      return .tagged(name: n ?? name, tag: t ?? tag)
    case .packExpansion(let base, let pack):
      return try map(base).map { .packExpansion(base: $0, pack: pack) }
    case .argumentPack(let args):
      return try map(args).map { .argumentPack($0) }
    case .sizeofArgs(let args):
      return try map(args).map { .sizeofArgs($0) }
    case .typeTemplateParam(let name):
      return try map(name).map { .typeTemplateParam(name: $0) }
    case .nonTypeTemplateParam(let name, let type):
      let (n, t) = (try map(name), try map(type))
      if n == nil && t == nil { return nil }
      return .nonTypeTemplateParam(name: n ?? name, type: t ?? type)
    case .templateTemplateParam(let name, let parameters, let constraint):
      let (n, p, c) = (try map(name), try map(parameters), try map(constraint))
      if n == nil && p == nil && c == nil { return nil }
      return .templateTemplateParam(
        name: n ?? name, parameters: p ?? parameters, constraint: c ?? constraint)
    case .constrainedTypeTemplateParam(let name, let constraint):
      let (n, c) = (try map(name), try map(constraint))
      if n == nil && c == nil { return nil }
      return .constrainedTypeTemplateParam(name: n ?? name, constraint: c ?? constraint)
    case .templateParamPack(let param):
      return try map(param).map { .templateParamPack($0) }
    case .cast(let to):
      return try map(to).map { .cast(to: $0) }
    case .nullary(let op):
      return try map(op).map { .nullary(op: $0) }
    case .unary(let op, let operand, let isSuffix, let isSizeofType):
      let (o, e) = (try map(op), try map(operand))
      if o == nil && e == nil { return nil }
      return .unary(
        op: o ?? op, operand: e ?? operand, isSuffix: isSuffix, isSizeofType: isSizeofType)
    case .binary(let op, let left, let right):
      let (o, l, r) = (try map(op), try map(left), try map(right))
      if o == nil && l == nil && r == nil { return nil }
      return .binary(op: o ?? op, left: l ?? left, right: r ?? right)
    case .trinary(let op, let first, let second, let third):
      let (o, a, b, c) = (try map(op), try map(first), try map(second), try map(third))
      if o == nil && a == nil && b == nil && c == nil { return nil }
      return .trinary(op: o ?? op, first: a ?? first, second: b ?? second, third: c ?? third)
    case .fold(let isLeft, let op, let first, let second):
      let (o, a, b) = (try map(op), try map(first), try map(second))
      if o == nil && a == nil && b == nil { return nil }
      return .fold(isLeft: isLeft, op: o ?? op, first: a ?? first, second: b ?? second)
    case .subobject(let type, let expr, let offset):
      let (t, e) = (try map(type), try map(expr))
      if t == nil && e == nil { return nil }
      return .subobject(type: t ?? type, expr: e ?? expr, offset: offset)
    case .pointerToMemberCast(let type, let expr):
      let (t, e) = (try map(type), try map(expr))
      if t == nil && e == nil { return nil }
      return .pointerToMemberCast(type: t ?? type, expr: e ?? expr)
    case .new(let placement, let type, let initializer):
      let (p, t, i) = (try map(placement), try map(type), try map(initializer))
      if p == nil && t == nil && i == nil { return nil }
      return .new(placement: p ?? placement, type: t ?? type, initializer: i ?? initializer)
    case .literal(let type, let value, let isNegative):
      return try map(type).map { .literal(type: $0, value: value, isNegative: isNegative) }
    case .stringLiteral(let type):
      return try map(type).map { .stringLiteral(type: $0) }
    case .lambda(let closure):
      return try map(closure).map { .lambda(closure: $0) }
    case .expressionList(let exprs):
      return try map(exprs).map { .expressionList($0) }
    case .initializerList(let type, let exprs):
      let (t, e) = (try map(type), try map(exprs))
      if t == nil && e == nil { return nil }
      return .initializerList(type: t ?? type, exprs: e ?? exprs)
    case .defaultArg(let index, let arg):
      return try map(arg).map { .defaultArg(index: index, arg: $0) }
    case .closure(
      let templateArgs, let templateArgsConstraint, let parameters, let number, let callConstraint):
      let a = try map(templateArgs)
      let ac = try map(templateArgsConstraint)
      let p = try map(parameters)
      let cc = try map(callConstraint)
      if a == nil && ac == nil && p == nil && cc == nil { return nil }
      return .closure(
        templateArgs: a ?? templateArgs, templateArgsConstraint: ac ?? templateArgsConstraint,
        parameters: p ?? parameters, number: number, callConstraint: cc ?? callConstraint)
    case .structuredBindings(let bindings):
      return try map(bindings).map { .structuredBindings($0) }
    case .unnamedEnum(let underlying, let name):
      let (u, n) = (try map(underlying), try map(name))
      if u == nil && n == nil { return nil }
      return .unnamedEnum(underlying: u ?? underlying, name: n ?? name)
    case .clone(let base, let suffix):
      return try map(base).map { .clone(base: $0, suffix: suffix) }
    case .special(let prefix, let value):
      return try map(value).map { .special(prefix: prefix, $0) }
    case .constructionVTable(let base, let derived):
      let (b, d) = (try map(base), try map(derived))
      if b == nil && d == nil { return nil }
      return .constructionVTable(base: b ?? base, derived: d ?? derived)
    case .enableIf(let type, let args):
      let (t, a) = (try map(type), try map(args))
      if t == nil && a == nil { return nil }
      return .enableIf(type: t ?? type, args: a ?? args)
    case .module(let parent, let name, let isPartition):
      let (p, n) = (try map(parent), try map(name))
      if p == nil && n == nil { return nil }
      return .module(parent: p ?? parent, name: n ?? name, isPartition: isPartition)
    case .moduleEntity(let module, let name):
      let (m, n) = (try map(module), try map(name))
      if m == nil && n == nil { return nil }
      return .moduleEntity(module: m ?? module, name: n ?? name)
    case .friend(let name):
      return try map(name).map { .friend($0) }
    case .constraint(let name, let requires):
      let (n, r) = (try map(name), try map(requires))
      if n == nil && r == nil { return nil }
      return .constraint(name: n ?? name, requires: r ?? requires)
    case .requires(let parameters, let requirements):
      let (p, r) = (try map(parameters), try map(requirements))
      if p == nil && r == nil { return nil }
      return .requires(parameters: p ?? parameters, requirements: r ?? requirements)
    case .expressionRequirement(let expr, let isNoexcept, let typeRequirement):
      let (e, t) = (try map(expr), try map(typeRequirement))
      if e == nil && t == nil { return nil }
      return .expressionRequirement(
        expr: e ?? expr, isNoexcept: isNoexcept, typeRequirement: t ?? typeRequirement)
    case .typeRequirement(let type):
      return try map(type).map { .typeRequirement($0) }
    case .nestedRequirement(let constraint):
      return try map(constraint).map { .nestedRequirement($0) }
    case .explicitObjectParameter(let base):
      return try map(base).map { .explicitObjectParameter($0) }
    }
  }
}
