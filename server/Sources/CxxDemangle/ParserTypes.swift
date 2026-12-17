// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

// lookup: read by the mangled letter
private let builtinTypes: [Unicode.Scalar: String] = [
  "a": "signed char",
  "b": "bool",
  "c": "char",
  "d": "double",
  "e": "long double",
  "f": "float",
  "g": "__float128",
  "h": "unsigned char",
  "i": "int",
  "j": "unsigned int",
  "l": "long",
  "m": "unsigned long",
  "n": "__int128",
  "o": "unsigned __int128",
  "s": "short",
  "t": "unsigned short",
  "v": "void",
  "w": "wchar_t",
  "x": "long long",
  "y": "unsigned long long",
  "z": "...",
]

// lookup: read by the mangled letter
private let qualifierNames: [Unicode.Scalar: String] = [
  "r": "restrict",
  "V": "volatile",
  "K": "const",
]

/// The builtin type a fixed-point type's code names after `DA`, `DR` or `DSD`.
private func fixedPointPrefix(_ c: Unicode.Scalar?) -> String? {
  switch c {
  case "s":
    return "short "
  case "t":
    return "unsigned short "
  case "i":
    return ""
  case "j":
    return "unsigned "
  case "l":
    return "long "
  case "m":
    return "unsigned long "
  default:
    return nil
  }
}

// Each kind of type, expression and name is parsed by its own function, kept out of line, so that a level of recursion
// holds one kind's locals: the depth bound is measured against the stack.
extension Parser {
  mutating func parseType(inCast: Bool) throws(DemangleError) -> NodeID {
    try descend()
    defer { ascend() }
    if cursor.isAtEnd {
      throw failure("expected type")
    }

    let qualifiers = try parseCVQualifiers()
    guard let c = cursor.peek() else {
      throw failure("expected type")
    }

    if let builtin = builtinTypes[c] {
      cursor.advance()
      let type = try tree.add(.builtin(builtin))
      guard let qualifiers else {
        return type
      }
      let qualified = try tree.add(.typeWithQualifiers(base: type, qualifiers: qualifiers))
      substitutions.append(qualified)
      return qualified
    }

    var (type, isCandidate) = try parseUnqualifiedType(c, inCast: inCast)
    // CV-qualifiers before a function type apply to `this`: the unqualified function type is no substitution candidate.
    if qualifiers != nil && c == "F" {
      isCandidate = false
    }
    if isCandidate {
      substitutions.append(type)
    }

    if let qualifiers {
      type = try qualify(type, with: qualifiers)
      substitutions.append(type)
    }
    return type
  }

  /// The type `c` begins, and whether it is a substitution candidate.
  private mutating func parseUnqualifiedType(_ c: Unicode.Scalar, inCast: Bool)
    throws(DemangleError) -> (NodeID, isCandidate: Bool)
  {
    switch c {
    case "u":
      return (try parseVendorExtendedType(), true)
    case "F":
      return (try parseFunctionType(), true)
    case "N", "W", "Z", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
      return (try parseName().name, true)
    case "A":
      return (try parseArrayType(inCast: inCast), true)
    case "M":
      return (try parsePointerToMemberType(inCast: inCast), true)
    case "T":
      return (try parseTemplateParamType(inCast: inCast), true)
    case "S":
      return try parseSubstitutedType(inCast: inCast)
    case "O", "P", "R", "C", "G":
      return (try parseCompoundType(c, inCast: inCast), true)
    case "U":
      return try parseVendorQualifiedType(inCast: inCast)
    case "D":
      return try parseDType(inCast: inCast)
    default:
      throw failure("unrecognized type code")
    }
  }

  @inline(never)
  private mutating func parseCompoundType(_ c: Unicode.Scalar, inCast: Bool)
    throws(DemangleError) -> NodeID
  {
    cursor.advance()
    let base = try parseType(inCast: inCast)
    switch c {
    case "O":
      return try tree.add(.rvalueReference(base))
    case "P":
      return try tree.add(.pointer(base))
    case "R":
      return try tree.add(.reference(base))
    case "C":
      return try tree.add(.complex(base))
    default:
      return try tree.add(.imaginary(base))
    }
  }

  @inline(never)
  private mutating func parseVendorExtendedType() throws(DemangleError) -> NodeID {
    cursor.advance()
    let name = try parseSourceName()
    guard cursor.skip("I") else {
      return name
    }
    let base = try parseType(inCast: false)
    try cursor.require("E", else: "expected E after transformed type")
    return try tree.add(.transformed(name: tree.text(of: name), base: base))
  }

  @inline(never)
  private mutating func parseTemplateParamType(inCast: Bool) throws(DemangleError) -> NodeID {
    if let c = cursor.peek(ahead: 1), c == "s" || c == "u" || c == "e" {
      cursor.advance(2)
      let keyword =
        switch c {
        case "s": "struct"
        case "u": "union"
        default: "enum"
        }
      let name = try parseName().name
      return try tree.add(.elaborated(keyword: keyword, type: name))
    }

    let param = try parseTemplateParam()
    guard cursor.peek() == "I" else {
      return param
    }
    if inCast {
      return try parseCastTemplateArgs(of: param, isCandidate: true)
    }
    substitutions.append(param)
    return try parseTemplate(named: param)
  }

  @inline(never)
  private mutating func parseSubstitutedType(inCast: Bool) throws(DemangleError) -> (
    NodeID, isCandidate: Bool
  ) {
    let c = cursor.peek(ahead: 1)
    guard isDigit(c) || c == "_" || isUpper(c) else {
      let name = try parseName().name
      // This substitution is not itself a substitution candidate, unless template arguments were added.
      if let c, name == standardSubstitutions[c] || name == verboseSubstitutions[c] {
        return (name, false)
      }
      return (name, true)
    }
    var type = try parseSubstitution(forPrefix: false)
    if case .module = tree[type] {
      let isCast: Bool
      (type, isCast) = try parseUnqualifiedName(in: type)
      if isCast {
        try checkCastTemplateParamsBound(in: type)
      }
      substitutions.append(type)
    }
    guard cursor.peek() == "I" else {
      return (type, false)
    }
    guard inCast, case .templateParam = tree[type] else {
      return (try parseTemplate(named: type), true)
    }
    let withArgs = try parseCastTemplateArgs(of: type, isCandidate: false)
    return (withArgs, withArgs != type)
  }

  @inline(never)
  private mutating func parseVendorQualifiedType(inCast: Bool) throws(DemangleError) -> (
    NodeID, isCandidate: Bool
  ) {
    if cursor.remaining < 2 {
      throw failure("expected source name or unnamed type")
    }
    switch cursor.peek(ahead: 1) {
    case "e":
      return (try parseUnnamedEnum(), false)
    case "l":
      return (try parseClosureTypeName(), false)
    case "t":
      return (try parseUnnamedType(), false)
    default:
      cursor.advance()
      var qualifier = try parseSourceName()
      if cursor.peek() == "I" {
        qualifier = try parseTemplate(named: qualifier)
      }
      let type = try parseType(inCast: inCast)
      return (try tree.add(.vendorQualified(qualifier: qualifier, type: type)), true)
    }
  }

  @inline(never)
  private mutating func parseDType(inCast: Bool) throws(DemangleError) -> (
    NodeID, isCandidate: Bool
  ) {
    cursor.advance()
    guard let c = cursor.peek() else {
      throw failure("expected D code for type")
    }
    cursor.advance()

    switch c {
    case "T", "t":
      return (try parseDecltype(), true)
    case "p":
      return (try parsePackExpansionType(inCast: inCast), true)
    case "F":
      return (try parseFloatingOrFixedPointType(inCast: inCast), false)
    case "v":
      return (try parseVectorType(inCast: inCast), true)
    case "B", "U":
      return (try parseBitIntType(isSigned: c == "B"), true)
    case "k", "K":
      return (try parsePlaceholderType(c), false)
    default:
      return (try parseDBuiltinType(c), false)
    }
  }

  @inline(never)
  private mutating func parseDecltype() throws(DemangleError) -> NodeID {
    let expr = try parseExpression()
    try cursor.require("E", else: "expected E after expression in type")
    return try tree.add(.decltype(expr))
  }

  @inline(never)
  private mutating func parsePackExpansionType(inCast: Bool) throws(DemangleError) -> NodeID {
    let base = try parseType(inCast: inCast)
    let pack = try tree.findArgumentPack(base, depth: 0)
    return try tree.add(.packExpansion(base: base, pack: pack))
  }

  @inline(never)
  private mutating func parseBitIntType(isSigned: Bool) throws(DemangleError) -> NodeID {
    let size: NodeID
    if isDigit(cursor.peek()) {
      size = try tree.add(.name("\(cursor.parseNumber())"))
    } else {
      size = try parseExpression()
    }
    try cursor.require("_", else: "expected _ after _BitInt size")
    return try tree.add(.bitInt(size: size, isSigned: isSigned))
  }

  /// `Dk` (auto) or `DK` (decltype(auto)) constrained by a concept's name.
  @inline(never)
  private mutating func parsePlaceholderType(_ c: Unicode.Scalar) throws(DemangleError) -> NodeID {
    let name = try parseName().name
    return try tree.add(.suffixed(base: name, suffix: c == "k" ? "auto" : "decltype(auto)"))
  }

  /// A type after `D` that holds no other: a builtin, a fixed-point type, or `auto`.
  @inline(never)
  private mutating func parseDBuiltinType(_ c: Unicode.Scalar) throws(DemangleError) -> NodeID {
    switch c {
    case "a":
      return try tree.add(.name("auto"))
    case "c":
      return try tree.add(.name("decltype(auto)"))
    case "f":
      return try tree.add(.builtin("decimal32"))
    case "d":
      return try tree.add(.builtin("decimal64"))
    case "e":
      return try tree.add(.builtin("decimal128"))
    case "h":
      return try tree.add(.builtin("half"))
    case "u":
      return try tree.add(.builtin("char8_t"))
    case "s":
      return try tree.add(.builtin("char16_t"))
    case "i":
      return try tree.add(.builtin("char32_t"))
    case "n":
      return try tree.add(.builtin("decltype(nullptr)"))
    case "A", "R":
      if cursor.isAtEnd {
        throw failure("missing D{A,R} code in type")
      }
      guard let prefix = fixedPointPrefix(cursor.peek()) else {
        throw failure("unrecognized D{A,R} code in type")
      }
      cursor.advance()
      return try tree.add(.builtin(prefix + (c == "A" ? "_Accum" : "_Fract")))
    case "S":
      if cursor.remaining < 3 {
        throw failure("missing DS code in type")
      }
      if cursor.peek() != "D" {
        throw failure("unrecognized DS code in type")
      }
      let suffix: String
      switch cursor.peek(ahead: 1) {
      case "A":
        suffix = "_Accum"
      case "R":
        suffix = "_Fract"
      default:
        throw failure("unrecognized DSD code in type")
      }
      guard let prefix = fixedPointPrefix(cursor.peek(ahead: 2)) else {
        throw failure("unrecognized DSD{A,R} code in type")
      }
      cursor.advance(3)
      return try tree.add(.builtin("_Sat " + prefix + suffix))
    default:
      throw failure("unrecognized D code in type")
    }
  }

  /// `DF` and its bits: `_Float<bits>`, `_Float<bits>x`, `std::bfloat16_t`, or a fixed-point type.
  @inline(never)
  private mutating func parseFloatingOrFixedPointType(inCast: Bool) throws(DemangleError) -> NodeID
  {
    var bits: Int?
    if isDigit(cursor.peek()) {
      bits = try cursor.parseNumber()
    }
    let isAccum = bits != nil
    if cursor.peek() == "_" || cursor.peek() == "x" {
      guard let bits, bits != 0 else {
        throw failure("expected non-zero number of bits")
      }
      let isExtended = cursor.peek() == "x"
      cursor.advance()
      return try tree.add(.binaryFloat(bits: bits, isExtended: isExtended))
    }
    if cursor.peek() == "b" {
      if bits != 16 {
        throw failure("expected bits to be 16 for std::bfloat16_t")
      }
      cursor.advance()
      return try tree.add(.builtin("std::bfloat16_t"))
    }
    let base = try parseType(inCast: inCast)
    if isDigit(cursor.peek()) {
      _ = try cursor.parseNumber()
    }
    var isSaturating = false
    if !cursor.isAtEnd {
      isSaturating = cursor.peek() == "s"
      cursor.advance()
    }
    return try tree.add(.fixedPoint(base: base, isAccum: isAccum, isSaturating: isSaturating))
  }

  /// `type` qualified by `qualifiers`, merged into the qualifiers it already has.
  private mutating func qualify(_ type: NodeID, with qualifiers: NodeID) throws(DemangleError)
    -> NodeID
  {
    switch tree[type] {
    case .function:
      return try tree.add(.methodWithQualifiers(method: type, qualifiers: qualifiers, ref: nil))
    case .methodWithQualifiers(let method, let existing, let ref):
      // a new node: `type` may be a substitution another part of the name holds
      let merged = try tree.mergeQualifiers(qualifiers, existing)
      return try tree.add(.methodWithQualifiers(method: method, qualifiers: merged, ref: ref))
    case .typeWithQualifiers(let base, let existing):
      let merged = try tree.mergeQualifiers(qualifiers, existing)
      return try tree.add(.typeWithQualifiers(base: base, qualifiers: merged))
    default:
      return try tree.add(.typeWithQualifiers(base: type, qualifiers: qualifiers))
    }
  }

  /// In a cast operator's type, template-args after a template-param make a template template param only when a
  /// second set follows; otherwise they belong to the prefix, which reads them again.
  private mutating func parseCastTemplateArgs(of param: NodeID, isCandidate: Bool)
    throws(DemangleError) -> NodeID
  {
    // The tree is not rolled back: what the try added is unreachable, and what it changed in place stays changed.
    let checkpoint = (cursor, substitutions, scope)
    let parsed: (args: [NodeID], constraint: NodeID?)
    do {
      parsed = try parseTemplateArgs()
    } catch .malformed {
      (cursor, substitutions, scope) = checkpoint
      return param
    }
    guard cursor.peek() == "I" else {
      (cursor, substitutions, scope) = checkpoint
      return param
    }
    if isCandidate {
      substitutions.append(param)
    }
    let template = try tree.add(.template(name: param, args: parsed.args))
    return try constrained(template, by: parsed.constraint)
  }

  mutating func parseCVQualifiers() throws(DemangleError) -> NodeID? {
    var qualifiers: [NodeID] = []
    while let c = cursor.peek() {
      if let name = qualifierNames[c] {
        qualifiers.insert(try tree.add(.qualifier(name: name, exprs: [])), at: 0)
        cursor.advance()
      } else if c == "D" && cursor.remaining > 1,
        let qualifier = try parseExceptionQualifier()
      {
        qualifiers.insert(qualifier, at: 0)
      } else {
        break
      }
    }
    if qualifiers.isEmpty {
      return nil
    }
    return try tree.add(.qualifiers(qualifiers))
  }

  /// `transaction_safe`, `noexcept` or `throw`, after `D`; nil, reading nothing, for another `D`.
  private mutating func parseExceptionQualifier() throws(DemangleError) -> NodeID? {
    switch cursor.peek(ahead: 1) {
    case "x":
      cursor.advance(2)
      return try tree.add(.qualifier(name: "transaction_safe", exprs: []))
    case "o":
      cursor.advance(2)
      return try tree.add(.qualifier(name: "noexcept", exprs: []))
    case "O":
      cursor.advance(2)
      let expr = try parseExpression()
      try cursor.require("E", else: "expected E after computed noexcept expression")
      return try tree.add(.qualifier(name: "noexcept", exprs: [expr]))
    case "w":
      cursor.advance(2)
      let types = try parseParameterTypes(hasExplicitObjectParameter: false)
      try cursor.require("E", else: "expected E after throw parameter list")
      return try tree.add(.qualifier(name: "throw", exprs: types))
    default:
      return nil
    }
  }

  mutating func parseRefQualifier() -> RefQualifier? {
    if cursor.skip("R") {
      return .lvalue
    }
    if cursor.skip("O") {
      return .rvalue
    }
    return nil
  }

  /// A function's parameter types; none for a lone `void`.
  mutating func parseParameterTypes(hasExplicitObjectParameter: Bool) throws(DemangleError)
    -> [NodeID]
  {
    var types: [NodeID] = []
    while let c = cursor.peek() {
      if c == "E" || c == "." || c == "Q" {
        break
      }
      if (c == "R" || c == "O") && cursor.peek(ahead: 1) == "E" {
        break
      }
      var type = try parseType(inCast: false)
      if types.isEmpty && hasExplicitObjectParameter {
        type = try tree.add(.explicitObjectParameter(type))
      }
      types.append(type)
    }

    if types.isEmpty {
      throw failure("expected at least one type in type list")
    }

    if types.count == 1, tree.isBuiltin(types[0], named: "void") {
      return []
    }
    return types
  }

  @inline(never)
  private mutating func parseFunctionType() throws(DemangleError) -> NodeID {
    cursor.expect("F")
    _ = cursor.skip("Y")
    var function = try parseBareFunctionType(
      hasReturnType: true, hasExplicitObjectParameter: false)
    if let ref = parseRefQualifier() {
      function = try tree.add(.methodWithQualifiers(method: function, qualifiers: nil, ref: ref))
    }
    try cursor.require("E", else: "expected E after function type")
    return function
  }

  mutating func parseBareFunctionType(hasReturnType: Bool, hasExplicitObjectParameter: Bool)
    throws(DemangleError) -> NodeID
  {
    var returnType: NodeID?
    if cursor.skip("J") || hasReturnType {
      returnType = try parseType(inCast: false)
    }
    let parameters = try parseParameterTypes(
      hasExplicitObjectParameter: hasExplicitObjectParameter)
    // parseEncoding marks a local name's function.
    return try tree.add(
      .function(returnType: returnType, parameters: parameters, isLocalNameScope: false))
  }

  @inline(never)
  private mutating func parseArrayType(inCast: Bool) throws(DemangleError) -> NodeID {
    cursor.expect("A")

    guard let c = cursor.peek() else {
      throw failure("missing array dimension")
    }

    var dimension: NodeID?
    if isDigit(c) {
      var i = 1
      while isDigit(cursor.peek(ahead: i)) {
        i += 1
      }
      dimension = try tree.add(.name(cursor.text(count: i)))
      cursor.advance(i)
    } else if c != "_" {
      dimension = try parseExpression()
    }

    try cursor.require("_", else: "expected _ after dimension")

    let element = try parseType(inCast: inCast)

    // Qualifiers on the element of an array type go on the whole array type.
    if case .typeWithQualifiers(let base, let qualifiers) = tree[element] {
      let array = try tree.add(.array(dimension: dimension, element: base))
      return try tree.add(.typeWithQualifiers(base: array, qualifiers: qualifiers))
    }
    return try tree.add(.array(dimension: dimension, element: element))
  }

  @inline(never)
  private mutating func parseVectorType(inCast: Bool) throws(DemangleError) -> NodeID {
    guard cursor.peek() != nil else {
      throw failure("expected vector dimension")
    }

    let dimension: NodeID
    if cursor.skip("_") {
      dimension = try parseExpression()
    } else {
      dimension = try tree.add(.name("\(cursor.parseNumber())"))
    }

    try cursor.require("_", else: "expected _ after vector dimension")

    let base = try parseType(inCast: inCast)
    return try tree.add(.vector(dimension: dimension, base: base))
  }

  @inline(never)
  private mutating func parsePointerToMemberType(inCast: Bool) throws(DemangleError) -> NodeID {
    cursor.expect("M")
    let classType = try parseType(inCast: false)

    // For a pointer to member function this adds a non-member function type to the substitutions: wrong, but harmless,
    // as a member function type is never substituted.
    let member = try parseType(inCast: inCast)
    return try tree.add(.pointerToMember(classType: classType, member: member))
  }

  mutating func parseTemplateParam() throws(DemangleError) -> NodeID {
    let start = cursor.position
    cursor.expect("T")

    var level = 0
    if cursor.skip("L") {
      level = try cursor.parseCompactNumber()
    }

    let index = try cursor.parseCompactNumber()

    if scope.isInConstraint {
      return try tree.add(.name(cursor.text(from: start, to: cursor.position - 1)))
    }

    if level >= scope.templates.count {
      if level == scope.lambdaLevel {
        // Lambda auto params are mangled as template params: https://gcc.gnu.org/PR78252.
        return try tree.add(.lambdaAuto(index: index))
      }
      throw failure(
        "template parameter is not in scope of template (level \(level) >= \(scope.templates.count))",
        at: start)
    }

    guard let template = scope.templates[level] else {
      return try tree.add(.templateParam(index: index, template: nil))
    }
    let args = tree.templateArgs(of: template)

    if index >= args.count {
      if level == scope.lambdaLevel {
        return try tree.add(.lambdaAuto(index: index))
      }
      throw failure("template index out of range (\(index) >= \(args.count))", at: start)
    }

    return try tree.add(.templateParam(index: index, template: template))
  }

  /// Points the cast's unbound template parameters in `a` at `template`.
  mutating func bindCastTemplateParams(in a: NodeID, to template: NodeID) throws(DemangleError) {
    try visitCastTemplateParams(in: a, binding: template)
  }

  /// Fails if a template parameter in `a` is still unbound: a cast's forward reference inside another cast.
  mutating func checkCastTemplateParamsBound(in a: NodeID) throws(DemangleError) {
    try visitCastTemplateParams(in: a, binding: nil)
  }

  private mutating func visitCastTemplateParams(in a: NodeID, binding template: NodeID?)
    throws(DemangleError)
  {
    var argCount: Int?
    if let template, case .template(_, let args) = tree[template] {
      argCount = args.count
    }
    let position = cursor.position
    func failure(_ reason: String) -> DemangleError {
      .malformed(reason: reason, offset: position)
    }
    // lookup: membership of nodes already visited
    var seen = Set<NodeID>()
    try tree.traverse(a, depth: 0) {
      (id: NodeID, tree: inout Tree, depth: Int) throws(DemangleError) -> Bool in
      switch tree[id] {
      case .templateParam(let index, let bound):
        if bound != nil {
          if argCount != nil {
            throw failure("duplicate template parameters")
          }
          return false
        }
        guard let template, let argCount else {
          throw failure("cast template parameter not in scope of template")
        }
        if index >= argCount {
          throw failure("cast template index out of range (\(index) >= \(argCount))")
        }
        tree[id] = .templateParam(index: index, template: template)
        return false
      case .closure:
        // A closure type holds no template params of the cast (https://gcc.gnu.org/PR78252), so one left unbound
        // in it is refused, binding or not: nothing else binds it, and the printer cannot print it.
        try tree.traverse(id, depth: depth) {
          (a: NodeID, tree: inout Tree, _: Int) throws(DemangleError) -> Bool in
          if case .templateParam(_, nil) = tree[a] {
            throw failure("cast template parameter not in scope of template")
          }
          return seen.insert(a).inserted
        }
        return false
      default:
        return seen.insert(id).inserted
      }
    }
  }

  mutating func parseTemplateArgs() throws(DemangleError) -> (args: [NodeID], constraint: NodeID?) {
    precondition(
      cursor.peek() == "I" || cursor.peek() == "J", "parseTemplateArgs not at I or J")
    cursor.advance()

    var args: [NodeID] = []
    var constraint: NodeID?
    while cursor.peek() != "E" {
      args.append(try parseTemplateArg(previous: args))

      if cursor.peek() == "Q" {
        constraint = try parseConstraintExpression()
        if cursor.peek() != "E" {
          throw failure("expected end of template arguments after constraint")
        }
      }
    }
    cursor.advance()
    return (args, constraint)
  }

  mutating func parseTemplateArg(previous: [NodeID]) throws(DemangleError) -> NodeID {
    try descend()
    defer { ascend() }
    guard let c = cursor.peek() else {
      throw failure("missing template argument")
    }
    switch c {
    case "X":
      cursor.advance()
      let expr = try parseExpression()
      try cursor.require("E", else: "missing end of expression")
      return expr
    case "L":
      return try parseExpressionPrimary()
    case "I", "J":
      let (args, constraint) = try parseTemplateArgs()
      return try constrained(tree.add(.argumentPack(args)), by: constraint)
    case "T":
      switch cursor.peek(ahead: 1) {
      case "y", "n", "t", "p", "k":
        return try parseTemplateParamQualifiedArg(previous: previous)
      default:
        return try parseType(inCast: false)
      }
    default:
      return try parseType(inCast: false)
    }
  }

  @inline(never)
  private mutating func parseTemplateParamQualifiedArg(previous: [NodeID]) throws(DemangleError)
    -> NodeID
  {
    let start = cursor.position

    // Template parameters in a template parameter declaration refer to the earlier arguments of the same template.
    let unnamed = try tree.add(.name(""))
    scope.templates.append(try tree.add(.template(name: unnamed, args: previous)))
    let param = try parseTemplateParamDecl()?.param
    scope.templates.removeLast()

    guard let param else {
      throw failure("expected template parameter as template argument", at: start)
    }
    let arg = try parseTemplateArg(previous: [])
    return try tree.add(.templateParamQualifiedArg(param: param, arg: arg))
  }

  mutating func parseTemplate(named name: NodeID) throws(DemangleError) -> NodeID {
    let (args, constraint) = try parseTemplateArgs()
    let template = try tree.add(.template(name: name, args: args))
    return try constrained(template, by: constraint)
  }
}
