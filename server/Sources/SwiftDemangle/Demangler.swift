// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).
// Guards from getsentry/symbolic: Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

/// A mangling is postfix: each operator reads its operands from the stack the operators before it left, so the parser
/// is the cursor over the name, that stack, and the nodes earlier operators made reusable by substitution.
struct Demangler {
  var cursor: Cursor
  /// A name written "_T0", which spells function labels in its tuple elements.
  let isOldMangling: Bool
  var genericNesting = 0
  var stack: [Node] = []
  var substitutions: [Node] = []
  var words: [[UInt8]] = []

  init(_ mangledName: String) throws(Failure) {
    let prefixLength = manglingPrefixLength(mangledName)
    if prefixLength == 0 {
      throw .malformed("no Swift mangling prefix")
    }
    cursor = Cursor(Array(mangledName.utf8))
    _ = cursor.take(prefixLength)
    isOldMangling = mangledName.utf8.starts(with: "_T".utf8)
    stack.reserveCapacity(16)
    substitutions.reserveCapacity(16)
  }

  /// The tree of the whole name: a global node over what the operators left on the stack.
  mutating func parseSymbol() throws(Failure) -> Node {
    while let character = cursor.peek() {
      // A NUL where an operator is expected ends the name: programs look up types by NUL-terminated name with an
      // excessive length.
      if character == "\0" {
        break
      }
      push(try parseOperator())
    }
    let suffix = popIfPresent(.suffix)

    // A partial apply forwarder holds the attributes and nodes that follow it, so the levels are built from the
    // innermost out.
    var levels: [[Node]] = [[]]
    while let attribute = popIfPresent(where: \.isFunctionAttribute) {
      levels[levels.count - 1].append(attribute)
      if attribute.kind == .partialApplyForwarder || attribute.kind == .partialApplyObjCForwarder {
        levels.append([])
      }
    }
    for node in stack {
      levels[levels.count - 1].append(node.kind == .type ? try node.firstChild() : node)
    }
    var inner = levels.removeLast()
    while var level = levels.popLast() {
      var forwarder = level.removeLast()
      for child in inner {
        try forwarder.append(child)
      }
      inner = level + [forwarder]
    }
    var global = Node(.global)
    for child in inner {
      try global.append(child)
    }
    if let suffix {
      try global.append(suffix)
    }
    if !global.hasChildren {
      throw .malformed("the name holds no entity")
    }
    return global
  }

  mutating func push(_ node: Node) {
    stack.append(node)
  }

  mutating func pop() throws(Failure) -> Node {
    try required(stack.popLast(), "a node on the stack")
  }

  mutating func popIfPresent() -> Node? {
    stack.popLast()
  }

  mutating func pop(_ kind: Kind) throws(Failure) -> Node {
    try required(popIfPresent(kind), "a \(kind) on the stack")
  }

  mutating func popIfPresent(_ kind: Kind) -> Node? {
    popIfPresent { $0 == kind }
  }

  mutating func pop(where isWanted: (Kind) -> Bool) throws(Failure) -> Node {
    try required(popIfPresent(where: isWanted), "a node of the kind wanted on the stack")
  }

  mutating func popIfPresent(where isWanted: (Kind) -> Bool) -> Node? {
    guard let last = stack.last, isWanted(last.kind) else {
      return nil
    }
    return stack.popLast()
  }

  /// Pops the type node a production wraps and returns the node inside it.
  mutating func popTypeContent() throws(Failure) -> Node {
    let type = try pop(.type)
    guard type.children.count == 1 else {
      throw .malformed("a type holds \(type.children.count) nodes")
    }
    return try type.firstChild()
  }

  mutating func makeReusable(_ node: Node) -> Node {
    substitutions.append(node)
    return node
  }

  mutating func parseOperator() throws(Failure) -> Node {
    while true {
      switch cursor.next() {
      case "\u{FF}":
        continue
      case let character? where character.value >= 0x01 && character.value <= 0x0C:
        throw .malformed("a symbolic reference, which needs the binary it points into")
      case "A":
        return try parseSubstitution()
      case "B":
        return try parseBuiltinType()
      case "C":
        return try parseNominalType(.class)
      case "D":
        return try parseTypeMangling()
      case "E":
        return try parseExtension()
      case "F":
        return try parsePlainFunction()
      case "G":
        return try parseBoundGenericType()
      case "H":
        return try parseConformance()
      case "I":
        return try parseImplFunctionType()
      case "K":
        return Node(.throwsAnnotation)
      case "L":
        return try parseLocalName()
      case "M":
        return try parseMetadata()
      case "N":
        return try Node(.typeMetadata, children: [pop(.type)])
      case "O":
        return try parseNominalType(.enum)
      case "P":
        return try parseNominalType(.protocol)
      case "Q":
        return try parseArchetype()
      case "R":
        return try parseGenericRequirement()
      case "S":
        return try parseStandardSubstitution()
      case "T":
        return try parseThunkOrSpecialization()
      case "V":
        return try parseNominalType(.structure)
      case "W":
        return try parseWitness()
      case "X":
        return try parseSpecialType()
      case "Y":
        return try parseTypeAnnotation()
      case "Z":
        return try Node(.static, children: [pop(where: \.isEntity)])
      case "a":
        return try parseNominalType(.typeAlias)
      case "c":
        return try popFunctionType(.functionType)
      case "d":
        return Node(.variadicMarker)
      case "f":
        return try parseFunctionEntity()
      case "g":
        return try parseRetroactiveConformance()
      case "h":
        return try .type(Node(.shared, children: [popTypeContent()]))
      case "i":
        return try parseSubscript()
      case "l":
        return try parseGenericSignature(hasParameterCounts: false)
      case "m":
        return try .type(Node(.metatype, children: [pop(.type)]))
      case "n":
        return try .type(Node(.owned, children: [popTypeContent()]))
      case "o":
        return try parseOperatorName()
      case "p":
        return try .type(parseProtocolList())
      case "q":
        return try .type(parseGenericParameter())
      case "r":
        return try parseGenericSignature(hasParameterCounts: true)
      case "s":
        return Node(.module, text: stdlibName)
      case "t":
        return try popTuple()
      case "u":
        return try parseGenericType()
      case "v":
        return try parseVariable()
      case "w":
        return try parseValueWitness()
      case "x":
        return try .type(.genericParameter(depth: 0, index: 0))
      case "y":
        return Node(.emptyList)
      case "z":
        return try .type(Node(.inOut, children: [popTypeContent()]))
      case "_":
        return Node(.firstElementMarker)
      case ".":
        try cursor.stepBack()
        return Node(.suffix, text: String(decoding: cursor.takeRest(), as: UTF8.self))
      case "$":
        return try parseIntegerType()
      default:
        try cursor.stepBack()
        return try parseIdentifier()
      }
    }
  }

  /// A number node from an index, or nil where the mangling holds none.
  mutating func parseNumberIfPresent() -> Node? {
    cursor.readIndex().map { Node(.number, index: UInt64($0)) }
  }

  mutating func parseNumber() throws(Failure) -> Node {
    try required(parseNumberIfPresent(), "a number")
  }

  /// Substitutions are written as letters: a lower-case one pushes its node and goes on, an upper-case one ends the
  /// operator, and a decimal before a letter repeats it.
  mutating func parseSubstitution() throws(Failure) -> Node {
    var repeatCount: Int?
    while true {
      guard let character = cursor.next(), character != "\0" else {
        throw .malformed("a substitution runs to the end")
      }
      if isLowerLetter(character) {
        let node = try repeated(
          substitutionAt: Int(character.value - UInt32(UInt8(ascii: "a"))), count: repeatCount)
        push(node)
        repeatCount = nil
        continue
      }
      if isUpperLetter(character) {
        return try repeated(
          substitutionAt: Int(character.value - UInt32(UInt8(ascii: "A"))), count: repeatCount)
      }
      if character == "_" {
        // A substitution index past 26, not a repeat count.
        let index = (repeatCount ?? -1) + 27
        guard index < substitutions.count else {
          throw .malformed("substitution \(index) of \(substitutions.count)")
        }
        return substitutions[index]
      }
      try cursor.stepBack()
      repeatCount = try required(cursor.readNatural(), "a substitution's repeat count")
    }
  }

  /// The substitution, pushed one time less than `count` so that returning it makes `count`.
  mutating func repeated(substitutionAt index: Int, count: Int?) throws(Failure) -> Node {
    guard index < substitutions.count else {
      throw .malformed("substitution \(index) of \(substitutions.count)")
    }
    let count = count ?? 1
    if count > maxRepeatCount {
      throw .malformed("a substitution repeated \(count) times")
    }
    let node = substitutions[index]
    for _ in 1..<max(count, 1) {
      push(node)
    }
    return node
  }

  mutating func parseStandardSubstitution() throws(Failure) -> Node {
    switch cursor.next() {
    case "o":
      return Node(.module, text: manglingModuleObjC)
    case "C":
      return Node(.module, text: manglingModuleClangImporter)
    case "g":
      let wrapped = try Node(.typeList, children: [pop(.type)])
      let optional = try Node(
        .boundGenericEnum, children: [standardType(.enum, "Optional"), wrapped])
      return makeReusable(try .type(optional))
    default:
      try cursor.stepBack()
      let count = cursor.readNatural() ?? 0
      if count > maxRepeatCount {
        throw .malformed("a standard type repeated \(count) times")
      }
      let isConcurrency = cursor.skip("c")
      let letter = cursor.next()
      guard
        let standard = (isConcurrency ? standardConcurrencyTypes : standardTypes).first(where: {
          $0.mangling == letter
        })
      else {
        throw .malformed("no standard type \(String(describing: letter))")
      }
      let node = try standardType(standard.kind, standard.name)
      for _ in 1..<max(count, 1) {
        push(node)
      }
      return node
    }
  }

  func standardType(_ kind: Kind, _ name: String) throws(Failure) -> Node {
    try .type(
      Node(kind, children: [Node(.module, text: stdlibName), Node(.identifier, text: name)]))
  }

  /// An identifier is a decimal length and its bytes, or, after "0", words: a letter reuses an earlier word (an
  /// upper-case one ending the run), and "00" spells the bytes in Punycode.
  mutating func parseIdentifier() throws(Failure) -> Node {
    var hasWordSubstitutions = false
    var isPunycoded = false
    guard isDigit(cursor.peek()) else {
      throw .malformed("an identifier does not start with a length")
    }
    if cursor.skip("0") {
      if cursor.skip("0") {
        isPunycoded = true
      } else {
        hasWordSubstitutions = true
      }
    }
    var identifier: [UInt8] = []
    while true {
      while hasWordSubstitutions, let character = cursor.peek(), isLetter(character) {
        cursor.next()
        let wordIndex: Int
        if isLowerLetter(character) {
          wordIndex = Int(character.value - UInt32(UInt8(ascii: "a")))
        } else {
          wordIndex = Int(character.value - UInt32(UInt8(ascii: "A")))
          hasWordSubstitutions = false
        }
        guard wordIndex < words.count else {
          throw .malformed("word \(wordIndex) of \(words.count)")
        }
        identifier += words[wordIndex]
      }
      if cursor.skip("0") {
        break
      }
      guard let length = cursor.readNatural(), length > 0 else {
        throw .malformed("an identifier's length")
      }
      if isPunycoded {
        _ = cursor.skip("_")
      }
      let bytes = try required(cursor.take(length), "an identifier's \(length) bytes")
      if isPunycoded {
        identifier += try decodePunycodeUTF8(bytes)
      } else {
        identifier += bytes
        recordWords(of: bytes)
      }
      if !hasWordSubstitutions {
        break
      }
    }
    if identifier.isEmpty {
      throw .malformed("an empty identifier")
    }
    return makeReusable(Node(.identifier, text: String(decoding: identifier, as: UTF8.self)))
  }

  mutating func recordWords(of identifier: ArraySlice<UInt8>) {
    var wordStart: Int?
    for position in identifier.indices.lowerBound...identifier.indices.upperBound {
      let character = position < identifier.endIndex ? Unicode.Scalar(identifier[position]) : nil
      if let start = wordStart,
        isWordEnd(character, after: Unicode.Scalar(identifier[position - 1]))
      {
        if position - start >= 2 && words.count < maxWordCount {
          words.append(Array(identifier[start..<position]))
        }
        wordStart = nil
      }
      if wordStart == nil && isWordStart(character) {
        wordStart = position
      }
    }
  }

  /// An operator's characters are spelled as lower-case letters, each standing for one operator character.
  mutating func parseOperatorName() throws(Failure) -> Node {
    let identifier = try pop(.identifier)
    let operatorCharacters = Array("& @/= >    <*!|+?%-~   ^ .".utf8)
    var name: [UInt8] = []
    for byte in try identifier.requiredText.utf8 {
      if byte >= 0x80 {
        name.append(byte)
        continue
      }
      guard isLowerLetter(Unicode.Scalar(byte)) else {
        throw .malformed("an operator letter \(byte)")
      }
      let operatorCharacter = operatorCharacters[Int(byte - UInt8(ascii: "a"))]
      if operatorCharacter == UInt8(ascii: " ") {
        throw .malformed("no operator character for \(byte)")
      }
      name.append(operatorCharacter)
    }
    let text = String(decoding: name, as: UTF8.self)
    switch cursor.next() {
    case "i":
      return Node(.infixOperator, text: text)
    case "p":
      return Node(.prefixOperator, text: text)
    case "P":
      return Node(.postfixOperator, text: text)
    default:
      throw .malformed("an operator's fixity")
    }
  }

  mutating func parseLocalName() throws(Failure) -> Node {
    if cursor.skip("L") {
      let discriminator = try pop(.identifier)
      return try Node(.privateDeclName, children: [discriminator, pop(where: \.isDeclName)])
    }
    if cursor.skip("l") {
      return try Node(.privateDeclName, children: [pop(.identifier)])
    }
    if let letter = cursor.peek(), ("a"..."j").contains(letter) || ("A"..."J").contains(letter) {
      cursor.next()
      return try Node(
        .relatedEntityDeclName,
        children: [Node(.identifier, text: String(Character(letter))), pop()])
    }
    let discriminator = try parseNumber()
    return try Node(.localDeclName, children: [discriminator, pop(where: \.isDeclName)])
  }

  mutating func popModuleIfPresent() -> Node? {
    if let identifier = popIfPresent(.identifier) {
      return Node(.module, contentsOf: identifier)
    }
    return popIfPresent(.module)
  }

  mutating func popModule() throws(Failure) -> Node {
    try required(popModuleIfPresent(), "a module")
  }

  mutating func popContext() throws(Failure) -> Node {
    if let module = popModuleIfPresent() {
      return module
    }
    if let type = popIfPresent(.type) {
      guard type.children.count == 1, case let context = try type.firstChild(),
        context.kind.isContext
      else {
        throw .malformed("a type that is no context")
      }
      return context
    }
    return try pop(where: \.isContext)
  }

  mutating func popNominalTypeContent() throws(Failure) -> Node {
    let content = try popTypeContent()
    guard content.kind.isAnyGeneric else {
      throw .malformed("a \(content.kind) where a nominal type belongs")
    }
    return content
  }

  mutating func parseTypeMangling() throws(Failure) -> Node {
    var type = popIfPresent(.type)
    var typeMangling = Node(.typeMangling)
    if let labels = try popFunctionParameterLabels(of: &type) {
      try typeMangling.append(labels)
    }
    try typeMangling.append(required(type, "the type of a type mangling"))
    return typeMangling
  }

  mutating func parseTypeAnnotation() throws(Failure) -> Node {
    switch cursor.next() {
    case "a":
      return Node(.asyncAnnotation)
    case "A":
      return Node(.isolatedAnyFunctionType)
    case "b":
      return Node(.concurrentFunctionType)
    case "c":
      return try Node(.globalActorFunctionType, children: [popTypeContent()])
    case "C":
      return Node(.nonIsolatedCallerFunctionType)
    case "i":
      return try .type(Node(.isolated, children: [popTypeContent()]))
    case "j":
      return try parseDifferentiableFunctionType()
    case "k":
      return try .type(Node(.noDerivative, children: [popTypeContent()]))
    case "K":
      return try Node(.typedThrowsAnnotation, children: [popTypeContent()])
    case "t":
      return try .type(Node(.compileTimeLiteral, children: [popTypeContent()]))
    case "g":
      return try .type(Node(.constValue, children: [popTypeContent()]))
    case "T":
      return Node(.sendingResultFunctionType)
    case "u":
      return try .type(Node(.sending, children: [popTypeContent()]))
    default:
      throw .malformed("a type annotation")
    }
  }
}

extension Node {
  static func type(_ content: Node) throws(Failure) -> Node {
    try Node(.type, children: [content])
  }

  static func genericParameter(depth: Int, index: Int) throws(Failure) -> Node {
    try Node(
      .dependentGenericParamType,
      children: [Node(.index, index: UInt64(depth)), Node(.index, index: UInt64(index))])
  }
}
