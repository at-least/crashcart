import SwiftParser
import SwiftSyntax

/// The folders an app's build takes the SDKs' sources from.
let kotlinSDKFolder = "sdk/android/src/main/"
let swiftSDKFolder = "sdk/swift/Sources/VigilSDK/"

/// An app on either platform calls the same things by the same names (letter case apart, as each language writes
/// them), so what is written about one SDK is true of the other: the surface is every declaration an app can name in
/// any source file of the SDK, and the severities are info, warn, error and fatal on both.
func sdkSurfaces(_ files: [RepositoryFile]) -> [Finding] {
  let kotlinFiles = files.filter {
    $0.path.hasPrefix(kotlinSDKFolder) && $0.fileExtension == ".kt"
  }
  let swiftFiles = files.filter {
    $0.path.hasPrefix(swiftSDKFolder) && $0.fileExtension == ".swift"
  }
  var findings: [Finding] = []
  if kotlinFiles.count < 2 || swiftFiles.count < 2 {
    findings.append(
      Finding(
        place: "git ls-files",
        message:
          "names \(kotlinFiles.count) Kotlin files under \(kotlinSDKFolder) and \(swiftFiles.count) "
          + "Swift files under \(swiftSDKFolder), want each SDK's sources, so the check of the SDKs' surface "
          + "reads too little: run RunGateChecks from the repository's root"))
  }
  let android = Set(kotlinFiles.flatMap { kotlinSurface($0.text) }).sorted()
  let ios = Set(swiftFiles.flatMap { swiftSurface($0.text) }).sorted()
  if !android.contains("vigil.start") || android != ios {
    let androidOnly = android.filter { !ios.contains($0) }
    let iosOnly = ios.filter { !android.contains($0) }
    findings.append(
      Finding(
        place: "sdk",
        message:
          "Android's SDK alone offers \(androidOnly) and iOS's alone \(iosOnly), of \(android.count) and "
          + "\(ios.count) names, want the same names on both, vigil.start among them: give the other SDK "
          + "each name, or keep it from an app (Kotlin's internal or private; no public in Swift)"))
  }
  let androidSeverities = files.first { $0.path.hasSuffix("/vigil/sdk/Vigil.kt") }.map {
    kotlinSeverities($0.text)
  }
  let swiftVigil = swiftSDKFolder + "Vigil.swift"
  let iosSeverities = files.first { $0.path == swiftVigil }.map { swiftSeverities($0.text) }
  let wanted = ["info", "warn", "error", "fatal"]
  if androidSeverities != wanted || iosSeverities != wanted {
    findings.append(
      Finding(
        place: "sdk",
        message:
          "Android's severities are \(androidSeverities ?? []) (enum class Severity in Vigil.kt) and "
          + "iOS's \(iosSeverities ?? []) (enum Severity in \(swiftVigil)), want \(wanted) on both: write "
          + "the same cases in that order"))
  }
  return findings
}

/// The files that say how many bytes a batch may have, each with the pattern that reads its number: the Android SDK's
/// cap, and VigilWire's, which the Swift SDK caps at and ingest refuses a batch past.
let batchCaps: [(path: String, pattern: String)] = [
  (kotlinSDKFolder + "java/vigil/sdk/LogQueue.kt", #"BATCH_LIMIT_BYTES = (\d+)L shl (\d+)"#),
  ("sdk/swift/Sources/VigilWire/JSON.swift", #"let batchLimitBytes = (\d+) << (\d+)"#),
]

/// The Swift SDK's files whose cap's default is the one an app runs with: its tests give a cap of their own, so none
/// fails when the default is another number.
let swiftCapDefaults = [swiftSDKFolder + "LogQueue.swift", swiftSDKFolder + "Recorder.swift"]

/// An SDK seals no batch past ingest's limit, or every such batch is refused and its lines are lost: that holds only
/// while the two numbers are one. Kotlin cannot import Swift's constant, so no compiler compares them.
func sdkBatchCaps(_ files: [RepositoryFile]) -> [Finding] {
  var findings: [Finding] = []
  var caps: [Int] = []
  for (path, pattern) in batchCaps {
    let text = files.first { $0.path == path }?.text ?? ""
    let number: Regex<(Substring, Substring, Substring)>
    do {
      number = try Regex(pattern)
    } catch {
      preconditionFailure("the pattern of a batch's cap is no regex: \(error)")
    }
    guard let match = text.firstMatch(of: number),
      let factor = Int(match.output.1), let shift = Int(match.output.2)
    else {
      findings.append(
        Finding(
          place: path,
          message:
            "holds no batch cap written as \(pattern), so the SDKs' caps are not compared: correct batchCaps in "
            + "Gate/Sources/GateChecks/SDKSurface.swift if it moved"))
      continue
    }
    caps.append(factor << shift)
  }
  if Set(caps).count > 1 {
    findings.append(
      Finding(
        place: "sdk",
        message:
          "Android's SDK caps a batch at \(caps[0]) bytes (BATCH_LIMIT_BYTES) and the Swift SDK and ingest at "
          + "\(caps[1]) (batchLimitBytes), want one number: a batch between the two is refused and its lines lost"
      ))
  }
  let capDefault = "cap: Int = batchLimitBytes"
  for path in swiftCapDefaults
  where files.first(where: { $0.path == path })?.text.contains(capDefault) != true {
    findings.append(
      Finding(
        place: path,
        message:
          "holds no `\(capDefault)`: cap the queue at VigilWire's number, which ingest refuses a batch past, or "
          + "correct swiftCapDefaults in Gate/Sources/GateChecks/SDKSurface.swift if it moved"
      ))
  }
  return findings
}

// MARK: - Kotlin, read by its declarations' keywords

/// The braces a declaration sits in: the name its members are called by, and whether one without an access modifier
/// is an app's to call.
private struct Scope {
  var name: String
  var isOpen: Bool
  /// An `enum class`'s body, whose entries come first.
  var isEnum = false

  func member(_ name: String) -> String {
    self.name.isEmpty || name.isEmpty ? self.name + name : "\(self.name).\(name)"
  }
}

/// Every declaration of `source` an app can name, by its enclosing types' names and its own, in lower case: public
/// unless it or a declaration around it says otherwise.
func kotlinSurface(_ source: String) -> [String] {
  // a line that declares: its annotations and modifiers, then `object`, which may take no name, or a keyword and the
  // name it declares, with a class's type parameters (one level of brackets inside them), past which its constructor
  // opens
  let declaration =
    #/
    ^[\ \t]*
    ((?:@[\w.:]+(?:\([^)]*\))?[\ \t]+|\w+(?:\(set\))?[\ \t]+)*)
    (?:(object)\b(?:[\ \t]+(\w+))?|(class|interface|fun|val|var|typealias)[\ \t]+(?:<[^>]*>[\ \t]*)?([\w.]+))
    (?:[\ \t]*<(?:[^<>]|<[^<>]*>)*>)?
    /#
  let hidden = #/\b(?:private|internal|protected)\b/#
  let setterAccess = #/\w+\(set\)/#
  let constructorProperty = #/((?:\w+\s+)*)(?:val|var)\s+(\w+)/#
  // an enum class's entry, which its body begins with: a name, then its arguments, its body, or the next entry
  let entry = #/^[\ \t]*(?:@[\w.:]+(?:\([^)]*\))?[\ \t]+)*(\w+)[\ \t]*(?:[(,;{]|$)/#
  let code = kotlinCodeOf(source)
  var names: [String] = []
  var scopes = [Scope(name: "", isOpen: true)]
  // the scope the next brace opens, once a type's declaration is read
  var body: Scope?
  // the type a line declared whose constructor may begin on the next line: `class Operation` then `internal
  // constructor(`
  var headed: Scope?
  // the depth of the enum class's body whose entries are being read
  var entriesAt: Int?
  var parens = 0
  /// The properties of `type`'s constructor, whose parenthesis opens `rest`.
  func readConstructor(of type: Scope, _ rest: Substring) {
    guard type.isOpen, let close = closingParenthesis(rest) else { return }
    for property in rest[..<close].matches(of: constructorProperty)
    where property.output.1.firstMatch(of: hidden) == nil {
      names.append("\(type.name).\(property.output.2.lowercased())")
    }
  }
  for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
    // the type the line before declared, whose header this line may go on with
    let header = headed
    headed = nil
    var declared: Scope?
    // a line that declares a type of its own goes on with none
    if parens == 0, let type = header, line.firstMatch(of: declaration) == nil,
      let open = constructorParenthesis(code[line.startIndex...])
    {
      body = type
      readConstructor(of: type, code[open...])
    } else if parens == 0, let match = line.firstMatch(of: declaration) {
      if entriesAt == scopes.count {
        entriesAt = nil
      }
      let scope = scopes[scopes.count - 1]
      let modifiers = match.output.1.replacing(setterAccess, with: "")
      let keyword = match.output.2 ?? match.output.4 ?? ""
      let name = scope.member((match.output.3 ?? match.output.5 ?? "").lowercased())
      let isPublic = scope.isOpen && modifiers.firstMatch(of: hidden) == nil
      let isType = ["class", "interface", "object"].contains(keyword)
      if isPublic, name != scope.name {
        names.append(name)
      }
      if isType {
        let type = Scope(
          name: name, isOpen: isPublic,
          isEnum: keyword == "class" && modifiers.contains(/\benum\b/))
        body = type
        declared = type
        // a class's properties declared in its constructor, which may go on over the next lines
        if let open = constructorParenthesis(code[match.range.upperBound...]) {
          readConstructor(of: type, code[open...])
        }
      }
    } else if parens == 0, entriesAt == scopes.count {
      if let match = line.firstMatch(of: entry), scopes[scopes.count - 1].isOpen {
        names.append(scopes[scopes.count - 1].member(match.output.1.lowercased()))
      }
      // the entries end at their semicolon
      if line.contains(";") {
        entriesAt = nil
      }
    }
    for character in line {
      switch character {
      case "(": parens += 1
      case ")": parens -= 1
      case "{":
        if let opened = body, parens == 0 {
          scopes.append(opened)
          body = nil
          if opened.isEnum {
            entriesAt = scopes.count
          }
        } else {
          scopes.append(Scope(name: scopes[scopes.count - 1].name, isOpen: false))
        }
      case "}":
        if scopes.count > 1 { scopes.removeLast() }
        if let depth = entriesAt, scopes.count < depth { entriesAt = nil }
      default:
        break
      }
    }
    // a type with no body; one whose supertypes go on to the next line still opens its own, and one whose
    // constructor begins the next line is read there
    let tail = line.last { !$0.isWhitespace }
    if parens == 0, tail != ",", tail != ":" {
      if let type = declared, body != nil {
        headed = type
      }
      body = nil
    }
  }
  return names
}

/// Where the parenthesis of a constructor that begins `text` opens: after a class's name and type parameters, spaced
/// or not, or after its modifiers and `constructor` (`internal constructor(`), which may begin the line after the name.
private func constructorParenthesis(_ text: Substring) -> Substring.Index? {
  let constructor =
    #/^[\ \t]*(?:(?:(?:@[\w.:]+(?:\([^)]*\))?|\w+)[\ \t]+)*constructor[\ \t]*)?\(/#
  guard let match = text.prefixMatch(of: constructor) else { return nil }
  return text.index(before: match.range.upperBound)
}

/// Where the parenthesis that opens `text` closes.
private func closingParenthesis(_ text: Substring) -> Substring.Index? {
  var depth = 0
  for index in text.indices {
    if text[index] == "(" { depth += 1 }
    if text[index] == ")" { depth -= 1 }
    if depth == 0 { return index }
  }
  return nil
}

/// Kotlin's `source` with the text of every comment and literal as spaces, line for line, so a brace or a keyword
/// inside one is not read as code; code inside a string's `${…}` is part of it.
func kotlinCodeOf(_ source: String) -> String {
  let bytes = Array(source.utf8)
  var out = bytes
  var index = 0
  while index < bytes.count {
    guard opensALiteral(bytes, at: index) else {
      index += 1
      continue
    }
    let end = literalEnd(bytes, index)
    for blank in index..<end where out[blank] != UInt8(ascii: "\n") {
      out[blank] = UInt8(ascii: " ")
    }
    index = end
  }
  return String(decoding: out, as: UTF8.self)
}

/// Whether a string literal, a char literal or a comment opens at `index`.
private func opensALiteral(_ bytes: [UInt8], at index: Int) -> Bool {
  bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'")
    || bytes.holds("//", at: index) || bytes.holds("/*", at: index)
}

/// Where the string literal, char literal or comment that opens at `start` ends. A raw string (`\"\"\"`) has no
/// escapes, and a string's `${…}` holds code, whose own literals are read the same way.
private func literalEnd(_ bytes: [UInt8], _ start: Int) -> Int {
  if bytes.holds("//", at: start) {
    return bytes[start...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.count
  }
  if bytes.holds("/*", at: start) {
    var at = start + 2
    while at < bytes.count, !bytes.holds("*/", at: at) { at += 1 }
    return min(at + 2, bytes.count)
  }
  let isRaw = bytes.holds("\"\"\"", at: start)
  let quote = isRaw ? "\"\"\"" : String(UnicodeScalar(bytes[start]))
  var at = start + quote.utf8.count
  while at < bytes.count {
    if bytes.holds(quote, at: at) {
      return at + quote.utf8.count
    }
    if bytes.holds("${", at: at) {
      var depth = 0
      at += 1
      while at < bytes.count {
        if opensALiteral(bytes, at: at) {
          at = literalEnd(bytes, at)
          continue
        }
        switch bytes[at] {
        case UInt8(ascii: "("), UInt8(ascii: "{"): depth += 1
        case UInt8(ascii: ")"), UInt8(ascii: "}"): depth -= 1
        default: break
        }
        if depth == 0 { break }
        at += 1
      }
    } else if !isRaw, bytes[at] == UInt8(ascii: "\\") {
      at += 1
    }
    at += 1
  }
  return bytes.count
}

/// The cases of the Kotlin SDK's `enum class Severity`, in lower case.
func kotlinSeverities(_ source: String) -> [String] {
  let severity = #/(?s)\n\s+(?:public\s+)?enum class Severity\([^)]*\) \{\n(.*?)\n\s*\}/#
  guard let match = source.firstMatch(of: severity) else { return [] }
  return match.output.1.split(separator: "\n").map { line in
    line.drop { $0.isWhitespace }.prefix { $0 != "(" }.lowercased()
  }
}

// MARK: - Swift, read as Swift

/// Every declaration of `source` an app can name, by its enclosing types' names and its own, in lower case: one that
/// says `public` or `open`, or sits in a public extension or protocol, and a public enum's cases with the labels of
/// their values, as Kotlin's enum entries and a sealed type's classes with their properties are.
func swiftSurface(_ source: String) -> [String] {
  let surface = SwiftSurface(viewMode: .sourceAccurate)
  surface.walk(Parser.parse(source: source))
  return surface.names
}

private final class SwiftSurface: SyntaxVisitor {
  var names: [String] = []
  /// The enclosing types' names, whether a member that says no access is public there, and whether the type is a
  /// public enum, whose cases are.
  var scopes: [(name: String, membersArePublic: Bool, casesArePublic: Bool)] = []

  func isPublic(_ modifiers: DeclModifierListSyntax) -> Bool {
    // `private(set) public var` is public; its setter's access is no access of its own
    let access = modifiers.filter { $0.detail == nil }.map(\.name.text)
    return access.contains { ["public", "open"].contains($0) }
      || (!access.contains { ["private", "fileprivate", "internal"].contains($0) }
        && scopes.last?.membersArePublic == true)
  }

  func qualified(_ name: String) -> String {
    (scopes.map(\.name) + [name.lowercased()]).joined(separator: ".")
  }

  func enter(
    _ name: String, _ modifiers: DeclModifierListSyntax, membersArePublic: Bool,
    isEnum: Bool = false
  ) {
    let isPublic = isPublic(modifiers)
    if isPublic { names.append(qualified(name)) }
    scopes.append((name.lowercased(), membersArePublic && isPublic, isEnum && isPublic))
  }

  override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
    enter(node.name.text, node.modifiers, membersArePublic: false, isEnum: true)
    return .visitChildren
  }

  override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
    guard scopes.last?.casesArePublic == true else { return .skipChildren }
    for element in node.elements {
      let name = qualified(element.name.text)
      names.append(name)
      for value in element.parameterClause?.parameters ?? [] {
        if let label = value.firstName, label.tokenKind != .wildcard {
          names.append("\(name).\(label.text.lowercased())")
        }
      }
    }
    return .skipChildren
  }
  override func visitPost(_ node: EnumDeclSyntax) { scopes.removeLast() }

  override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
    enter(node.name.text, node.modifiers, membersArePublic: false)
    return .visitChildren
  }
  override func visitPost(_ node: StructDeclSyntax) { scopes.removeLast() }

  override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
    enter(node.name.text, node.modifiers, membersArePublic: false)
    return .visitChildren
  }
  override func visitPost(_ node: ClassDeclSyntax) { scopes.removeLast() }

  override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
    enter(node.name.text, node.modifiers, membersArePublic: false)
    return .visitChildren
  }
  override func visitPost(_ node: ActorDeclSyntax) { scopes.removeLast() }

  override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
    enter(node.name.text, node.modifiers, membersArePublic: true)
    return .visitChildren
  }
  override func visitPost(_ node: ProtocolDeclSyntax) { scopes.removeLast() }

  // an extension adds to its type's members and is no name of its own
  override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
    let isPublic = node.modifiers.contains { $0.name.text == "public" }
    scopes.append((node.extendedType.trimmedDescription.lowercased(), isPublic, false))
    return .visitChildren
  }
  override func visitPost(_ node: ExtensionDeclSyntax) { scopes.removeLast() }

  override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
    if isPublic(node.modifiers) { names.append(qualified(node.name.text)) }
    return .skipChildren
  }

  override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
    if isPublic(node.modifiers) { names.append(qualified("init")) }
    return .skipChildren
  }

  override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
    if isPublic(node.modifiers) { names.append(qualified("subscript")) }
    return .skipChildren
  }

  override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
    guard isPublic(node.modifiers) else { return .skipChildren }
    for binding in node.bindings {
      if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text {
        names.append(qualified(name))
      }
    }
    return .skipChildren
  }

  override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
    if isPublic(node.modifiers) { names.append(qualified(node.name.text)) }
    return .skipChildren
  }
}

/// The cases of VigilSDK's `Vigil.Severity`.
func swiftSeverities(_ source: String) -> [String] {
  /// The first enum named Severity among `declarations` or inside them, as Kotlin's sits inside `Vigil`.
  func severity(in declarations: [DeclSyntax]) -> EnumDeclSyntax? {
    for declaration in declarations {
      if let found = declaration.as(EnumDeclSyntax.self), found.name.text == "Severity" {
        return found
      }
      let members = declaration.asProtocol((any DeclGroupSyntax).self)?.memberBlock.members
      if let nested = severity(in: members?.map(\.decl) ?? []) {
        return nested
      }
    }
    return nil
  }
  let top = Parser.parse(source: source).statements.compactMap { $0.item.as(DeclSyntax.self) }
  return severity(in: top)?.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }
    .flatMap { $0.elements.map(\.name.text) } ?? []
}
