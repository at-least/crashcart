// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

/// The templates in scope where the parse stands, which a template parameter refers to.
struct TemplateScope {
  /// Innermost last; nil for a cast operator's template, whose parameters are bound once it is parsed.
  var templates: [NodeID?] = []
  /// The count of `templates` where the lambda being parsed began: its auto parameters are mangled as template
  /// parameters of that level.
  var lambdaLevel: Int?
  /// Template parameters in a constraint expression are not substituted: enclosing template parameter levels are not
  /// tracked.
  var isInConstraint = false
  var typeParamCount = 0
  var nonTypeParamCount = 0
  var templateParamCount = 0
}

struct Parser {
  var cursor: Cursor
  var tree = Tree()
  /// What a substitution `S_`, `S0_`, ... refers to, in the order the name introduced it.
  var substitutions: [NodeID] = []
  var scope = TemplateScope()
  /// Counted where the grammar recurses: in parseType, parseExpression, parseEncoding, parseTemplateArg, parseName,
  /// parseUnresolvedName and parseTemplateParamDecl, which every recursion passes through.
  private var depth = 0
  /// One set per parse: a node of either set is told apart from a copy by identity.
  // lookup: read by the substitution's letter
  let standardSubstitutions: [Unicode.Scalar: NodeID]
  // lookup: read by the substitution's letter
  let verboseSubstitutions: [Unicode.Scalar: NodeID]

  init(_ bytes: [UInt8], from start: Int, to end: Int) throws(DemangleError) {
    cursor = Cursor(bytes, from: start, to: end)
    standardSubstitutions = try makeStandardSubstitutions(in: &tree)
    verboseSubstitutions = try makeVerboseSubstitutions(in: &tree)
  }

  /// Counts a level of recursion, which the caller uncounts with `defer { ascend() }`.
  mutating func descend() throws(DemangleError) {
    depth += 1
    if depth > maxDepth {
      throw .tooDeep
    }
  }

  mutating func ascend() {
    depth -= 1
  }

  func failure(_ reason: String, at offset: Int? = nil) -> DemangleError {
    cursor.failure(reason, at: offset)
  }

  mutating func parseMangledName() throws(DemangleError) -> NodeID {
    var a = try parseEncoding()
    while cursor.remaining > 1, cursor.peek() == ".",
      isLower(cursor.peek(ahead: 1)) || cursor.peek(ahead: 1) == "_"
        || isDigit(cursor.peek(ahead: 1))
    {
      a = try parseCloneSuffix(of: a)
    }
    if !cursor.isAtEnd {
      throw failure("unparsed characters at end of mangled name")
    }
    return a
  }

  mutating func parseEncoding(inLocalName: Bool = false) throws(DemangleError) -> NodeID {
    try descend()
    defer { ascend() }
    guard let c = cursor.peek() else {
      throw failure("expected encoding")
    }
    if c == "G" || c == "T" {
      return try parseSpecialName()
    }

    let (parsed, hasExplicitObjectParameter) = try parseName()
    let name = try tree.simplify(parsed, depth: 0)

    if cursor.isAtEnd || cursor.peek() == "E" {
      return name
    }

    let template = tree.template(naming: name)
    let enclosingLambdaLevel = scope.lambdaLevel
    if let template {
      scope.templates.append(template)
      scope.lambdaLevel = nil
    }

    // Only an enable_if attribute right after the name is recognized, as the LLVM demangler does.
    let enableIfPrefix = "Ua9enable_ifI"
    var enableIf: (args: [NodeID], constraint: NodeID?)?
    if cursor.hasPrefix(enableIfPrefix) {
      cursor.advance(enableIfPrefix.utf8.count - 1)
      enableIf = try parseTemplateArgs()
    }

    let function = try parseBareFunctionType(
      hasReturnType: tree.hasReturnType(name),
      hasExplicitObjectParameter: hasExplicitObjectParameter)

    var constraint: NodeID?
    if cursor.peek() == "Q" {
      constraint = try parseConstraintExpression()
    }

    if template != nil {
      scope.templates.removeLast()
      scope.lambdaLevel = enclosingLambdaLevel
    }

    return try typedEncoding(
      name: name, function: function, inLocalName: inLocalName, enableIf: enableIf,
      constraint: constraint)
  }

  /// The function's type moves into a method's qualifiers, which the name parsed with it, so that they print after the
  /// parameters.
  @inline(never)
  private mutating func typedEncoding(
    name: NodeID, function: NodeID, inLocalName: Bool,
    enableIf: (args: [NodeID], constraint: NodeID?)?, constraint: NodeID?
  ) throws(DemangleError) -> NodeID {
    var name = name
    var function = try tree.simplify(function, depth: 0)

    if inLocalName, case .function(let returnType, let parameters, _) = tree[function] {
      tree[function] = .function(
        returnType: returnType, parameters: parameters, isLocalNameScope: true)
    }

    if case .methodWithQualifiers(let method, let qualifiers, let ref) = tree[name] {
      tree[name] = .methodWithQualifiers(method: function, qualifiers: qualifiers, ref: ref)
      (name, function) = (method, name)
    }
    if case .qualified(let scope, let local, true) = tree[name] {
      if case .defaultArg(let index, let methodID) = tree[local] {
        if case .methodWithQualifiers(let method, let qualifiers, let ref) = tree[methodID] {
          tree[local] = .defaultArg(index: index, arg: method)
          tree[methodID] = .methodWithQualifiers(
            method: function, qualifiers: qualifiers, ref: ref)
          function = methodID
        }
      } else if case .methodWithQualifiers(let method, let qualifiers, let ref) = tree[local] {
        tree[name] = .qualified(scope: scope, name: method, isLocal: true)
        tree[local] = .methodWithQualifiers(method: function, qualifiers: qualifiers, ref: ref)
        function = local
      }
    }

    var constraint = constraint
    if constraint == nil, case .constraint(let constrained, let requires) = tree[name] {
      name = constrained
      constraint = requires
    }

    var typed = try tree.add(.typed(name: name, type: function))
    if let enableIf, !enableIf.args.isEmpty {
      typed = try tree.add(.enableIf(type: typed, args: enableIf.args))
      typed = try constrained(typed, by: enableIf.constraint)
    }
    return try constrained(typed, by: constraint)
  }

  mutating func parseABITags(of name: NodeID) throws(DemangleError) -> NodeID {
    var name = name
    while cursor.skip("B") {
      let tag = try parseSourceName()
      name = try tree.add(.tagged(name: name, tag: tag))
    }
    return name
  }

  mutating func parseName() throws(DemangleError) -> (
    name: NodeID, hasExplicitObjectParameter: Bool
  ) {
    try descend()
    defer { ascend() }
    guard let c = cursor.peek() else {
      throw failure("expected name")
    }
    switch c {
    case "N":
      return try parseNestedName()
    case "Z":
      return try parseLocalName()
    case "U":
      // an unnamed type's name, which is no cast
      let (name, _) = try parseUnqualifiedName(in: nil)
      return (name, false)
    case "S":
      return (try parseStdOrSubstitutedName(), false)
    default:
      let (name, isCast) = try parseUnqualifiedName(in: nil)
      return (try completeUnscopedName(name, isCast: isCast, isCandidate: true), false)
    }
  }

  @inline(never)
  private mutating func parseStdOrSubstitutedName() throws(DemangleError) -> NodeID {
    if cursor.remaining < 2 {
      throw failure("expected substitution index", at: cursor.position + 1)
    }
    if cursor.peek(ahead: 1) == "t" {
      cursor.advance(2)
      let (name, isCast) = try parseUnqualifiedName(in: nil)
      let std = try tree.add(.name("std"))
      let qualified = try tree.add(.qualified(scope: std, name: name, isLocal: false))
      return try completeUnscopedName(qualified, isCast: isCast, isCandidate: true)
    }
    let substituted = try parseSubstitution(forPrefix: false)
    if case .module = tree[substituted] {
      let (name, isCast) = try parseUnqualifiedName(in: substituted)
      return try completeUnscopedName(name, isCast: isCast, isCandidate: true)
    }
    // An unscoped template name is a substitution candidate unless it came from a substitution.
    return try completeUnscopedName(substituted, isCast: false, isCandidate: false)
  }

  private mutating func completeUnscopedName(_ name: NodeID, isCast: Bool, isCandidate: Bool)
    throws(DemangleError) -> NodeID
  {
    guard cursor.peek() == "I" else {
      if isCast {
        try checkCastTemplateParamsBound(in: name)
      }
      return name
    }
    if isCandidate {
      substitutions.append(name)
    }
    let (args, constraint) = try parseTemplateArgs()
    let template = try tree.add(.template(name: name, args: args))
    if isCast {
      try bindCastTemplateParams(in: name, to: template)
      for arg in args {
        try checkCastTemplateParamsBound(in: arg)
      }
    }
    return try constrained(template, by: constraint)
  }

  mutating func parseNestedName() throws(DemangleError) -> (
    name: NodeID, hasExplicitObjectParameter: Bool
  ) {
    cursor.expect("N")

    var qualifiers: NodeID?
    var ref: RefQualifier?
    let hasExplicitObjectParameter = cursor.skip("H")
    if !hasExplicitObjectParameter {
      qualifiers = try parseCVQualifiers()
      ref = parseRefQualifier()
    }

    var name = try parsePrefix()

    if qualifiers != nil || ref != nil {
      name = try tree.add(.methodWithQualifiers(method: name, qualifiers: qualifiers, ref: ref))
    }
    try cursor.require("E", else: "expected E after nested name")
    return (name, hasExplicitObjectParameter)
  }

  /// The components of a nested name, each qualifying the ones before it.
  mutating func parsePrefix() throws(DemangleError) -> NodeID {
    var prefix: NodeID?
    var last: NodeID?
    var module: NodeID?
    var cast: NodeID?
    while true {
      guard let c = cursor.peek() else {
        throw failure("expected prefix")
      }
      var next: NodeID?

      if isDigit(c) || isLower(c) || c == "U" || c == "L" || c == "F" || c == "W"
        || (c == "D" && cursor.peek(ahead: 1) == "C")
      {
        let (name, isCast) = try parseUnqualifiedName(in: module)
        next = name
        module = nil
        if isCast {
          if cast != nil {
            throw failure("cast in scope of cast")
          }
          cast = tree.castInside(name)
        }
      } else {
        switch c {
        case "C":
          next = try parseConstructor(of: last)
        case "D":
          if cursor.peek(ahead: 1) == "T" || cursor.peek(ahead: 1) == "t" {
            next = try parseType(inCast: false)
          } else {
            next = try parseDestructor(of: last)
          }
        case "S":
          let substituted = try parseSubstitution(forPrefix: true)
          if case .module = tree[substituted] {
            module = substituted
          } else {
            next = substituted
          }
        case "I":
          guard let name = prefix else {
            throw failure("unexpected template arguments")
          }
          let (args, constraint) = try parseTemplateArgs()
          let template = try tree.add(.template(name: name, args: args))
          if let c = cast {
            try bindCastTemplateParams(in: c, to: template)
            for arg in args {
              try checkCastTemplateParamsBound(in: arg)
            }
            cast = nil
          }
          prefix = nil
          next = try constrained(template, by: constraint)
        case "T":
          next = try parseTemplateParam()
        case "E":
          guard let prefix else {
            throw failure("expected prefix")
          }
          if let c = cast, case .cast(let to) = tree[c] {
            if case .template = tree[to] {
              try bindCastTemplateParams(in: c, to: to)
            } else {
              try checkCastTemplateParamsBound(in: c)
            }
          }
          return prefix
        case "M":
          guard prefix != nil else {
            throw failure("unexpected lambda initializer")
          }
          // A lambda's initializer scope is not recorded: the variable reads as a type scope.
          cursor.advance()
          continue
        case "J":
          // clang can emit J for template arguments without the I, seen in large C++ programs.
          guard let name = prefix else {
            throw failure("unexpected template arguments")
          }
          var args: [NodeID] = []
          while cursor.peek() != "E" {
            args.append(try parseTemplateArg(previous: []))
          }
          cursor.advance()
          let template = try tree.add(.template(name: name, args: args))
          if let c = cast {
            try bindCastTemplateParams(in: c, to: template)
            for arg in args {
              try checkCastTemplateParamsBound(in: arg)
            }
            cast = nil
          }
          prefix = nil
          next = template
        default:
          throw failure("unrecognized letter in prefix")
        }
      }

      guard let next else {
        continue
      }

      last = next
      if let scope = prefix {
        prefix = try tree.add(.qualified(scope: scope, name: next, isLocal: false))
      } else {
        prefix = next
      }

      if c != "S" && cursor.peek() != "E", let prefix {
        substitutions.append(prefix)
      }
    }
  }

  @inline(never)
  private mutating func parseConstructor(of last: NodeID?) throws(DemangleError) -> NodeID {
    cursor.advance()
    let isInheriting = cursor.skip("I")
    guard let kind = cursor.peek() else {
      throw failure("expected constructor type")
    }
    guard let last else {
      throw failure("constructor before name is seen")
    }
    switch kind {
    case "1", "2", "3", "4", "5":
      break
    default:
      throw failure("unknown constructor type")
    }
    cursor.advance()
    var base: NodeID?
    if isInheriting {
      base = try parseType(inCast: false)
    }
    let constructor = try tree.add(.constructor(name: tree.unqualifiedName(of: last), base: base))
    return try parseABITags(of: constructor)
  }

  @inline(never)
  private mutating func parseDestructor(of last: NodeID?) throws(DemangleError) -> NodeID {
    guard let kind = cursor.peek(ahead: 1) else {
      throw failure("expected destructor type")
    }
    guard let last else {
      throw failure("destructor before name is seen")
    }
    switch kind {
    case "0", "1", "2", "4", "5":
      break
    default:
      throw failure("unknown destructor type")
    }
    cursor.advance(2)
    let destructor = try tree.add(.destructor(tree.unqualifiedName(of: last)))
    return try parseABITags(of: destructor)
  }

  mutating func parseUnqualifiedName(in module: NodeID?) throws(DemangleError) -> (
    NodeID, isCast: Bool
  ) {
    let module = try parseModuleName(parent: module)

    if cursor.isAtEnd {
      throw failure("expected unqualified name")
    }

    let isFriend = cursor.skip("F")
    if isFriend && cursor.isAtEnd {
      throw failure("expected unqualified name")
    }

    var name: NodeID
    var isCast = false
    let c = cursor.peek()
    if isDigit(c) {
      name = try parseSourceName()
    } else if isLower(c) {
      (name, _) = try parseOperatorName(inExpression: false)
      if case .cast = tree[name] {
        isCast = true
      }
      if case .operator("operator\"\" ") = tree[name] {
        let suffix = try parseSourceName()
        name = try tree.add(.unary(op: name, operand: suffix, isSuffix: false, isSizeofType: false))
      }
    } else if c == "D" && cursor.peek(ahead: 1) == "C" {
      cursor.advance(2)
      var bindings: [NodeID] = []
      repeat {
        bindings.append(try parseSourceName())
      } while !cursor.skip("E")
      name = try tree.add(.structuredBindings(bindings))
    } else {
      switch c {
      case "C", "D":
        throw failure("constructor/destructor not in nested name")
      case "L":
        cursor.advance()
        name = try parseSourceName()
        try cursor.skipDiscriminator()
      case "U":
        name = try parseUnnamedName()
      default:
        throw failure("expected unqualified name")
      }
    }

    if let module {
      name = try tree.add(.moduleEntity(module: module, name: name))
    }

    if cursor.peek() == "B" {
      name = try parseABITags(of: name)
    }

    if isFriend {
      name = try tree.add(.friend(name))
    }

    return (name, isCast)
  }

  @inline(never)
  private mutating func parseUnnamedName() throws(DemangleError) -> NodeID {
    if cursor.remaining < 2 {
      throw failure("expected closure or unnamed type", at: cursor.position + 1)
    }
    switch cursor.peek(ahead: 1) {
    case "b":
      cursor.advance(2)
      _ = try cursor.parseCompactNumber()
      return try tree.add(.name("'block-literal'"))
    case "e":
      return try parseUnnamedEnum()
    case "l":
      return try parseClosureTypeName()
    case "t":
      return try parseUnnamedType()
    default:
      throw failure("expected closure or unnamed type", at: cursor.position + 1)
    }
  }

  mutating func parseSourceName() throws(DemangleError) -> NodeID {
    try tree.add(.name(parseIdentifier()))
  }

  private mutating func parseIdentifier() throws(DemangleError) -> String {
    let length = try cursor.parseNumber()
    if length <= 0 {
      throw failure("expected positive number")
    }
    if cursor.remaining < length {
      throw failure("not enough characters for identifier")
    }
    var identifier = cursor.text(count: length)
    if cursor.hasPrefix("_GLOBAL_") && length > 10, let c = cursor.peek(ahead: 8),
      c == "." || c == "_" || c == "$", cursor.peek(ahead: 9) == "N"
    {
      identifier = "(anonymous namespace)"
    }
    cursor.advance(length)
    return identifier
  }

  mutating func parseModuleName(parent: NodeID?) throws(DemangleError) -> NodeID? {
    var module = parent
    while cursor.skip("W") {
      let isPartition = cursor.skip("P")
      let name = try parseSourceName()
      let m = try tree.add(.module(parent: module, name: name, isPartition: isPartition))
      module = m
      substitutions.append(m)
    }
    return module
  }

  /// An operator and its count of operands.
  mutating func parseOperatorName(inExpression: Bool) throws(DemangleError) -> (
    op: NodeID, arity: Int
  ) {
    if cursor.remaining < 2 {
      throw failure("missing operator code")
    }
    let start = cursor.position
    let code = cursor.text(count: 2)
    let digit = cursor.peek(ahead: 1)
    cursor.advance(2)
    if code.first == "v", let digit, isDigit(digit) {
      let name = try parseIdentifier()
      return (try tree.add(.operator(name)), Int(digit.value - 48))
    } else if code == "cv" {
      if !inExpression {
        scope.templates.append(nil)
      }
      let type = try parseType(inCast: !inExpression)
      if !inExpression {
        scope.templates.removeLast()
      }
      return (try tree.add(.cast(to: type)), 1)
    } else if let op = operators[code] {
      return (try tree.add(.operator(op.spelling)), op.arity)
    } else {
      throw failure("unrecognized operator code", at: start)
    }
  }

  mutating func parseLocalName() throws(DemangleError) -> (
    name: NodeID, hasExplicitObjectParameter: Bool
  ) {
    cursor.expect("Z")
    let function = try parseEncoding(inLocalName: true)
    try cursor.require("E", else: "expected E after local name")
    if cursor.skip("s") {
      let literal = try tree.add(.name("string literal"))
      try cursor.skipDiscriminator()
      return (try tree.add(.qualified(scope: function, name: literal, isLocal: true)), false)
    }
    var defaultArgIndex: Int?
    if cursor.skip("d") {
      defaultArgIndex = try cursor.parseCompactNumber()
    }
    var (name, hasExplicitObjectParameter) = try parseName()
    try cursor.skipDiscriminator()
    if let defaultArgIndex {
      name = try tree.add(.defaultArg(index: defaultArgIndex, arg: name))
    }
    let local = try tree.add(.qualified(scope: function, name: name, isLocal: true))
    return (local, hasExplicitObjectParameter)
  }

  @inline(never)
  private mutating func parseJavaResource() throws(DemangleError) -> NodeID {
    let start = cursor.position
    var length = try cursor.parseNumber()
    if length <= 1 {
      throw failure("java resource length less than 1", at: start)
    }
    try cursor.require("_", else: "expected _ after number")
    length -= 1
    if cursor.remaining < length {
      throw failure("not enough characters for java resource length")
    }
    let escaped = Array(cursor.bytes(count: length))
    cursor.advance(length)
    var resource: [UInt8] = []
    var i = 0
    while i < escaped.count {
      if escaped[i] != UInt8(ascii: "$") {
        resource.append(escaped[i])
      } else {
        if escaped.count <= i + 1 {
          throw failure("java resource escape at end of string", at: cursor.position - 1)
        }
        i += 1
        switch Unicode.Scalar(escaped[i]) {
        case "S":
          resource.append(UInt8(ascii: "/"))
        case "_":
          resource.append(UInt8(ascii: "."))
        case "$":
          resource.append(UInt8(ascii: "$"))
        default:
          throw failure(
            "unrecognized java resource escape", at: cursor.position - (length - i - 1))
        }
      }
      i += 1
    }
    let name = try tree.add(.name(String(decoding: resource, as: UTF8.self)))
    return try tree.add(.special(prefix: "java resource ", name))
  }

  @inline(never)
  private mutating func parseSpecialName() throws(DemangleError) -> NodeID {
    if cursor.skip("T") {
      guard let c = cursor.peek() else {
        throw failure("expected special name code")
      }
      cursor.advance()
      switch c {
      case "V":
        return try tree.add(.special(prefix: "vtable for ", parseType(inCast: false)))
      case "T":
        return try tree.add(.special(prefix: "VTT for ", parseType(inCast: false)))
      case "I":
        return try tree.add(.special(prefix: "typeinfo for ", parseType(inCast: false)))
      case "S":
        return try tree.add(.special(prefix: "typeinfo name for ", parseType(inCast: false)))
      case "A":
        return try tree.add(
          .special(prefix: "template parameter object for ", try parseTemplateArg(previous: [])))
      case "h":
        try skipCallOffset(after: "h")
        return try tree.add(.special(prefix: "non-virtual thunk to ", parseEncoding()))
      case "v":
        try skipCallOffset(after: "v")
        return try tree.add(.special(prefix: "virtual thunk to ", parseEncoding()))
      case "c":
        try skipCallOffset()
        try skipCallOffset()
        return try tree.add(.special(prefix: "covariant return thunk to ", parseEncoding()))
      case "C":
        let derived = try parseType(inCast: false)
        let start = cursor.position
        let offset = try cursor.parseNumber()
        if offset < 0 {
          throw failure("expected positive offset", at: start)
        }
        try cursor.require("_", else: "expected _ after number")
        let base = try parseType(inCast: false)
        return try tree.add(.constructionVTable(base: base, derived: derived))
      case "F":
        return try tree.add(.special(prefix: "typeinfo fn for ", parseType(inCast: false)))
      case "J":
        return try tree.add(.special(prefix: "java Class for ", parseType(inCast: false)))
      case "H":
        return try tree.add(.special(prefix: "TLS init function for ", parseName().name))
      case "W":
        return try tree.add(.special(prefix: "TLS wrapper function for ", parseName().name))
      default:
        throw failure("unrecognized special T name code")
      }
    }

    cursor.expect("G")
    guard let c = cursor.peek() else {
      throw failure("expected special name code")
    }
    cursor.advance()
    switch c {
    case "V":
      return try tree.add(.special(prefix: "guard variable for ", parseName().name))
    case "R":
      let name = try parseName().name
      _ = try cursor.parseSequenceID(endMayBeMissing: true)
      return try tree.add(.special(prefix: "reference temporary for ", name))
    case "A":
      return try tree.add(.special(prefix: "hidden alias for ", parseEncoding()))
    case "T":
      guard let c = cursor.peek() else {
        throw failure("expected special GT name code")
      }
      cursor.advance()
      let encoding = try parseEncoding()
      // Every letter but n is a kind of transactional clone; all print the same.
      let prefix = c == "n" ? "non-transaction clone for " : "transaction clone for "
      return try tree.add(.special(prefix: prefix, encoding))
    case "r":
      return try parseJavaResource()
    case "I":
      guard let module = try parseModuleName(parent: nil) else {
        throw failure("expected module after GI")
      }
      return try tree.add(.special(prefix: "initializer for module ", module))
    default:
      throw failure("unrecognized special G name code")
    }
  }

  /// A thunk's call offset, which is not printed.
  private mutating func skipCallOffset() throws(DemangleError) {
    guard let code = cursor.peek() else {
      throw failure("missing call offset")
    }
    cursor.advance()
    try skipCallOffset(after: code)
  }

  /// The rest of a call offset whose first byte, `code`, has been read.
  private mutating func skipCallOffset(after code: Unicode.Scalar) throws(DemangleError) {
    switch code {
    case "h":
      _ = try cursor.parseNumber()
    case "v":
      _ = try cursor.parseNumber()
      try cursor.require("_", else: "expected _ after number")
      _ = try cursor.parseNumber()
    default:
      throw failure("unrecognized call offset code", at: cursor.position - 1)
    }
    try cursor.require("_", else: "expected _ after call offset")
  }

  /// A clone's suffix: `.` and a lowercase word, then any `.` and digits.
  private mutating func parseCloneSuffix(of a: NodeID) throws(DemangleError) -> NodeID {
    func isSuffixByte(_ c: Unicode.Scalar?) -> Bool {
      isLower(c) || isDigit(c) || c == "_"
    }
    var i = 2
    while isSuffixByte(cursor.peek(ahead: i)) {
      i += 1
    }
    while cursor.remaining > i + 1 && cursor.peek(ahead: i) == "."
      && isDigit(cursor.peek(ahead: i + 1))
    {
      i += 2
      while isDigit(cursor.peek(ahead: i)) {
        i += 1
      }
    }
    let suffix = cursor.text(count: i)
    cursor.advance(i)
    return try tree.add(.clone(base: a, suffix: suffix))
  }

  mutating func constrained(_ a: NodeID, by constraint: NodeID?) throws(DemangleError) -> NodeID {
    guard let constraint else {
      return a
    }
    return try tree.add(.constraint(name: a, requires: constraint))
  }
}

// lookup: read by the operator's code
private let operators: [String: (spelling: String, arity: Int)] = [
  "aN": ("&=", 2),
  "aS": ("=", 2),
  "aa": ("&&", 2),
  "ad": ("&", 1),
  "an": ("&", 2),
  "at": ("alignof ", 1),
  "aw": ("co_await ", 1),
  "az": ("alignof ", 1),
  "cc": ("const_cast", 2),
  "cl": ("()", 2),
  // cp is not in the ABI; clang emits it for a parenthesized call that would otherwise use ADL. The trailing space
  // tells the printer.
  "cp": ("() ", 2),
  "cm": (",", 2),
  "co": ("~", 1),
  "dV": ("/=", 2),
  "dX": ("[...]=", 3),
  "da": ("delete[] ", 1),
  "dc": ("dynamic_cast", 2),
  "de": ("*", 1),
  "di": ("=", 2),
  "dl": ("delete ", 1),
  "ds": (".*", 2),
  "dt": (".", 2),
  "dv": ("/", 2),
  "dx": ("]=", 2),
  "eO": ("^=", 2),
  "eo": ("^", 2),
  "eq": ("==", 2),
  "fl": ("...", 2),
  "fr": ("...", 2),
  "fL": ("...", 3),
  "fR": ("...", 3),
  "ge": (">=", 2),
  "gs": ("::", 1),
  "gt": (">", 2),
  "ix": ("[]", 2),
  "lS": ("<<=", 2),
  "le": ("<=", 2),
  "li": ("operator\"\" ", 1),
  "ls": ("<<", 2),
  "lt": ("<", 2),
  "mI": ("-=", 2),
  "mL": ("*=", 2),
  "mi": ("-", 2),
  "ml": ("*", 2),
  "mm": ("--", 1),
  "na": ("new[]", 3),
  "ne": ("!=", 2),
  "ng": ("-", 1),
  "nt": ("!", 1),
  "nw": ("new", 3),
  "nx": ("noexcept", 1),
  "oR": ("|=", 2),
  "oo": ("||", 2),
  "or": ("|", 2),
  "pL": ("+=", 2),
  "pl": ("+", 2),
  "pm": ("->*", 2),
  "pp": ("++", 1),
  "ps": ("+", 1),
  "pt": ("->", 2),
  "qu": ("?", 3),
  "rM": ("%=", 2),
  "rS": (">>=", 2),
  "rc": ("reinterpret_cast", 2),
  "rm": ("%", 2),
  "rs": (">>", 2),
  "sP": ("sizeof...", 1),
  "sZ": ("sizeof...", 1),
  "sc": ("static_cast", 2),
  "ss": ("<=>", 2),
  "st": ("sizeof ", 1),
  "sz": ("sizeof ", 1),
  "te": ("typeid ", 1),
  "ti": ("typeid ", 1),
  "tr": ("throw", 0),
  "tw": ("throw ", 1),
]

extension Tree {
  /// The template whose parameters a function's encoding refers to, if its name is one.
  func template(naming name: NodeID) -> NodeID? {
    switch self[name] {
    case .template:
      return name
    case .qualified(_, let unqualified, let isLocal):
      if isLocal {
        return template(naming: unqualified)
      }
      if case .constructor = self[unqualified] {
        return template(naming: unqualified)
      }
    case .methodWithQualifiers(let method, _, _):
      return template(naming: method)
    case .constructor(_, let base):
      if let base {
        return template(naming: base)
      }
    case .constraint(let constrained, _):
      return template(naming: constrained)
    default:
      break
    }
    return nil
  }

  /// The last component of a name, which a constructor or destructor in its scope is named for.
  func unqualifiedName(of name: NodeID) -> NodeID {
    var name = name
    while true {
      switch self[name] {
      case .template(let inner, _), .qualified(_, let inner, _), .tagged(let inner, _):
        name = inner
      default:
        return name
      }
    }
  }

  /// The cast operator inside the name parseUnqualifiedName answered as a cast.
  /// The cast under what `parseUnqualifiedName` wraps around it, outermost first: friend, ABI tags, module.
  func castInside(_ name: NodeID) -> NodeID {
    var name = name
    if case .friend(let inner) = self[name] {
      name = inner
    }
    while case .tagged(let inner, _) = self[name] {
      name = inner
    }
    if case .moduleEntity(_, let inner) = self[name] {
      name = inner
    }
    guard case .cast = self[name] else {
      preconditionFailure("parseUnqualifiedName answered a cast that is no cast")
    }
    return name
  }

  func hasReturnType(_ a: NodeID) -> Bool {
    switch self[a] {
    case .qualified(_, let name, let isLocal):
      return isLocal ? hasReturnType(name) : false
    case .template(let name, _):
      return !isConstructorDestructorOrConversion(name)
    case .typeWithQualifiers(let base, _):
      return hasReturnType(base)
    case .methodWithQualifiers(let method, _, _):
      return hasReturnType(method)
    case .constraint(let name, _):
      return hasReturnType(name)
    default:
      return false
    }
  }

  func isConstructorDestructorOrConversion(_ a: NodeID) -> Bool {
    switch self[a] {
    case .qualified(_, let name, _):
      return isConstructorDestructorOrConversion(name)
    case .constructor, .destructor, .cast:
      return true
    default:
      return false
    }
  }
}

extension Tree {
  fileprivate mutating func std(_ name: String) throws(DemangleError) -> NodeID {
    let std = try add(.name("std"))
    let name = try add(.name(name))
    return try add(.qualified(scope: std, name: name, isLocal: false))
  }

  /// `std::name<char>`, with `std::char_traits<char>` and `std::allocator<char>` after `char` when asked.
  fileprivate mutating func stdOfChar(
    _ name: String, withTraits: Bool = false, withAllocator: Bool = false
  ) throws(DemangleError) -> NodeID {
    let template = try std(name)
    var args = [try add(.builtin("char"))]
    if withTraits {
      args.append(try stdOfChar("char_traits"))
    }
    if withAllocator {
      args.append(try stdOfChar("allocator"))
    }
    return try add(.template(name: template, args: args))
  }
}

// lookup: read by the substitution's letter
private func makeStandardSubstitutions(in tree: inout Tree) throws(DemangleError)
  -> [Unicode.Scalar: NodeID]
{
  try [
    "t": tree.add(.name("std")),
    "a": tree.std("allocator"),
    "b": tree.std("basic_string"),
    "s": tree.std("string"),
    "i": tree.std("istream"),
    "o": tree.std("ostream"),
    "d": tree.std("iostream"),
  ]
}

/// The long forms c++filt prints for a constructor's or destructor's prefix.
// lookup: read by the substitution's letter
private func makeVerboseSubstitutions(in tree: inout Tree) throws(DemangleError)
  -> [Unicode.Scalar: NodeID]
{
  try [
    "t": tree.add(.name("std")),
    "a": tree.std("allocator"),
    "b": tree.std("basic_string"),
    "s": tree.stdOfChar("basic_string", withTraits: true, withAllocator: true),
    "i": tree.stdOfChar("basic_istream", withTraits: true),
    "o": tree.stdOfChar("basic_ostream", withTraits: true),
    "d": tree.stdOfChar("basic_iostream", withTraits: true),
  ]
}
