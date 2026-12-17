import SwiftParser
import SwiftSyntax

/// One file of the checkout, as git lists it.
public struct RepositoryFile: Sendable {
  /// Relative to the repository's root.
  public var path: String
  public var bytes: [UInt8]
  /// Whether git has it (`git ls-files --cached`): a file not yet added and not ignored is read by every check but
  /// the one of whose decision a sentence is.
  public var isCommitted: Bool

  public init(path: String, bytes: [UInt8], isCommitted: Bool) {
    self.path = path
    self.bytes = bytes
    self.isCommitted = isCommitted
  }

  public init(path: String, text: String, isCommitted: Bool = true) {
    self.init(path: path, bytes: Array(text.utf8), isCommitted: isCommitted)
  }

  var text: String { String(decoding: bytes, as: UTF8.self) }
  var name: String { String(path.split(separator: "/").last ?? "") }
  /// With its dot, or empty.
  var fileExtension: String {
    guard let dot = name.lastIndex(of: ".") else { return "" }
    return String(name[dot...])
  }
  var isUnderTestdata: Bool { path.split(separator: "/").dropLast().contains("testdata") }
  /// Another project's text, and files a test reads as they were recorded.
  var isRecordedOrOthers: Bool { path == "THIRD_PARTY_NOTICES.md" || isUnderTestdata }
}

/// The checks of the repository's texts and build files (server/SPEC.md section 8): no text marks whose decision a
/// sentence is, a symbol file has one name, every ported Swift file is in the notices, no fixture names an account,
/// no build file takes anything of Sentry's, the SDKs and the gate take only their allowed dependencies, the two SDKs
/// offer one surface and cap a batch at one number, and texts point at what exists.
public func check(_ files: [RepositoryFile]) async -> [Finding] {
  let checks: [@Sendable ([RepositoryFile]) -> [Finding]] = [
    ownerMarks, otherSymbolFileNames, unnoticedPorts, accountsInFixtures, sentryInBuildFiles,
    sdkDependencies, gateDependencies, sdkSurfaces, sdkBatchCaps, danglingPointers,
  ]
  // side by side: one after another they took 1.6 s of the gate
  return await withTaskGroup(of: (Int, [Finding]).self) { group in
    for (index, check) in checks.enumerated() {
      group.addTask { (index, check(files)) }
    }
    var perCheck = [[Finding]](repeating: [], count: checks.count)
    for await (index, findings) in group {
      perCheck[index] = findings
    }
    return perCheck.flatMap { $0 }
  }
}

func finding(_ path: String, _ line: Int, _ message: String) -> Finding {
  Finding(place: "\(path):\(line)", message: message)
}

/// Each line of `text` with its number from 1.
func numberedLines(_ text: String) -> [(number: Int, text: Substring)] {
  text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map {
    ($0.offset + 1, $0.element)
  }
}

extension [UInt8] {
  /// Every offset `needle` begins at; with `foldingCase`, a lower-case `needle` in any letter case.
  func offsets(of needle: String, foldingCase: Bool = false) -> [Int] {
    let wanted = Array(needle.utf8)
    guard let first = wanted.first, count >= wanted.count else { return [] }
    var found: [Int] = []
    withUnsafeBufferPointer { bytes in
      var at = 0
      let last = bytes.count - wanted.count
      while at <= last {
        if unsafe folded(bytes[at], foldingCase) == first {
          var matched = 1
          while matched < wanted.count,
            unsafe folded(bytes[at + matched], foldingCase) == wanted[matched]
          {
            matched += 1
          }
          if matched == wanted.count { found.append(at) }
        }
        at += 1
      }
    }
    return found
  }

  /// Whether `needle` begins at `offset`; with `foldingCase`, a lower-case `needle` in any letter case.
  func holds(_ needle: String, at offset: Int, foldingCase: Bool = false) -> Bool {
    var at = offset
    for byte in needle.utf8 {
      guard at < count, folded(self[at], foldingCase) == byte else { return false }
      at += 1
    }
    return true
  }

  /// The number of the line `offset` is on, from 1.
  func line(of offset: Int) -> Int {
    var line = 1
    for byte in self[..<offset] where byte == UInt8(ascii: "\n") {
      line += 1
    }
    return line
  }
}

private func folded(_ byte: UInt8, _ foldingCase: Bool) -> UInt8 {
  foldingCase && byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
}

/// A letter, a digit or `_`.
func isWord(_ byte: UInt8) -> Bool {
  (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
    || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || byte == UInt8(ascii: "_")
}

private func isSpace(_ byte: UInt8) -> Bool {
  byte == UInt8(ascii: " ") || (byte >= 9 && byte <= 13)
}

// MARK: - Whose decision a sentence is

/// The words a mark of whose decision a sentence is holds. Written in pieces, as each mark in this file and its
/// tests is, so these files hold none.
private let markWords = ["own" + "er", "(us" + "er 20"]

/// A behavior that is wanted is held by a test named for it, and a document says why the code is as it is: a sentence
/// tagged as someone's decision, with its date, is neither, and goes stale beside the code with nothing failing.
func ownerMarks(_ files: [RepositoryFile]) -> [Finding] {
  let kinds: Set<String> = [
    ".md", ".kt", ".swift", ".sh", ".yml", ".gradle", ".service",
  ]
  let read = files.filter {
    $0.isCommitted && !$0.isRecordedOrOthers && kinds.contains($0.fileExtension)
  }
  let who = markWords[0]
  let mark: Regex<AnyRegexOutput>
  do {
    mark = try Regex(
      #"(?i)\*"# + who + #"\*|\("# + who + #"(?:\)|,? 20\d\d|'s)|"# + who + "'s" + " decision|"
        + #"\("# + "user" + #" 20\d\d"#)
  } catch {
    preconditionFailure("the pattern of a decision's mark is no regex: \(error)")
  }
  var findings: [Finding] = []
  for file in read
  where markWords.contains(where: { !file.bytes.offsets(of: $0, foldingCase: true).isEmpty }) {
    for line in numberedLines(file.text) {
      guard let found = line.text.firstMatch(of: mark) else { continue }
      findings.append(
        finding(
          file.path, line.number,
          "holds \"\(line.text[found.range])\", a mark of whose decision a sentence is: remove the mark and keep "
            + "the sentence's reason, since a test named for the behavior holds it"))
    }
  }
  if read.isEmpty {
    findings.append(
      Finding(
        place: "git ls-files",
        message:
          "names no committed text file, so the check of whose decision a sentence is reads none: run "
          + "RunGateChecks from the repository's root"))
  }
  return findings
}

// MARK: - A symbol file's one name

/// Where the other name of a symbol file that opens at `start` ends: its two words with spaces, `_`, `-` or a
/// comment's line break between them, in any letter case, and its plural. The second word is written in pieces, so
/// this file holds no such name.
private func otherNameEnd(_ bytes: [UInt8], from start: Int) -> Int? {
  var at = start
  while at < bytes.count,
    isSpace(bytes[at]) || bytes[at] == UInt8(ascii: "_") || bytes[at] == UInt8(ascii: "-")
  {
    at += 1
  }
  // the mark that opens a comment's next line, a doc comment's `///` among them
  if bytes.holds("//", at: at) {
    at += 2
    while at < bytes.count, bytes[at] == UInt8(ascii: "/") {
      at += 1
    }
  } else if at < bytes.count, bytes[at] == UInt8(ascii: "#") || bytes[at] == UInt8(ascii: "*") {
    at += 1
  }
  while at < bytes.count, isSpace(bytes[at]) {
    at += 1
  }
  guard bytes.holds("fi" + "le", at: at, foldingCase: true) else { return nil }
  at += 4
  return bytes.holds("s", at: at, foldingCase: true) ? at + 1 : at
}

/// What an app's release step uploads is a symbol file in every text a person or an agent reads and every name the
/// code gives it; the id inside one stays a debug id.
func otherSymbolFileNames(_ files: [RepositoryFile]) -> [Finding] {
  let kinds: Set<String> = [".md", ".kt", ".swift", ".c", ".sh", ".gradle", ".yml"]
  let read = files.filter { !$0.isRecordedOrOthers && kinds.contains($0.fileExtension) }
  let firstWord = "debug"
  var findings: [Finding] = []
  for file in read {
    for start in file.bytes.offsets(of: firstWord, foldingCase: true) {
      guard let end = otherNameEnd(file.bytes, from: start + firstWord.utf8.count) else { continue }
      let said = String(decoding: file.bytes[start..<end], as: UTF8.self)
      findings.append(
        finding(
          file.path, file.bytes.line(of: start),
          "says \"\(said)\": say symbol file, as the setup, the help and the upload route do, since one thing has "
            + "one name"))
    }
  }
  if read.count < 100 {
    findings.append(
      Finding(
        place: "git ls-files",
        message:
          "names \(read.count) text files, want the documents, both SDKs and the sources, so the check "
          + "of a symbol file's name reads too little: run RunGateChecks from the repository's root"
      ))
  }
  return findings
}

// MARK: - The notices

/// What the first line of a Swift file translated from another project's source ends with, after its copyright and
/// licence.
let portMark = "(THIRD_PARTY_NOTICES.md)."

/// A Swift file translated from another project's source says so in its first line, and THIRD_PARTY_NOTICES.md names
/// it in its upstream's row: the file, `{A,B}.swift` or `*.swift` of its folder, in backticks.
func unnoticedPorts(_ files: [RepositoryFile]) -> [Finding] {
  let noticesPath = "THIRD_PARTY_NOTICES.md"
  guard let notices = files.first(where: { $0.path == noticesPath }) else {
    return [
      Finding(
        place: noticesPath,
        message:
          "is not among the files read, and each ported file's upstream and licence are named there: "
          + "restore it")
    ]
  }
  let noticed = #/`((?:server|sdk)/[\w\/]+/)(\{[\w,+]+\}|[\w*+]+)\.swift`/#
  var named: Set<String> = []
  for match in notices.text.matches(of: noticed) {
    for name in match.output.2.split(whereSeparator: { "{},".contains($0) }) {
      named.insert("\(match.output.1)\(name).swift")
    }
  }
  var findings: [Finding] = []
  var ported = 0
  for file in files where file.fileExtension == ".swift" && !file.isRecordedOrOthers {
    let firstLine = file.bytes.prefix { $0 != UInt8(ascii: "\n") }
    guard firstLine.starts(with: "//".utf8),
      firstLine.suffix(portMark.utf8.count).elementsEqual(portMark.utf8)
    else { continue }
    ported += 1
    let folder = file.path.split(separator: "/").dropLast().joined(separator: "/")
    if !named.contains(file.path), !named.contains("\(folder)/*.swift") {
      findings.append(
        finding(
          file.path, 1,
          "says it is ported and \(noticesPath) does not name it: add `\(file.path)` to its upstream's row "
            + "there"))
    }
  }
  if ported == 0 {
    findings.append(
      Finding(
        place: "git ls-files",
        message:
          "names no Swift file whose first line ends \(portMark), so the check of the notices reads "
          + "none: run RunGateChecks from the repository's root"))
  }
  return findings
}

// MARK: - Fixtures

/// A binary built for a test holds the paths it was built at, and a file under a testdata folder names no person's
/// account: one built before that was held has the path overwritten in place by a neutral one padded to its length, so
/// its addresses and ids are those its recorded reports name.
func accountsInFixtures(_ files: [RepositoryFile]) -> [Finding] {
  // directories that are no person's
  let allowed: Set<String> = ["shared", "Shared"]
  // a home directory in a path: an account's name follows
  let homes = ["/Users/", "/home/", "-home-"]
  let fixtures = files.filter(\.isUnderTestdata)
  var findings: [Finding] = []
  for file in fixtures {
    let bytes = file.bytes
    var first: Range<Int>?
    for home in homes {
      for start in bytes.offsets(of: home) where start < first?.lowerBound ?? bytes.count {
        let account = bytes[(start + home.utf8.count)...].prefix {
          isWord($0) || $0 == UInt8(ascii: ".")
        }
        if account.isEmpty || allowed.contains(String(decoding: account, as: UTF8.self)) {
          continue
        }
        first = start..<account.endIndex
      }
    }
    guard let first else { continue }
    let path = String(decoding: bytes[first], as: UTF8.self)
    findings.append(
      Finding(
        place: file.path,
        message:
          "holds the path \(path), which names an account: build it from a path that names none"))
  }
  if fixtures.isEmpty {
    findings.append(
      Finding(
        place: "git ls-files",
        message:
          "names no file under a testdata folder, so the check of the fixtures reads none: run "
          + "RunGateChecks from the repository's root"))
  }
  return findings
}

// MARK: - Sentry

/// The build files the server, the gate, the SDKs and the end-to-end app are built from, which the check must read.
let buildFilesRead = [
  "Package.swift", "sdk/swift/Package.swift", "server/Package.swift", "server/Package.resolved",
  "Gate/Package.swift", "Gate/Package.resolved", "sdk/android/build.gradle",
  "sdk/android/settings.gradle", "e2e/android/build.gradle", "e2e/android/settings.gradle",
  "e2e/android/app/build.gradle",
]

/// An app takes vigil's own SDK and the server answers its own wire format: no build file takes a module, a
/// plugin or a package of Sentry's. The ported files name their source in their headers, which this does not read.
func sentryInBuildFiles(_ files: [RepositoryFile]) -> [Finding] {
  let buildNames: Set<String> = ["Package.swift", "Package.resolved"]
  let read = files.filter {
    !$0.isUnderTestdata && (buildNames.contains($0.name) || $0.fileExtension == ".gradle")
  }
  var findings: [Finding] = []
  for file in read where !file.bytes.offsets(of: "sentry", foldingCase: true).isEmpty {
    for line in numberedLines(file.text) where line.text.lowercased().contains("sentry") {
      findings.append(
        finding(
          file.path, line.number,
          "names sentry: remove the line, since no SDK, service or wire format of Sentry's is used, in an app, "
            + "in CI or here"))
    }
  }
  for path in buildFilesRead where !read.contains(where: { $0.path == path }) {
    findings.append(
      Finding(
        place: path,
        message:
          "is not among the build files read, so the check of Sentry's reads too little: run "
          + "RunGateChecks from the repository's root, or correct buildFilesRead in "
          + "Gate/Sources/GateChecks/RepositoryChecks.swift if the file moved"))
  }
  return findings
}

// MARK: - The SDKs' and the gate's dependencies

/// An app that takes the SDK takes nothing with it but Kotlin's own serialization, which depends on the Kotlin
/// standard library alone (server/SPEC.md 5.1): the SDK serves other apps too, and one library brings its own (a
/// Connect client brought five into an app). The Swift SDK takes nothing beyond VigilWire, its own module, and so
/// does VigilWireServer, the server's side of the API, which the SDK's own package holds and an app's leaves out.
func sdkDependencies(_ files: [RepositoryFile]) -> [Finding] {
  var findings: [Finding] = []
  let gradlePath = "sdk/android/build.gradle"
  if let gradle = files.first(where: { $0.path == gradlePath }) {
    findings += gradleDependencies(gradle.text, path: gradlePath)
  } else {
    findings.append(missingManifest(gradlePath, "the Android SDK's"))
  }
  for wanted in [SwiftSDKManifest.root, .sdk] {
    let path = wanted.path
    if let manifest = files.first(where: { $0.path == path }) {
      findings += swiftSDKManifest(manifest.text, wanted)
    } else {
      findings.append(missingManifest(path, "the Swift SDK's"))
    }
  }
  return findings
}

private func missingManifest(_ path: String, _ whose: String) -> Finding {
  Finding(
    place: path,
    message:
      "is not among the files read, and \(whose) dependencies are read from it: run RunGateChecks from "
      + "the repository's root")
}

/// The Android SDK's dependencies, in every top-level `dependencies {` block (Gradle takes them all), each a line of
/// the block's own, and the plugins it applies, by `id` in any spelling or by `apply`.
func gradleDependencies(_ gradle: String, path: String) -> [Finding] {
  var findings: [Finding] = []
  let lines = numberedLines(gradle)
  let opens = lines.indices.filter { lines[$0].text.wholeMatch(of: #/dependencies\b.*/#) != nil }
  guard !opens.isEmpty else {
    return [
      Finding(
        place: path,
        message:
          "has no line `dependencies {`, so the check of the Android SDK's dependencies reads none: "
          + "write its dependencies in that block")
    ]
  }
  let serialization =
    #/implementation 'org\.jetbrains\.kotlinx:kotlinx-serialization-json:[0-9.]+'/#
  var taken = 0
  for open in opens {
    guard lines[open].text.wholeMatch(of: #/dependencies\s*\{\s*/#) != nil else {
      findings.append(
        finding(
          path, lines[open].number,
          "opens a dependencies block as `\(lines[open].text)`, which the check of the Android SDK's dependencies "
            + "does not read: write `dependencies {` alone on its line and each dependency on a line of its own"
        ))
      continue
    }
    // the braces open at the start of each line: 1 is the block's own, more a dependency's own block
    var depth = 1
    for line in lines[(open + 1)...] {
      let isTheBlocks = depth == 1
      depth += line.text.count { $0 == "{" } - line.text.count { $0 == "}" }
      if depth <= 0 { break }
      let words = line.text.drop { $0 == " " || $0 == "\t" }
      if !isTheBlocks || words.isEmpty || words.hasPrefix("testImplementation ")
        || words.hasPrefix("//")
      {
        continue
      }
      if words.wholeMatch(of: serialization) != nil {
        taken += 1
        continue
      }
      findings.append(
        finding(
          path, line.number,
          "takes `\(words)`: remove it, since an app gets the SDK with no dependency but "
            + "kotlinx-serialization-json"))
    }
  }
  if taken != 1 {
    findings.append(
      Finding(
        place: path,
        message:
          "takes kotlinx-serialization-json \(taken) times, want once: the SDK encodes its batches with "
          + "it"))
  }
  let plugins = lines.map(\.text).filter { $0.wholeMatch(of: #/\s*(?:id|apply)\b.*/#) != nil }
  let pluginID = #/['"]([^'"]+)['"]/#
  let wanted = ["com.android.library", "org.jetbrains.kotlin.plugin.serialization"]
  if plugins.map({ $0.firstMatch(of: pluginID).map { String($0.output.1) } }) != wanted {
    findings.append(
      Finding(
        place: path,
        message:
          "applies the plugins \(plugins.map { $0.drop { $0 == " " } }.joined(separator: ", ")), "
          + "want com.android.library then org.jetbrains.kotlin.plugin.serialization alone: a plugin is a dependency "
          + "of the app's build"))
  }
  return findings
}

/// The calls a manifest makes, read as Swift: `.package(…)` and `.target(name:dependencies:)`.
private final class ManifestCalls: SyntaxVisitor {
  /// Each `.package(…)`: its line, and its `url:` or `path:` when that is one string literal.
  var packages: [(line: Int, source: String?)] = []
  /// Each `.target(…)`, with its dependencies when it names any: nil for one that is not a string literal.
  var targets: [(name: String, dependencies: [String?]?)] = []
  let converter: SourceLocationConverter

  init(_ tree: SourceFileSyntax, path: String) {
    converter = SourceLocationConverter(fileName: path, tree: tree)
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
    // with its type written out too: `Package.Dependency.package(…)` is the same call as `.package(…)`
    guard let member = node.calledExpression.as(MemberAccessExprSyntax.self) else {
      return .visitChildren
    }
    func argument(_ label: String) -> ExprSyntax? {
      node.arguments.first { $0.label?.text == label }?.expression
    }
    switch member.declName.baseName.text {
    case "package":
      let source = (argument("url") ?? argument("path")).flatMap(stringLiteral)
      packages.append((node.startLocation(converter: converter).line, source))
    case "target":
      let dependencies = argument("dependencies").map { list in
        list.as(ArrayExprSyntax.self)?.elements.map { stringLiteral($0.expression) } ?? [nil]
      }
      targets.append((argument("name").flatMap(stringLiteral) ?? "", dependencies))
    default:
      break
    }
    return .visitChildren
  }
}

private func stringLiteral(_ expression: ExprSyntax) -> String? {
  guard let literal = expression.as(StringLiteralExprSyntax.self) else { return nil }
  var text = ""
  for segment in literal.segments {
    guard let plain = segment.as(StringSegmentSyntax.self) else { return nil }
    text += plain.content.text
  }
  return text
}

private func calls(of manifest: String, path: String) -> ManifestCalls {
  let tree = Parser.parse(source: manifest)
  let calls = ManifestCalls(tree, path: path)
  calls.walk(tree)
  return calls
}

/// A Swift SDK manifest and the library targets it holds, in their order.
struct SwiftSDKManifest {
  let path: String
  let targets: [String]
  /// Why, in the refusal.
  let said: String

  /// The package an app takes.
  static let root = SwiftSDKManifest(
    path: "Package.swift", targets: ["VigilWire", "VigilSDK"],
    said:
      "VigilWire then VigilSDK alone: the batch's types, which the server takes too, and the SDK"
  )
  /// The SDK's own package, which also holds the server's side of the API, as OneRPC writes it beside the types; an
  /// app's leaves it out.
  static let sdk = SwiftSDKManifest(
    path: "sdk/swift/Package.swift",
    targets: ["VigilWire", "VigilSDK", "VigilWireServer"],
    said:
      "VigilWire, VigilSDK then VigilWireServer alone: the batch's types, which the server takes too, "
      + "the SDK, and the server's side of the API, which OneRPC writes beside the types")
}

func swiftSDKManifest(_ manifest: String, _ wanted: SwiftSDKManifest) -> [Finding] {
  let path = wanted.path
  let calls = calls(of: manifest, path: path)
  var findings = calls.packages.map {
    finding(
      path, $0.line,
      "names a package with .package(…): remove it, since an app gets the SDK with no dependency")
  }
  let names = calls.targets.map(\.name)
  if names != wanted.targets {
    findings.append(
      Finding(place: path, message: "has the library targets \(names), want \(wanted.said)"))
  }
  for target in calls.targets {
    guard let dependencies = target.dependencies, !dependencies.isEmpty,
      dependencies != ["VigilWire"]
    else {
      continue
    }
    findings.append(
      Finding(
        place: path,
        message:
          "\(target.name) depends on \(dependencies.map { $0 ?? "<not a string literal>" }), want "
          + "nothing but \"VigilWire\": an app gets the SDK with no dependency"))
  }
  return findings
}

/// The packages the gate's own package takes, kept from the server's build by being a package of its own:
/// swift-syntax for its checks, OneRPC for GenerateAPI, and OneGate for what a gate is made of.
let gatePackages = [
  "https://github.com/swiftlang/swift-syntax.git", "https://github.com/at-least/OneRPC.git",
  "https://github.com/at-least/OneGate.git",
]

/// The server's dependencies are those server/SPEC.md section 10 lists and no other. The server package's are held
/// by the manifest check, which reads what `swift package dump-package` gives; the gate's own package, which this
/// reads as Swift, takes `gatePackages` alone.
func gateDependencies(_ files: [RepositoryFile]) -> [Finding] {
  let path = "Gate/Package.swift"
  guard let manifest = files.first(where: { $0.path == path }) else {
    return [missingManifest(path, "the gate's")]
  }
  let packages = calls(of: manifest.text, path: path).packages
  var findings = packages.filter { !gatePackages.contains($0.source ?? "") }.map {
    finding(
      path, $0.line,
      "takes the package \($0.source ?? "<not a string literal>"): remove it, since the gate takes "
        + "\(gatePackages.joined(separator: " and ")) alone and is otherwise its own code")
  }
  for wanted in gatePackages where !packages.contains(where: { $0.source == wanted }) {
    findings.append(
      Finding(
        place: path,
        message:
          "names no .package(url: \"\(wanted)\", …), so the check of the gate's dependencies reads "
          + "none: write the package's URL as one string literal"))
  }
  return findings
}
