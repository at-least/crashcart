// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

/// How a declaration's type follows its name.
enum TypeStyle {
  case omitted
  /// "x : Swift.Int"
  case afterColon
  /// "f(Swift.Int) -> ()", or afterColon when the type is not a function's.
  case function
}

extension Printer {
  var closureType: TypeStyle { options.showFunctionArgumentTypes ? .function : .omitted }

  func oneBasedIndex(of node: Node, at position: Int) throws(Failure) -> Int {
    Int(truncatingIfNeeded: try node.child(at: position).requiredIndex) &+ 1
  }

  func shouldPrintContext(_ context: Node) -> Bool {
    guard context.kind == .module else {
      return true
    }
    switch context.text {
    case stdlibName: return options.displayStdlibModule
    case manglingModuleObjC: return options.displayObjCModule
    default: return true
    }
  }

  mutating func printAttachedMacroExpansion(
    _ node: Node, role: String, depth: Int, asPrefixContext: Bool
  ) throws(Failure) -> Node? {
    // A malformed expansion with fewer children would be read past its end.
    try check(node.children.count >= 4, "attached macro expansion has fewer than 4 children")
    let macro = try printed(
      node.childIfPresent(at: 2), options: DemangleOptions(), depth: depth + 1)
    return try printDeclaration(
      node, depth: depth, asPrefixContext: asPrefixContext, style: .omitted,
      suffix: role + " macro @" + macro + " expansion #", number: oneBasedIndex(of: node, at: 3))
  }

  mutating func printAccessor(
    _ accessor: Node, named name: String, depth: Int, asPrefixContext: Bool
  )
    throws(Failure) -> Node?
  {
    let storage = try accessor.firstChild()
    switch storage.kind {
    case .variable:
      return try printDeclaration(
        storage, depth: depth, asPrefixContext: asPrefixContext, style: .afterColon, suffix: name)
    case .subscript:
      return try printDeclaration(
        storage, depth: depth, asPrefixContext: asPrefixContext, style: .afterColon, hasName: false,
        suffix: name, replacingName: "subscript")
    default:
      throw .malformed("an accessor of \(storage.kind), not of a variable or subscript")
    }
  }

  /// Prints a declaration as its context, its name, the `suffix` (with `number` after it when that is not
  /// negative) and its type, and returns the context when it is to be printed after the name by the caller; a
  /// `suffix` of several words prints first, as "closure #1 of", with the context after the name.
  mutating func printDeclaration(
    _ declaration: Node, depth: Int, asPrefixContext: Bool, style: TypeStyle,
    hasName: Bool = true,
    suffix: String? = nil, number: Int? = nil, replacingName replacement: String? = nil
  ) throws(Failure) -> Node? {
    var declaration = declaration
    var style = style
    var genericArguments: Node?
    if declaration.kind == .boundGenericFunction {
      genericArguments = declaration.childIfPresent(at: 1)
      declaration = try declaration.firstChild()
    }

    var isMultiWord = suffix?.contains(" ") ?? false
    let isLocal = hasName ? try declaration.child(at: 1).kind == .localDeclName : false
    if isLocal && options.displayLocalNameContexts {
      isMultiWord = true
    }

    if asPrefixContext && (style != .omitted || isMultiWord) {
      return declaration
    }

    var postfixContext: Node?
    let context = try declaration.child(at: 0)
    if shouldPrintContext(context) {
      if isMultiWord {
        postfixContext = context
      } else {
        let start = output.bytes.count
        postfixContext = try print(context, depth: depth + 1, asPrefixContext: true)
        if output.bytes.count != start {
          output.write(".")
        }
      }
    }

    try printDeclarationName(
      declaration, depth: depth, hasName: hasName, isMultiWord: isMultiWord, suffix: suffix,
      number: number, replacement: replacement)

    if style != .omitted {
      let type = try required(declaration.firstChild(ofKind: .type), "a declaration with no type")
        .childIfPresent(at: 0)
      if style == .function {
        var functionType = try required(type, "a declaration's type with no child")
        while functionType.kind == .dependentGenericType {
          functionType = try functionType.child(at: 1).child(at: 0)
        }
        switch functionType.kind {
        case .functionType, .noEscapeFunctionType, .uncurriedFunctionType, .cFunctionPointer,
          .thinFunctionType:
          break
        default:
          style = .afterColon
        }
      }
      if style == .afterColon {
        if options.displayEntityTypes {
          output.write(" : ")
          try printDeclarationType(
            declaration, type: type, genericArguments: genericArguments, depth: depth)
        }
      } else if declaration.kind != .explicitClosure && declaration.kind != .implicitClosure
        || options.showClosureSignature
      {
        let needsSpace =
          try isMultiWord
          ? true : needsSpaceBefore(required(type, "a declaration's type with no child"))
        if needsSpace {
          output.write(" ")
        }
        try printDeclarationType(
          declaration, type: type, genericArguments: genericArguments, depth: depth)
      }
    }
    if !asPrefixContext, let context = postfixContext,
      !isLocal || options.displayLocalNameContexts
    {
      switch declaration.kind {
      case .defaultArgumentInitializer, .initializer, .propertyWrapperBackingInitializer,
        .propertyWrappedFieldInitAccessor, .propertyWrapperInitFromProjectedValue:
        output.write(" of ")
      default:
        output.write(" in ")
      }
      try print(context, depth: depth + 1)
      postfixContext = nil
    }
    return postfixContext
  }

  private mutating func printDeclarationName(
    _ declaration: Node, depth: Int, hasName: Bool, isMultiWord: Bool, suffix: String?,
    number: Int?,
    replacement: String?
  ) throws(Failure) {
    var suffix = suffix
    if hasName || replacement != nil {
      if let words = suffix, isMultiWord {
        output.write(words)
        if let number, number >= 0 {
          output.write(Int64(number))
        }
        output.write(" of ")
        suffix = nil
      }
      let start = output.bytes.count
      if let replacement {
        output.write(replacement)
      } else {
        let name = try declaration.child(at: 1)
        if name.kind != .privateDeclName {
          try print(name, depth: depth + 1)
        }
        if let privateName = declaration.firstChild(ofKind: .privateDeclName) {
          try print(privateName, depth: depth + 1)
        }
      }
      if output.bytes.count != start && suffix != nil {
        output.write(".")
      }
    }
    if let suffix {
      output.write(suffix)
      if let number, number >= 0 {
        output.write(Int64(number))
      }
    }
  }

  private mutating func printDeclarationType(
    _ declaration: Node, type: Node?, genericArguments: Node?, depth: Int
  ) throws(Failure) {
    let labels = declaration.firstChild(ofKind: .labelList)
    guard labels != nil || genericArguments != nil else {
      try print(type, depth: depth + 1)
      return
    }
    var type = try required(type, "a declaration's type with no child")
    if let genericArguments {
      output.write("<")
      try printChildren(of: genericArguments, depth: depth, separator: ", ")
      output.write(">")
    }
    if type.kind == .dependentGenericType {
      if genericArguments == nil {
        try print(type.childIfPresent(at: 0), depth: depth + 1)
      }
      let dependentType = try type.child(at: 1)
      if try needsSpaceBefore(dependentType) {
        output.write(" ")
      }
      type = try dependentType.firstChild()
    }
    try printFunctionType(type, labels: labels, depth: depth)
  }

  mutating func printUnmangledSuffix(_ node: Node) throws(Failure) {
    if options.displayUnmangledSuffix {
      output.write(" with unmangled suffix ")
      output.write(quoted: try node.requiredText)
    }
  }

  mutating func printModule(_ module: Node) throws(Failure) {
    if options.displayModuleNames {
      output.write(try module.requiredText)
    }
  }

  mutating func printLocalName(_ name: Node, depth: Int) throws(Failure) {
    try print(name.childIfPresent(at: 1), depth: depth + 1)
    if options.displayLocalNameContexts {
      output.write(" #")
      output.write(try name.child(at: 0).requiredIndex &+ 1)
    }
  }

  mutating func printPrivateName(_ name: Node, depth: Int) throws(Failure) {
    let showsDiscriminator = options.showPrivateDiscriminators
    if name.children.count > 1 {
      if showsDiscriminator {
        output.write("(")
      }
      try print(name.childIfPresent(at: 1), depth: depth + 1)
      if showsDiscriminator {
        output.write(" in ")
        output.write(try name.child(at: 0).requiredText)
        output.write(")")
      }
    } else if showsDiscriminator {
      output.write("(in ")
      output.write(try name.child(at: 0).requiredText)
      output.write(")")
    }
  }

  mutating func printRelatedEntityName(_ name: Node, depth: Int) throws(Failure) {
    output.write("related decl '")
    output.write(try name.firstChild().requiredText)
    output.write("' for ")
    try print(name.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printOperator(_ name: Node, fixity: String) throws(Failure) {
    output.write(try name.requiredText)
    output.write(" ")
    output.write(fixity)
  }

  mutating func printExtension(_ node: Node, depth: Int) throws(Failure) {
    try check(
      node.children.count == 2 || node.children.count == 3,
      "an extension of other than 2 or 3 children")
    if options.displayExtensionContexts {
      output.write("(extension in ")
      try print(node.childIfPresent(at: 0), depth: depth + 1, asPrefixContext: true)
      output.write("):")
    }
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    if node.children.count == 3 {
      try print(node.childIfPresent(at: 2), depth: depth + 1)
    }
  }

  mutating func printAnonymousContext(_ node: Node, depth: Int) throws(Failure) {
    guard options.displayExtensionContexts else {
      return
    }
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(".(unknown context at ")
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write(")")
    if node.children.count >= 3, try node.child(at: 2).children.count > 0 {
      try printEnclosed(node.childIfPresent(at: 2), opening: "<", closing: ">", depth: depth)
    }
  }

  /// Prints "module M file F line L column C", as far as the children go.
  mutating func printMacroExpansionLocation(_ location: Node, depth: Int) throws(Failure) {
    let labels = ["module ", " file ", " line ", " column "]
    for (label, child) in zip(labels, location.children) {
      try printEnclosed(child, opening: label, closing: "", depth: depth)
    }
  }

  mutating func printTypeMangling(_ node: Node, depth: Int) throws(Failure) {
    if try node.child(at: 0).kind == .labelList {
      try printFunctionType(node.child(at: 1).firstChild(), labels: node.child(at: 0), depth: depth)
    } else {
      try print(node.childIfPresent(at: 0), depth: depth + 1)
    }
  }
}
