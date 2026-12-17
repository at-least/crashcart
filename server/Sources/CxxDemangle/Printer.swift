// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

extension Tree {
  func description(of root: NodeID) throws(DemangleError) -> String {
    var printer = Printer(tree: self)
    try printer.print(root)
    // print checks the bound before each node, so the last node's bytes may pass it
    guard printer.output.count <= maxOutputBytes else {
      throw .printsTooLong
    }
    return String(decoding: printer.output, as: UTF8.self)
  }
}

/// The most a demangling prints: the longest name the recorded answers hold is far below it.
let maxOutputBytes = 1 << 16

/// A type is printed inside out: its declarator parts (`*`, `&`, a function's parameters, an array's dimension) wait on
/// `inner` until the part they wrap has printed, and the innermost prints them.
private struct Printer {
  let tree: Tree

  private var isInLambdaTemplateArgs = false

  private(set) var output: [UInt8] = []

  /// The last byte written, which decides a space before `<`, `(` or `>`.
  private var last: UInt8?

  private var inner: [NodeID] = []

  private var printing: [NodeID] = []

  private var depth = 0

  init(tree: Tree) {
    self.tree = tree
  }

  private mutating func write(_ s: String) {
    if let b = s.utf8.last {
      last = b
    }
    output.append(contentsOf: s.utf8)
  }

  private mutating func write(bytes: [UInt8]) {
    if let b = bytes.last {
      last = b
    }
    output.append(contentsOf: bytes)
  }

  /// Writes text that leaves `last` as it was, as the tools' printers write numbers and placeholders.
  private mutating func writeLeavingLast(_ s: String) {
    output.append(contentsOf: s.utf8)
  }

  /// A node is printed up to twice on the stack: inside itself it prints differently (_Z6outer2IsEPFilES1_).
  mutating func print(_ a: NodeID) throws(DemangleError) {
    // a substitution prints its node again wherever it stands, so a short name can print twice as long a step
    guard output.count <= maxOutputBytes else {
      throw .printsTooLong
    }
    var c = 0
    for v in printing where v == a {
      c += 1
      if c > 1 {
        return
      }
    }
    printing.append(a)
    try printWithoutCheck(a)
    printing.removeLast()
  }

  private mutating func printWithoutCheck(_ a: NodeID) throws(DemangleError) {
    depth += 1
    defer { depth -= 1 }
    if depth > maxDepth {
      throw .tooDeep
    }
    try printNode(a)
  }

  private mutating func printList(_ args: [NodeID], skippingEmpty: Bool = false)
    throws(DemangleError)
  {
    var first = true
    for a in args {
      if skippingEmpty && tree.printsNothing(a) {
        continue
      }
      if !first {
        write(", ")
      }
      try print(a)
      first = false
    }
  }

  private mutating func printAllInner() throws(DemangleError) {
    while let a = inner.popLast() {
      try printInner(a)
    }
  }

  /// Prints the waiting declarator parts but a method's qualifiers, which are returned to print after the parameters.
  private mutating func printInnerButMethodQualifiers() throws(DemangleError) -> [NodeID] {
    var methods: [NodeID] = []
    while let a = inner.popLast() {
      if case .methodWithQualifiers = tree[a] {
        methods.append(a)
      } else {
        try printInner(a)
      }
    }
    return methods
  }

  private mutating func printOneInner() throws(DemangleError) {
    guard let a = inner.popLast() else {
      preconditionFailure("printOneInner called with no inner types")
    }
    try printInner(a)
  }

  /// Prints `a` around `base`: `a`'s own part waits on `inner` until `base` has printed.
  private mutating func printWrapping(_ a: NodeID, _ base: NodeID) throws(DemangleError) {
    inner.append(a)
    try print(base)
    if !inner.isEmpty {
      try printInner(a)
      inner.removeLast()
    }
  }

  private mutating func parenthesize(_ value: NodeID) throws(DemangleError) {
    let paren: Bool
    switch tree[value] {
    case .name, .initializerList, .this, .functionParam:
      paren = false
    case .qualified(_, _, let isLocal):
      paren = isLocal
    default:
      paren = true
    }
    if paren {
      write("(")
    }
    try print(value)
    if paren {
      write(")")
    }
  }

  private mutating func printOperatorSpelling(_ op: NodeID) throws(DemangleError) {
    if case .operator(let name) = tree[op] {
      write(name)
    } else {
      try print(op)
    }
  }

  private func operatorName(_ op: NodeID) -> String? {
    guard case .operator(let name) = tree[op] else {
      return nil
    }
    return name
  }

  /// The declarator part of `a` alone, printed once what it wraps has printed.
  private mutating func printInner(_ a: NodeID) throws(DemangleError) {
    switch tree[a] {
    case .typed(let name, _):
      try print(name)
    case .typeWithQualifiers(_, let qualifiers):
      write(" ")
      try print(qualifiers)
    case .methodWithQualifiers(_, let qualifiers, let ref):
      if let qualifiers {
        write(" ")
        try print(qualifiers)
      }
      if let ref {
        write(" ")
        write(ref.spelling)
      }
    case .pointer:
      write("*")
    case .reference:
      write("&")
    case .rvalueReference:
      write("&&")
    case .complex:
      write(" _Complex")
    case .imaginary:
      write(" _Imaginary")
    case .suffixed(_, let suffix):
      write(" ")
      write(suffix)
    case .vendorQualified(let qualifier, _):
      write(" ")
      try print(qualifier)
    case .array(let dimension, _):
      try printDimension(dimension)
    case .function(_, let parameters, _):
      try printParameters(parameters)
    case .pointerToMember(let classType, _):
      if last != UInt8(ascii: "(") {
        write(" ")
      }
      try print(classType)
      write("::*")
    case .vector(let dimension, _):
      write(" __vector(")
      try print(dimension)
      write(")")
    case .nonTypeTemplateParam(let name, _), .constrainedTypeTemplateParam(let name, _):
      try print(name)
    case .templateParamPack(let param):
      write("...")
      if case .nonTypeTemplateParam(let name, _) = tree[param] {
        try print(name)
      }
    default:
      try print(a)
    }
  }

  private mutating func printDimension(_ dimension: NodeID?) throws(DemangleError) {
    var space = " "
    while let last = inner.last {
      var element = last
      if case .typeWithQualifiers(let base, _) = tree[element] {
        element = base
      }
      if case .array = tree[element] {
        if element == last {
          space = ""
        }
        try printOneInner()
      } else {
        write(" ")
        write("(")
        try printAllInner()
        write(")")
      }
    }
    write(space)
    write("[")
    if let dimension {
      try print(dimension)
    }
    write("]")
  }

  private mutating func printParameters(_ parameters: [NodeID]) throws(DemangleError) {
    var paren = false
    var space = false
    for a in inner.reversed() {
      switch tree[a] {
      case .pointer, .reference, .rvalueReference:
        paren = true
      case .typeWithQualifiers, .complex, .imaginary, .pointerToMember:
        space = true
        paren = true
      default:
        break
      }
      if paren {
        break
      }
    }

    if paren {
      if !space && last != UInt8(ascii: "(") && last != UInt8(ascii: "*") {
        space = true
      }
      if space && last != UInt8(ascii: " ") {
        write(" ")
      }
      write("(")
    }

    let save = try printInnerButMethodQualifiers()

    if paren {
      write(")")
    }

    write("(")
    try printList(parameters, skippingEmpty: true)
    write(")")

    inner = save
    try printAllInner()
  }

  private mutating func printClosureSignature(
    templateArgs: [NodeID], templateArgsConstraint: NodeID?, parameters: [NodeID],
    callConstraint: NodeID?
  ) throws(DemangleError) {
    if !templateArgs.isEmpty {
      write("<")
      try printList(templateArgs)
      write(">")
    }
    if let templateArgsConstraint {
      write(" requires ")
      try print(templateArgsConstraint)
      write(" ")
    }
    write("(")
    try printList(parameters)
    write(")")
    if let callConstraint {
      write(" requires ")
      try print(callConstraint)
    }
  }

  private func isDesignatedInitializer(_ x: NodeID) -> Bool {
    switch tree[x] {
    case .binary(let op, let left, _):
      guard let name = operatorName(op) else {
        return false
      }
      if name == "]=" {
        return true
      }
      if name != "=" {
        return false
      }
      if case .literal = tree[left] {
        return false
      }
      return true
    case .trinary(let op, _, _, _):
      return operatorName(op) == "[...]="
    default:
      return false
    }
  }

  private mutating func printNode(_ id: NodeID) throws(DemangleError) {
    switch tree[id] {
    case .name(let text):
      write(text)

    case .typed(let name, let type):
      let holdInner = inner
      defer { inner = holdInner }
      inner = [id]
      try print(type)
      if !inner.isEmpty {
        write(" ")
        try print(name)
      }

    case .qualified(let scope, let name, _):
      try print(scope)
      write("::")
      try print(name)

    case .template(let name, let args):
      let holdInner = inner
      defer { inner = holdInner }
      inner = []
      try print(name)

      // A space keeps operator< from running into the <.
      if last == UInt8(ascii: "<") {
        write(" ")
      }

      write("<")
      try printList(args, skippingEmpty: true)
      if last == UInt8(ascii: ">") {
        // Avoid syntactic ambiguity in old versions of C++.
        write(" ")
      }
      write(">")

    case .templateParam(let index, let template):
      guard let template else {
        preconditionFailure("a template parameter is printed with no template")
      }
      let args = tree.templateArgs(of: template)
      guard index < args.count else {
        preconditionFailure("a template parameter's index is past its template's arguments")
      }
      try print(args[index])

    case .lambdaAuto(let index):
      // The standard demangler numbers them from 1.
      writeLeavingLast("auto:\(index + 1)")

    case .templateParamQualifiedArg(_, let arg):
      // The parameter is left out, as the LLVM demangler prints it.
      try print(arg)

    case .qualifiers(let qualifiers):
      var first = true
      for q in qualifiers {
        if !first {
          write(" ")
        }
        try printWithoutCheck(q)
        first = false
      }

    case .qualifier(let name, let exprs):
      write(name)
      if !exprs.isEmpty {
        write("(")
        var first = true
        for e in exprs {
          if case .expressionList(let list) = tree[e], list.isEmpty {
            continue
          }
          if !first {
            write(", ")
          }
          try print(e)
          first = false
        }
        write(")")
      }

    case .typeWithQualifiers(let base, let qualifiers):
      inner.append(id)
      try print(base)
      if !inner.isEmpty {
        write(" ")
        try print(qualifiers)
        // A throw qualified by a throw may have printed the qualifier already.
        if !inner.isEmpty {
          inner.removeLast()
        }
      }

    case .methodWithQualifiers(let method, let qualifiers, let ref):
      inner.append(id)
      try print(method)
      if !inner.isEmpty {
        if let qualifiers {
          write(" ")
          try print(qualifiers)
        }
        if let ref {
          write(" ")
          write(ref.spelling)
        }
        // A nested throw may have printed these qualifiers already.
        if !inner.isEmpty {
          inner.removeLast()
        }
      }

    case .builtin(let name):
      write(name)

    case .pointer(let base), .reference(let base), .rvalueReference(let base),
      .complex(let base), .imaginary(let base), .suffixed(let base, _):
      try printWrapping(id, base)

    case .transformed(let name, let base):
      write(name)
      write("(")
      try print(base)
      write(")")

    case .vendorQualified(_, let base), .pointerToMember(_, let base), .vector(_, let base):
      inner.append(id)
      try print(base)
      if !inner.isEmpty {
        try printOneInner()
      }

    case .array(let dimension, let element):
      inner.append(id)
      try print(element)
      if !inner.isEmpty {
        inner.removeLast()
        try printDimension(dimension)
      }

    case .function(let returnType, let parameters, let isLocalNameScope):
      if !isLocalNameScope, let returnType {
        inner.append(id)
        try print(returnType)
        if inner.isEmpty {
          return
        }
        inner.removeLast()
        write(" ")
      }
      try printParameters(parameters)

    case .this:
      write("this")

    case .functionParam(let number):
      writeLeavingLast("{parm#\(number)}")

    case .fixedPoint(let base, let isAccum, let isSaturating):
      if isSaturating {
        write("_Sat ")
      }
      // The standard demangler skips printing "int".
      if !tree.isBuiltin(base, named: "int") {
        try print(base)
        write(" ")
      }
      write(isAccum ? "_Accum" : "_Fract")

    case .binaryFloat(let bits, let isExtended):
      writeLeavingLast("_Float\(bits)" + (isExtended ? "x" : ""))

    case .bitInt(let size, let isSigned):
      if !isSigned {
        write("unsigned ")
      }
      write("_BitInt")
      write("(")
      try print(size)
      write(")")

    case .elaborated(let keyword, let type):
      write(keyword)
      write(" ")
      try printWithoutCheck(type)

    case .decltype(let expr):
      write("decltype ")
      write("(")
      try print(expr)
      write(")")

    case .operator(let name):
      write("operator")
      if let c = name.utf8.first, c >= UInt8(ascii: "a"), c <= UInt8(ascii: "z") {
        write(" ")
      }
      var n = name
      if n.hasSuffix(" ") {
        n.removeLast()
      }
      write(n)

    case .constructor(let name, _):
      try print(name)

    case .destructor(let name):
      write("~")
      try print(name)

    case .globalConstructors(let isConstructor, let key):
      write("global ")
      write(isConstructor ? "constructors" : "destructors")
      write(" keyed to ")
      try print(key)

    case .tagged(let name, let tag):
      try print(name)
      write("[abi:")
      try print(tag)
      write("]")

    case .packExpansion(let base, let pack):
      if pack == nil {
        try parenthesize(base)
        write("...")
      } else {
        try print(base)
      }

    case .argumentPack(let args):
      for (i, a) in args.enumerated() {
        if i > 0 {
          write(", ")
        }
        try print(a)
      }

    case .sizeofPack(let pack):
      guard case .argumentPack(let args) = tree[pack] else {
        preconditionFailure("sizeof... of a node that is no argument pack")
      }
      write("\(args.count)")

    case .sizeofArgs(let args):
      var c = 0
      for a in args {
        switch tree[a] {
        case .argumentPack(let pack):
          c += pack.count
        case .expressionList(let exprs):
          c += exprs.count
        default:
          c += 1
        }
      }
      write("\(c)")

    case .templateParamName(let prefix, let index):
      write(prefix)
      write("\(index)")

    case .typeTemplateParam(let name):
      write("typename")
      try printAllInner()
      if !isInLambdaTemplateArgs {
        write(" ")
        try print(name)
      }

    case .nonTypeTemplateParam(let name, let type):
      inner.append(id)
      try print(type)
      if !inner.isEmpty {
        if !isInLambdaTemplateArgs {
          write(" ")
          try print(name)
        }
        inner.removeLast()
      }

    case .templateTemplateParam(let name, let parameters, let constraint):
      let isInLambdaTemplateArgs = self.isInLambdaTemplateArgs
      self.isInLambdaTemplateArgs = true
      let inner = self.inner
      self.inner = []

      write("template<")
      try printList(parameters)
      write("> ")
      write("class")

      self.isInLambdaTemplateArgs = isInLambdaTemplateArgs
      self.inner = inner

      try printAllInner()

      if !self.isInLambdaTemplateArgs {
        write(" ")
        try print(name)
      }

      if let constraint {
        write(" requires ")
        try print(constraint)
      }

    case .constrainedTypeTemplateParam(let name, let constraint):
      inner.append(id)
      try print(constraint)
      if !inner.isEmpty {
        write(" ")
        try print(name)
        inner.removeLast()
      }

    case .templateParamPack(let param):
      let holdInner = inner
      defer { inner = holdInner }

      inner = [id]
      var nonTypeName: NodeID?
      if case .nonTypeTemplateParam(let name, let type) = tree[param] {
        nonTypeName = name
        try print(type)
      } else {
        try print(param)
      }
      if !inner.isEmpty {
        write("...")
        if let nonTypeName, !isInLambdaTemplateArgs {
          write(" ")
          try print(nonTypeName)
        }
      }

    case .cast(let to):
      write("operator ")
      try print(to)

    case .nullary(let op):
      try printOperatorSpelling(op)

    case .unary(let op, let operand, let isSuffix, let isSizeofType):
      try printUnary(op: op, operand: operand, isSuffix: isSuffix, isSizeofType: isSizeofType)

    case .binary(let op, let left, let right):
      try printBinary(id, op: op, left: left, right: right)

    case .trinary(_, let first, let second, let third):
      if isDesignatedInitializer(id) {
        write("[")
        try print(first)
        write(" ... ")
        try print(second)
        write("]")
        if isDesignatedInitializer(third) {
          try print(third)
        } else {
          write("=")
          try parenthesize(third)
        }
        return
      }

      try parenthesize(first)
      write("?")
      try parenthesize(second)
      write(" : ")
      try parenthesize(third)

    case .fold(let isLeft, let op, let first, let second):
      write("(")
      if let second {
        try parenthesize(first)
        try printOperatorSpelling(op)
        write("...")
        try printOperatorSpelling(op)
        try parenthesize(second)
      } else if isLeft {
        write("...")
        try printOperatorSpelling(op)
        try parenthesize(first)
      } else {
        try parenthesize(first)
        try printOperatorSpelling(op)
        write("...")
      }
      write(")")

    case .subobject(let type, let expr, let offset):
      try print(expr)
      write(".<")
      try print(type)
      write(" at offset \(offset)>")

    case .pointerToMemberCast(let type, let expr):
      write("(")
      try print(type)
      write(")(")
      try print(expr)
      write(")")

    case .new(let placement, let type, let initializer):
      write("new ")
      if let placement {
        try parenthesize(placement)
        write(" ")
      }
      try print(type)
      if let initializer {
        try parenthesize(initializer)
      }

    case .literal(let type, let value, let isNegative):
      try printLiteral(type: type, value: value, isNegative: isNegative)

    case .stringLiteral(let type):
      write("\"<")
      // Deliberately not through print, so without its cycle check.
      try printWithoutCheck(type)
      write(">\"")

    case .lambda(let closure):
      write("[]")
      if case .closure(
        let templateArgs, let templateArgsConstraint, let parameters, _, let callConstraint) =
        tree[closure]
      {
        try printClosureSignature(
          templateArgs: templateArgs, templateArgsConstraint: templateArgsConstraint,
          parameters: parameters, callConstraint: callConstraint)
      }
      write("{...}")

    case .expressionList(let exprs):
      try printList(exprs)

    case .initializerList(let type, let exprs):
      if let type, case .array(_, let element) = tree[type], case .builtin("char") = tree[element],
        printAsString(exprs)
      {
        return
      }
      if let type {
        try print(type)
      }
      write("{")
      try print(exprs)
      write("}")

    case .defaultArg(let index, let arg):
      writeLeavingLast("{default arg#\(index + 1)}::")
      try print(arg)

    case .closure(
      let templateArgs, let templateArgsConstraint, let parameters, let number, let callConstraint):
      write("{lambda")
      try printClosureSignature(
        templateArgs: templateArgs, templateArgsConstraint: templateArgsConstraint,
        parameters: parameters, callConstraint: callConstraint)
      write("#\(number + 1)}")

    case .structuredBindings(let bindings):
      write("[")
      try printList(bindings)
      write("]")

    case .unnamedType(let number):
      write("{unnamed type#\(number + 1)}")

    case .unnamedEnum(let underlying, let name):
      write("{enum:")
      try print(underlying)
      write("{")
      try print(name)
      write("}}")

    case .clone(let base, let suffix):
      try print(base)
      write(" [clone \(suffix)]")

    case .special(let prefix, let value):
      write(prefix)
      try print(value)

    case .constructionVTable(let base, let derived):
      write("construction vtable for ")
      try print(base)
      write("-in-")
      try print(derived)

    case .enableIf(let type, let args):
      try print(type)
      write(" [enable_if:")
      try printList(args)
      write("]")

    case .module(let parent, let name, let isPartition):
      if let parent {
        try print(parent)
      }
      if isPartition {
        write(":")
      } else if parent != nil {
        write(".")
      }
      try print(name)

    case .moduleEntity(let module, let name):
      try print(name)
      write("@")
      try print(module)

    case .friend(let name):
      try print(name)
      write("[friend]")

    case .constraint(let name, let requires):
      try print(name)
      write(" requires ")
      try print(requires)

    case .requires(let parameters, let requirements):
      write("requires")
      if !parameters.isEmpty {
        write(" ")
        write("(")
        try printList(parameters)
        write(")")
      }
      write(" ")
      write("{")
      for requirement in requirements {
        try print(requirement)
      }
      write(" ")
      write("}")

    case .expressionRequirement(let expr, let isNoexcept, let typeRequirement):
      write(" ")
      if isNoexcept || typeRequirement != nil {
        write("{")
      }
      try print(expr)
      if isNoexcept || typeRequirement != nil {
        write("}")
      }
      if isNoexcept {
        write(" noexcept")
      }
      if let typeRequirement {
        write(" -> ")
        try print(typeRequirement)
      }
      write(";")

    case .typeRequirement(let type):
      write(" typename ")
      try print(type)
      write(";")

    case .nestedRequirement(let constraint):
      write(" requires ")
      try print(constraint)
      write(";")

    case .explicitObjectParameter(let base):
      write("this ")
      try print(base)
    }
  }

  private mutating func printUnary(
    op opID: NodeID, operand: NodeID, isSuffix: Bool, isSizeofType: Bool
  ) throws(DemangleError) {
    let op = operatorName(opID)
    var operand = operand

    if op == "&", case .typed(let name, let type) = tree[operand], case .function = tree[type] {
      operand = name
    }

    if isSuffix {
      try parenthesize(operand)
    }

    if let op {
      write(op)
    } else if case .cast(let to) = tree[opID] {
      write("(")
      try print(to)
      write(")")
    } else {
      try print(opID)
    }

    if !isSuffix {
      let alwaysParens = isSizeofType || op == "__alignof__" || op == "noexcept"
      if op == "::" {
        try print(operand)
      } else if alwaysParens {
        write("(")
        try print(operand)
        write(")")
      } else {
        try parenthesize(operand)
      }
    }
  }

  private mutating func printBinary(_ id: NodeID, op opID: NodeID, left: NodeID, right: NodeID)
    throws(DemangleError)
  {
    let op = operatorName(opID)

    if let op, op.contains("cast") {
      write(op)
      write("<")
      try print(left)
      write(">")
      write("(")
      try print(right)
      write(")")
      return
    }

    if let op, isDesignatedInitializer(id) {
      if op == "=" {
        write(".")
      } else {
        write("[")
      }
      try print(left)
      if op == "]=" {
        write("]")
      }
      if isDesignatedInitializer(right) {
        try print(right)
      } else {
        write("=")
        try parenthesize(right)
      }
      return
    }

    // Parenthesized so that its > does not end the template arguments.
    let needsOuterParen = op == ">" || op == ">>"
    if needsOuterParen {
      write("(")
    }

    var left = left
    var skipParens = false

    if let op, op.hasPrefix("()"), case .typed(let name, let type) = tree[left] {
      if case .function(let returnType, _, _) = tree[type] {
        if returnType == nil {
          left = name
        } else if op != "() " {
          skipParens = true
        }
      } else {
        left = name
      }
    }

    if skipParens {
      try print(left)
    } else {
      try parenthesize(left)
    }

    if op == "[]" {
      write("[")
      try print(right)
      write("]")
      return
    }

    if let op {
      if !op.hasPrefix("()") {
        write(op)
      }
    } else {
      try print(opID)
    }

    try parenthesize(right)

    if needsOuterParen {
      write(")")
    }
  }

  private mutating func printLiteral(type: NodeID, value: String, isNegative: Bool)
    throws(DemangleError)
  {
    var isFloat = false
    if case .builtin(let name) = tree[type] {
      if let suffix = integerLiteralSuffixes[name] {
        if isNegative {
          write("-")
        }
        write(value)
        write(suffix)
        return
      } else if name == "bool" && !isNegative {
        switch value {
        case "0":
          write("false")
          return
        case "1":
          write("true")
          return
        default:
          break
        }
      } else if name == "decltype(nullptr)" && (value == "" || value == "0") {
        try print(type)
        return
      } else {
        isFloat = floatingPointTypes.contains(name)
      }
    }

    write("(")
    try print(type)
    write(")")

    if isFloat {
      write("[")
    }
    if isNegative {
      write("-")
    }
    write(value)
    if isFloat {
      write("]")
    }
  }

  /// Prints a char array's initializer as a string literal; false, printing nothing, when an element is no char.
  private mutating func printAsString(_ exprs: NodeID) -> Bool {
    guard case .expressionList(let elements) = tree[exprs] else {
      return false
    }
    let hex = Array("0123456789ABCDEF".utf8)
    var quoted: [UInt8] = [UInt8(ascii: "\"")]
    var inNumericEscape = false
    for e in elements {
      guard case .literal(_, let value, false) = tree[e] else {
        return false
      }
      guard let value = Int(value), (0...255).contains(value) else {
        return false
      }

      // A numeric escape just written must not be extended by the next character.
      if inNumericEscape {
        if (value >= 0x30 && value <= 0x39) || (value >= 0x61 && value <= 0x66)
          || (value >= 0x41 && value <= 0x46)
        {
          quoted.append(contentsOf: "\"\"".utf8)
        }
      }
      inNumericEscape = false

      switch value {
      case 0x07:
        quoted.append(contentsOf: "\\a".utf8)
      case 0x08:
        quoted.append(contentsOf: "\\b".utf8)
      case 0x0C:
        quoted.append(contentsOf: "\\f".utf8)
      case 0x0A:
        quoted.append(contentsOf: "\\n".utf8)
      case 0x0D:
        quoted.append(contentsOf: "\\r".utf8)
      case 0x09:
        quoted.append(contentsOf: "\\t".utf8)
      case 0x0B:
        quoted.append(contentsOf: "\\v".utf8)
      case 0x22:
        quoted.append(contentsOf: "\\\"".utf8)
      case 0x5C:
        quoted.append(contentsOf: "\\\\".utf8)
      default:
        if value < 32 || value == 127 {
          quoted.append(UInt8(ascii: "\\"))
          if value > 7 {
            quoted.append(UInt8(ascii: "x"))
          }
          if value >= 16 {
            quoted.append(hex[value >> 4])
          }
          quoted.append(hex[value & 0xf])
          inNumericEscape = true
        } else {
          quoted.append(UInt8(value))
        }
      }
    }
    quoted.append(UInt8(ascii: "\""))
    write(bytes: quoted)
    return true
  }
}

// lookup: read by the literal's type name
private let integerLiteralSuffixes: [String: String] = [
  "int": "",
  "unsigned int": "u",
  "long": "l",
  "unsigned long": "ul",
  "long long": "ll",
  "unsigned long long": "ull",
]

// lookup: membership only
private let floatingPointTypes: Set<String> = [
  "double", "long double", "float", "__float128", "half",
]
