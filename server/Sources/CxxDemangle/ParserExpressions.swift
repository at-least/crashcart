// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

extension Parser {
  mutating func parseExpressionList(until end: Unicode.Scalar) throws(DemangleError) -> NodeID {
    var exprs: [NodeID] = []
    while !cursor.skip(end) {
      exprs.append(try parseExpression())
    }
    return try tree.add(.expressionList(exprs))
  }

  mutating func parseExpression() throws(DemangleError) -> NodeID {
    try descend()
    defer { ascend() }
    guard let c = cursor.peek() else {
      throw failure("expected expression")
    }
    let c1 = cursor.peek(ahead: 1)
    switch (c, c1) {
    case ("L", _):
      return try parseExpressionPrimary()
    case ("T", _):
      return try parseTemplateParam()
    case ("s", "o"):
      cursor.advance(2)
      return try parseSubobject()
    case ("s", "r"):
      return try parseUnresolvedName()
    case ("s", "p"), ("s", "Z"), ("s", "P"):
      return try parsePackExpression(c1)
    case ("f", "p"):
      cursor.advance(2)
      if cursor.skip("T") {
        return try tree.add(.this)
      }
      return try parseFunctionParam()
    case ("f", "L") where isDigit(cursor.peek(ahead: 2)):
      cursor.advance(2)
      _ = try cursor.parseNumber()
      try cursor.require("p", else: "expected p after function parameter scope count")
      return try parseFunctionParam()
    case ("m", "c"):
      return try parsePointerToMemberConversion()
    case ("o", "n"):
      cursor.advance(2)
      return try parseUnqualifiedExpression()
    case _ where isDigit(c):
      return try parseUnqualifiedExpression()
    case ("i", "l"), ("t", "l"):
      return try parseInitializerList()
    case ("s", "t"):
      let (op, _) = try parseOperatorName(inExpression: true)
      let type = try parseType(inCast: false)
      return try tree.add(.unary(op: op, operand: type, isSuffix: false, isSizeofType: true))
    case ("u", _):
      return try parseVendorExpression()
    case ("r", "q"), ("r", "Q"):
      return try parseRequiresExpression()
    default:
      return try parseOperatorExpression(c, c1)
    }
  }

  /// `sp` (a pack expansion), `sZ` (sizeof... of a pack) or `sP` (sizeof... of arguments).
  @inline(never)
  private mutating func parsePackExpression(_ c1: Unicode.Scalar?) throws(DemangleError) -> NodeID {
    cursor.advance(2)
    switch c1 {
    case "p":
      let expr = try parseExpression()
      let pack = try tree.findArgumentPack(expr, depth: 0)
      return try tree.add(.packExpansion(base: expr, pack: pack))
    case "Z":
      let start = cursor.position
      let expr = try parseExpression()
      guard let pack = try tree.findArgumentPack(expr, depth: 0) else {
        throw failure("missing argument pack", at: start)
      }
      return try tree.add(.sizeofPack(pack))
    default:
      var args: [NodeID] = []
      while cursor.peek() != "E" {
        args.append(try parseTemplateArg(previous: []))
      }
      cursor.advance()
      return try tree.add(.sizeofArgs(args))
    }
  }

  /// A function parameter's qualifiers, which are not printed, and index.
  private mutating func parseFunctionParam() throws(DemangleError) -> NodeID {
    _ = try parseCVQualifiers()
    let index = try cursor.parseCompactNumber()
    return try tree.add(.functionParam(number: index + 1))
  }

  @inline(never)
  private mutating func parsePointerToMemberConversion() throws(DemangleError) -> NodeID {
    cursor.advance(2)
    let type = try parseType(inCast: false)
    let expr = try parseExpression()
    // The offset is read and not printed.
    if cursor.peek() == "n" || isDigit(cursor.peek()) {
      _ = try cursor.parseNumber()
    }
    try cursor.require("E", else: "expected E after pointer-to-member conversion")
    return try tree.add(.pointerToMemberCast(type: type, expr: expr))
  }

  @inline(never)
  private mutating func parseUnqualifiedExpression() throws(DemangleError) -> NodeID {
    var (name, isCast) = try parseUnqualifiedName(in: nil)
    if isCast {
      try checkCastTemplateParamsBound(in: name)
    }
    if cursor.peek() == "I" {
      name = try parseTemplate(named: name)
    }
    return name
  }

  @inline(never)
  private mutating func parseInitializerList() throws(DemangleError) -> NodeID {
    let isTyped = cursor.peek() == "t"
    cursor.advance(2)
    var type: NodeID?
    if isTyped {
      type = try parseType(inCast: false)
    }
    let exprs = try parseExpressionList(until: "E")
    return try tree.add(.initializerList(type: type, exprs: exprs))
  }

  /// `u`, a vendor's name and its arguments, printed as a call.
  @inline(never)
  private mutating func parseVendorExpression() throws(DemangleError) -> NodeID {
    cursor.advance()
    let name = try parseSourceName()
    // __uuidof takes a type (t) or an expression (z), as clang mangles it.
    if tree.text(of: name) == "__uuidof" {
      if cursor.remaining < 2 {
        throw failure("missing uuidof argument")
      }
      var operand: NodeID?
      if cursor.skip("t") {
        operand = try parseType(inCast: false)
      } else if cursor.skip("z") {
        operand = try parseExpression()
      }
      if let operand {
        return try call(name, [operand])
      }
    }
    var args: [NodeID] = []
    while true {
      guard let c = cursor.peek() else {
        throw failure("missing argument in vendor extended expression")
      }
      if c == "E" {
        cursor.advance()
        break
      }
      args.append(try parseTemplateArg(previous: []))
    }
    return try call(name, args)
  }

  private mutating func call(_ function: NodeID, _ args: [NodeID]) throws(DemangleError) -> NodeID {
    let op = try tree.add(.operator("()"))
    let exprs = try tree.add(.expressionList(args))
    return try tree.add(.binary(op: op, left: function, right: exprs))
  }

  @inline(never)
  private mutating func parseOperatorExpression(_ c: Unicode.Scalar, _ c1: Unicode.Scalar?)
    throws(DemangleError) -> NodeID
  {
    guard let c1 else {
      throw failure("missing operator code")
    }
    let code = "\(c)\(c1)"
    let (op, arity) = try parseOperatorName(inExpression: true)
    switch arity {
    case 0:
      return try tree.add(.nullary(op: op))
    case 1:
      var isSuffix = false
      if code == "pp" || code == "mm" {
        isSuffix = !cursor.skip("_")
      }
      let operand: NodeID
      if case .cast = tree[op], cursor.skip("_") {
        operand = try parseExpressionList(until: "E")
      } else {
        operand = try parseExpression()
      }
      return try tree.add(.unary(op: op, operand: operand, isSuffix: isSuffix, isSizeofType: false))
    case 2:
      if c == "f" {
        let (foldOp, _) = try parseOperatorName(inExpression: true)
        let pack = try parseExpression()
        return try tree.add(.fold(isLeft: c1 == "l", op: foldOp, first: pack, second: nil))
      }
      return try parseBinaryOperands(op, code: code)
    case 3:
      if c == "n" {
        precondition(c1 == "w" || c1 == "a", "a three-operand n operator is neither nw nor na")
        // nw and na print alike, "new", as libiberty prints them
        return try parseNew()
      }
      let first: NodeID
      if c == "f" {
        (first, _) = try parseOperatorName(inExpression: true)
      } else {
        first = try parseExpression()
      }
      let second = try parseExpression()
      let third = try parseExpression()
      if c == "f" {
        return try tree.add(.fold(isLeft: c1 == "L", op: first, first: second, second: third))
      }
      return try tree.add(.trinary(op: op, first: first, second: second, third: third))
    default:
      throw failure("unsupported number of operator arguments: \(arity)")
    }
  }

  @inline(never)
  private mutating func parseBinaryOperands(_ op: NodeID, code: String) throws(DemangleError)
    -> NodeID
  {
    let left: NodeID
    switch code {
    case "sc", "dc", "cc", "rc":
      left = try parseType(inCast: false)
    case "di":
      let isCast: Bool
      (left, isCast) = try parseUnqualifiedName(in: nil)
      if isCast {
        try checkCastTemplateParamsBound(in: left)
      }
    default:
      left = try parseExpression()
    }
    var right: NodeID
    switch code {
    case "cl", "cp":
      right = try parseExpressionList(until: "E")
    case "dt", "pt":
      if cursor.peek() == "L" {
        right = try parseExpressionPrimary()
      } else {
        right = try parseUnresolvedName()
        if cursor.peek() == "I" {
          right = try parseTemplate(named: right)
        }
      }
    default:
      right = try parseExpression()
    }
    return try tree.add(.binary(op: op, left: left, right: right))
  }

  @inline(never)
  private mutating func parseNew() throws(DemangleError) -> NodeID {
    var placement: NodeID? = try parseExpressionList(until: "_")
    if let list = placement, case .expressionList(let exprs) = tree[list], exprs.isEmpty {
      placement = nil
    }
    let type = try parseType(inCast: false)
    var initializer: NodeID?
    if cursor.hasPrefix("pi") {
      cursor.advance(2)
      initializer = try parseExpressionList(until: "E")
    } else if cursor.hasPrefix("il") {
      initializer = try parseExpression()
    } else if !cursor.skip("E") {
      throw failure("unrecognized new initializer")
    }
    return try tree.add(.new(placement: placement, type: type, initializer: initializer))
  }

  @inline(never)
  private mutating func parseSubobject() throws(DemangleError) -> NodeID {
    let type = try parseType(inCast: false)
    let expr = try parseExpression()
    var offset = 0
    if cursor.peek() == "n" || isDigit(cursor.peek()) {
      offset = try cursor.parseNumber()
    }
    // The union selectors and the past-the-end mark are read and not printed.
    while cursor.skip("_") {
      if cursor.peek() == "n" || isDigit(cursor.peek()) {
        _ = try cursor.parseNumber()
      }
    }
    _ = cursor.skip("p")
    try cursor.require("E", else: "expected E after subobject")
    return try tree.add(.subobject(type: type, expr: expr, offset: offset))
  }

  mutating func parseUnresolvedName() throws(DemangleError) -> NodeID {
    try descend()
    defer { ascend() }
    if cursor.hasPrefix("gs") {
      cursor.advance(2)
      let name = try parseUnresolvedName()
      let global = try tree.add(.operator("::"))
      return try tree.add(.unary(op: global, operand: name, isSuffix: false, isSizeofType: false))
    }
    guard cursor.hasPrefix("sr") else {
      return try parseBaseUnresolvedName()
    }
    cursor.advance(2)
    guard let c = cursor.peek() else {
      throw failure("expected unresolved type")
    }
    switch c {
    case "T", "D", "S":
      let type = try parseType(inCast: false)
      let base = try parseBaseUnresolvedName()
      var name = try tree.add(.qualified(scope: type, name: base, isLocal: false))
      if cursor.peek() == "I" {
        name = try parseTemplate(named: name)
        substitutions.append(name)
      }
      return name
    default:
      return try parseUnresolvedQualifiers(c)
    }
  }

  @inline(never)
  private mutating func parseUnresolvedQualifiers(_ c: Unicode.Scalar) throws(DemangleError)
    -> NodeID
  {
    var scope: NodeID?
    if c == "N" {
      cursor.advance()
      scope = try parseType(inCast: false)
    }
    while cursor.peek() != "E" {
      // GCC can emit the type and name without an E, against the ABI.
      if let scope, let c = cursor.peek(), !isDigit(c),
        case .qualified(let qualifiedScope, _, _) = tree[scope]
      {
        if case .template(let name, _) = tree[qualifiedScope] {
          substitutions.append(name)
        }
        substitutions.append(qualifiedScope)
        return scope
      }
      var name = try parseSourceName()
      if cursor.peek() == "I" {
        substitutions.append(name)
        name = try parseTemplate(named: name)
      }
      if let outer = scope {
        scope = try tree.add(.qualified(scope: outer, name: name, isLocal: false))
      } else {
        scope = name
      }
    }
    guard let scope else {
      throw failure("missing scope in unresolved name")
    }
    cursor.advance()
    let name = try parseBaseUnresolvedName()
    return try tree.add(.qualified(scope: scope, name: name, isLocal: false))
  }

  private mutating func parseBaseUnresolvedName() throws(DemangleError) -> NodeID {
    var name: NodeID
    if cursor.hasPrefix("on") {
      cursor.advance(2)
      (name, _) = try parseOperatorName(inExpression: true)
    } else if cursor.hasPrefix("dn") {
      cursor.advance(2)
      let destroyed: NodeID
      if isDigit(cursor.peek()) {
        destroyed = try parseSourceName()
      } else {
        destroyed = try parseType(inCast: false)
      }
      name = try tree.add(.destructor(destroyed))
    } else if isDigit(cursor.peek()) {
      name = try parseSourceName()
    } else {
      // GCC can omit on before an operator name, against the ABI: https://gcc.gnu.org/PR70182.
      (name, _) = try parseOperatorName(inExpression: true)
    }
    if cursor.peek() == "I" {
      name = try parseTemplate(named: name)
    }
    return name
  }

  @inline(never)
  private mutating func parseRequiresExpression() throws(DemangleError) -> NodeID {
    cursor.expect("r")
    let hasParams = cursor.peek() == "Q"
    cursor.advance()

    var parameters: [NodeID] = []
    if hasParams {
      while let c = cursor.peek(), c != "_" {
        parameters.append(try parseType(inCast: false))
      }
      try cursor.require("_", else: "expected requirement parameter")
    }

    var requirements: [NodeID] = []
    while let c = cursor.peek(), c != "E" {
      cursor.advance()
      switch c {
      case "X":
        let expr = try parseExpression()
        let isNoexcept = cursor.skip("N")
        var type: NodeID?
        if cursor.skip("R") {
          type = try parseName().name
        }
        requirements.append(
          try tree.add(
            .expressionRequirement(expr: expr, isNoexcept: isNoexcept, typeRequirement: type)))
      case "T":
        let type = try parseType(inCast: false)
        requirements.append(try tree.add(.typeRequirement(type)))
      case "Q":
        // Parsed as an expression, not a constraint expression.
        let constraint = try parseExpression()
        requirements.append(try tree.add(.nestedRequirement(constraint)))
      default:
        throw failure("unrecognized requirement code", at: cursor.position - 1)
      }
    }

    try cursor.require("E", else: "expected E after requirements")
    return try tree.add(.requires(parameters: parameters, requirements: requirements))
  }

  mutating func parseExpressionPrimary() throws(DemangleError) -> NodeID {
    cursor.expect("L")
    guard let c = cursor.peek() else {
      throw failure("expected primary expression")
    }

    // Z without _ is accepted: g++ omitted the underscore before -fabi-version=3.
    let primary: NodeID
    if c == "_" || c == "Z" {
      _ = cursor.skip("_")
      try cursor.require("Z", else: "expected mangled name")
      primary = try parseEncoding()
    } else {
      let type = try parseType(inCast: false)
      let isNegative = cursor.skip("n")
      if cursor.peek() == "E" {
        if tree.isBuiltin(type, named: "decltype(nullptr)") {
          // A nullptr has no value; one GCC once mangled is accepted too: https://gcc.gnu.org/PR91979.
        } else if case .closure = tree[type] {
          cursor.advance()
          return try tree.add(.lambda(closure: type))
        } else if tree.isArray(type) {
          cursor.advance()
          return try tree.add(.stringLiteral(type: type))
        } else {
          throw failure("missing literal value")
        }
      }
      var length = 0
      while let c = cursor.peek(ahead: length), c != "E" {
        length += 1
      }
      let value = cursor.text(count: length)
      cursor.advance(length)
      primary = try tree.add(.literal(type: type, value: value, isNegative: isNegative))
    }
    try cursor.require("E", else: "expected E after literal")
    return primary
  }

  mutating func parseClosureTypeName() throws(DemangleError) -> NodeID {
    cursor.expect("U")
    cursor.expect("l")

    let enclosingLambdaLevel = scope.lambdaLevel
    scope.lambdaLevel = scope.templates.count

    var templateArgs: [NodeID] = []
    var template: NodeID?
    while cursor.remaining > 1 && cursor.peek() == "T" {
      guard let (arg, value) = try parseTemplateParamDecl() else {
        break
      }
      templateArgs.append(arg)
      let lambda = if let template { template } else { try pushTemplate(named: "lambda") }
      template = lambda
      tree.appendTemplateArg(value, to: lambda)
    }

    var templateArgsConstraint: NodeID?
    if cursor.peek() == "Q" {
      templateArgsConstraint = try parseConstraintExpression()
    }

    let parameters = try parseParameterTypes(hasExplicitObjectParameter: false)

    scope.lambdaLevel = enclosingLambdaLevel
    if template != nil {
      scope.templates.removeLast()
    }

    var callConstraint: NodeID?
    if cursor.peek() == "Q" {
      callConstraint = try parseConstraintExpression()
    }

    try cursor.require("E", else: "expected E after closure type name")
    let number = try cursor.parseCompactNumber()
    return try tree.add(
      .closure(
        templateArgs: templateArgs, templateArgsConstraint: templateArgsConstraint,
        parameters: parameters, number: number, callConstraint: callConstraint))
  }

  /// An empty template named `name` in scope, whose arguments the declarations being parsed add.
  private mutating func pushTemplate(named name: String) throws(DemangleError) -> NodeID {
    let name = try tree.add(.name(name))
    let template = try tree.add(.template(name: name, args: []))
    scope.templates.append(template)
    return template
  }

  /// A template parameter's declaration and the name it is referred to by, or nil, reading nothing, when none is next.
  mutating func parseTemplateParamDecl() throws(DemangleError) -> (param: NodeID, value: NodeID)? {
    if cursor.remaining < 2 || cursor.peek() != "T" {
      return nil
    }
    try descend()
    defer { ascend() }
    switch cursor.peek(ahead: 1) {
    case "y":
      cursor.advance(2)
      let index = scope.typeParamCount
      scope.typeParamCount += 1
      let name = try tree.add(.templateParamName(prefix: "$T", index: index))
      return (try tree.add(.typeTemplateParam(name: name)), name)
    case "k":
      let wasInConstraint = scope.isInConstraint
      scope.isInConstraint = true
      defer { scope.isInConstraint = wasInConstraint }

      cursor.advance(2)
      let constraint = try parseName().name
      let index = scope.typeParamCount
      scope.typeParamCount += 1
      let name = try tree.add(.templateParamName(prefix: "$T", index: index))
      return (try tree.add(.constrainedTypeTemplateParam(name: name, constraint: constraint)), name)
    case "n":
      cursor.advance(2)
      let index = scope.nonTypeParamCount
      scope.nonTypeParamCount += 1
      let name = try tree.add(.templateParamName(prefix: "$N", index: index))
      let type = try parseType(inCast: false)
      return (try tree.add(.nonTypeTemplateParam(name: name, type: type)), name)
    case "t":
      cursor.advance(2)
      let index = scope.templateParamCount
      scope.templateParamCount += 1
      let name = try tree.add(.templateParamName(prefix: "$TT", index: index))
      let (parameters, constraint) = try parseTemplateTemplateParams()
      return (
        try tree.add(
          .templateTemplateParam(name: name, parameters: parameters, constraint: constraint)), name
      )
    case "p":
      cursor.advance(2)
      let start = cursor.position
      guard let (param, value) = try parseTemplateParamDecl() else {
        throw failure("expected lambda template parameter", at: start)
      }
      return (try tree.add(.templateParamPack(param)), value)
    default:
      return nil
    }
  }

  @inline(never)
  private mutating func parseTemplateTemplateParams() throws(DemangleError) -> (
    [NodeID], constraint: NodeID?
  ) {
    var parameters: [NodeID] = []
    var template: NodeID?
    var constraint: NodeID?
    while true {
      guard let c = cursor.peek() else {
        throw failure("expected closure template parameter")
      }
      if c == "E" {
        cursor.advance()
        break
      }
      let start = cursor.position
      guard let (param, value) = try parseTemplateParamDecl() else {
        throw failure("expected closure template parameter", at: start)
      }
      parameters.append(param)
      let templateTemplate =
        if let template { template } else { try pushTemplate(named: "template_template") }
      template = templateTemplate
      tree.appendTemplateArg(value, to: templateTemplate)

      if cursor.peek() == "Q" {
        constraint = try parseConstraintExpression()
        if cursor.peek() != "E" {
          throw failure("expected end of template template parameters after constraint")
        }
      }
    }
    if template != nil {
      scope.templates.removeLast()
    }
    return (parameters, constraint)
  }

  mutating func parseUnnamedType() throws(DemangleError) -> NodeID {
    cursor.expect("U")
    cursor.expect("t")
    let type = try tree.add(.unnamedType(number: cursor.parseCompactNumber()))
    substitutions.append(type)
    return type
  }

  mutating func parseUnnamedEnum() throws(DemangleError) -> NodeID {
    cursor.expect("U")
    cursor.expect("e")
    let underlying = try parseType(inCast: false)
    let name = try parseSourceName()
    let type = try tree.add(.unnamedEnum(underlying: underlying, name: name))
    substitutions.append(type)
    return type
  }

  mutating func parseConstraintExpression() throws(DemangleError) -> NodeID {
    cursor.expect("Q")

    let wasInConstraint = scope.isInConstraint
    scope.isInConstraint = true
    defer { scope.isInConstraint = wasInConstraint }

    return try parseExpression()
  }

  mutating func parseSubstitution(forPrefix: Bool) throws(DemangleError) -> NodeID {
    cursor.expect("S")
    guard let c = cursor.peek() else {
      throw failure("missing substitution index")
    }
    let start = cursor.position
    guard c == "_" || isDigit(c) || isUpper(c) else {
      cursor.advance()
      // A constructor or destructor's prefix takes the long form, as c++filt prints it.
      let isVerbose = forPrefix && (cursor.peek() == "C" || cursor.peek() == "D")
      guard var a = (isVerbose ? verboseSubstitutions : standardSubstitutions)[c] else {
        throw failure("unrecognized substitution code", at: start)
      }
      if cursor.peek() == "B" {
        a = try parseABITags(of: a)
        substitutions.append(a)
      }
      return a
    }

    let id = try cursor.parseSequenceID(endMayBeMissing: false)
    if id >= substitutions.count {
      throw failure(
        "substitution index out of range (\(id) >= \(substitutions.count))", at: start)
    }

    let substituted = substitutions[id]
    var templates = scope.templates
    var lambdaLevel = scope.lambdaLevel
    let copied = try tree.copyForSubstitution(
      substituted, templates: &templates, lambdaLevel: &lambdaLevel,
      isInConstraint: scope.isInConstraint, at: start)
    scope.lambdaLevel = lambdaLevel
    return copied ?? substituted
  }
}

extension Tree {
  func isArray(_ type: NodeID) -> Bool {
    var type = type
    if case .typeWithQualifiers(let base, _) = self[type] {
      type = base
    }
    if case .array = self[type] {
      return true
    }
    return false
  }

  /// A copy of `substituted` whose template parameters refer to the templates in scope where it is substituted, or nil
  /// when none needs to change. A template is pushed by skip and popped by replace.
  mutating func copyForSubstitution(
    _ substituted: NodeID, templates: inout [NodeID?], lambdaLevel: inout Int?,
    isInConstraint: Bool, at offset: Int
  ) throws(DemangleError) -> NodeID? {
    var enclosingLambdaLevels: [Int?] = []
    // lookup: membership of nodes already visited
    var seen = Set<NodeID>()
    return try rewrite(
      substituted, depth: 0,
      skip: { (a: NodeID, tree: Tree) -> Bool in
        switch tree[a] {
        case .typed(let name, _):
          if case .template = tree[name] {
            templates.append(name)
            enclosingLambdaLevels.append(lambdaLevel)
            lambdaLevel = nil
          }
          return false
        case .closure:
          enclosingLambdaLevels.append(lambdaLevel)
          lambdaLevel = templates.count
          return false
        case .templateParam, .lambdaAuto:
          return false
        default:
          return !seen.insert(a).inserted
        }
      },
      replace: { (a: NodeID, tree: inout Tree, depth: Int) throws(DemangleError) -> NodeID? in
        let index: Int
        switch tree[a] {
        case .typed(let name, _):
          if case .template = tree[name] {
            templates.removeLast()
            lambdaLevel = enclosingLambdaLevels.removeLast()
          }
          return nil
        case .closure:
          lambdaLevel = enclosingLambdaLevels.removeLast()
          return nil
        case .templateParam(let i, _):
          index = i
        case .lambdaAuto(let i):
          index = i
        case .packExpansion(let base, let pack):
          let found = try tree.findArgumentPack(base, depth: depth)
          if found != pack {
            return try tree.add(.packExpansion(base: base, pack: found))
          }
          return nil
        default:
          return nil
        }
        if isInConstraint {
          return try tree.add(.name("T\(index)"))
        }
        if lambdaLevel != nil {
          if case .lambdaAuto = tree[a] {
            return nil
          }
          return try tree.add(.lambdaAuto(index: index))
        }
        let template: NodeID?
        if let last = templates.last {
          template = last
        } else if case .template = tree[substituted] {
          // clang can start with a template that a parameter refers to; this may be wrong.
          template = substituted
        } else {
          throw .malformed(
            reason: "substituted template parameter not in scope of template", offset: offset)
        }
        guard let template else {
          return try tree.add(.templateParam(index: index, template: nil))
        }
        let args = tree.templateArgs(of: template)
        if index >= args.count {
          throw .malformed(
            reason: "substituted template index out of range (\(index) >= \(args.count))",
            offset: offset)
        }
        return try tree.add(.templateParam(index: index, template: template))
      })
  }
}
