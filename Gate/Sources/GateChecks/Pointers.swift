/// The repository's folders a path in a text is read under: a folder that is gone (`acceptance`, `cmd`, `internal` and
/// `migrations`, the earlier server's, and `.githooks`) stays here, so a text still naming a path under it is refused.
let pointerRoots = [
  "acceptance", "cmd", "deploy", "e2e", "internal", "migrations", "scripts", "sdk", "server",
  ".githooks",
]

/// A path or a test server/SPEC.md names of a stage not built yet.
typealias Unbuilt = (pointer: String, stage: String)

/// What server/SPEC.md names of a stage not built yet: each leaves the list in the stage that makes it.
let notYetBuilt: [Unbuilt] = [
  ("sdk/server", "stage 25, the servers' SDK"),
  ("sdk/server/Package.swift", "stage 25, the servers' SDK"),
  ("aBatchWhoseRateIsNoFractionIsRefused", "stage 23, the apps' new wire"),
  ("aContextLineCountsNothing", "stage 23, the apps' new wire"),
  ("aSampledInstallSendsItsLaunchLinesAndOperations", "stage 23, the apps' new wire"),
  ("aSessionCountsByItsInstallsRate", "stage 23, the apps' new wire"),
  ("anInstallNotSampledSendsItsProblemsWithTheirContextAlone", "stage 23, the apps' new wire"),
  ("anInstallWithNoSettingsYetSendsItsProblemsAlone", "stage 23, the apps' new wire"),
  ("anOperationNotEndedIsAFailureAtTheNextStart", "stage 23, the apps' new wire"),
  ("anOperationsLinesAreInItsTrace", "stage 23, the apps' new wire"),
  ("theSettingsReachAnInstallInEveryAnswer", "stage 23, the apps' new wire"),
  ("theTwoSDKsSampleTheSameInstalls", "stage 23, the apps' new wire"),
  ("aCrashGroupsAnyEventIsARecurrence", "stage 24, operations judged"),
  ("aLowerRateDecidesLaterAndOpensNothingFalse", "stage 24, operations judged"),
  ("aPercentileIsReadFromTheHistogram", "stage 24, operations judged"),
  ("aRateFindingIsVerifiedUnderAFifthOfItsOpenedRate", "stage 24, operations judged"),
  ("aRateThatDidNotFallIsARecurrence", "stage 24, operations judged"),
  ("aRiseIsVerifiedBackAtItsRateBefore", "stage 24, operations judged"),
  ("aRisenFailureRateOpensFailureRate", "stage 24, operations judged"),
  ("aSlowerP95OpensDuration", "stage 24, operations judged"),
  ("anOperationReachedLessOpensVolume", "stage 24, operations judged"),
  ("anOperationThatFailsAndNoFindingNamesIsUntracked", "stage 24, operations judged"),
  ("aProblemFromOutsideTheSampleCountsInNoRate", "stage 24, operations judged"),
  ("operationNamesPastTheCapAreCountedAsOther", "stage 24, operations judged"),
  ("aProblemsTraceIsSentWholeWhateverTheRate", "stage 25, the servers' SDK"),
  ("aServerBatchWithoutAVersionIsRefused", "stage 25, the servers' SDK"),
  ("aServerDeployDecidesAtTheEndOfItsWindow", "stage 25, the servers' SDK"),
  ("aServersReleaseIsADeployAtItsFirstRecord", "stage 25, the servers' SDK"),
  ("aSpanIsAnOperationAndARootIsExposure", "stage 25, the servers' SDK"),
  ("aTraceSampledOnOneServerIsSampledOnEvery", "stage 25, the servers' SDK"),
  ("anAppsFailedRequestAndTheServersLinesAreOneTrace", "stage 25, the servers' SDK"),
  ("aServersLogAtTheThresholdIsALoggedErrorAtItsSite", "stage 25, the servers' SDK"),
  ("aTraceIsSampledAlikeOnEveryServer", "stage 25, the servers' SDK"),
  ("aServersVolumeIsJudgedOnAWholeWindowAlone", "stage 25, the servers' SDK"),
  ("aSpanAnAppsOperationMadeIsStillAServersRoot", "stage 25, the servers' SDK"),
  ("aServerBatchWithAnAppsKeyIsRefused", "stage 25, the servers' SDK"),
  ("aCarriedRateNoAppHasIsDecidedByTheServer", "stage 25, the servers' SDK"),
  ("aFlagWithoutCrashcartsEntryIsDecidedByTheServer", "stage 25, the servers' SDK"),
  ("aSampledTraceIsSentWholePastTheProblemCap", "stage 25, the servers' SDK"),
  ("aServerSendsAFewProblemTracesAMinuteAndCountsTheRest", "stage 25, the servers' SDK"),
  ("aServersOperationsAreJudgedByOriginAndSummed", "stage 25, the servers' SDK"),
  ("theSDKsOwnSendsMakeNoSpanOrLine", "stage 25, the servers' SDK"),
  ("theServerQueueDropsItsOldestPastItsBound", "stage 25, the servers' SDK"),
  ("aTraceIsItsOperationsAsATreeAcrossServices", "stage 26, the agents' surface compacted"),
  ("anAnswerIsOneLineARecordUnderItsFieldsLine", "stage 26, the agents' surface compacted"),
  ("clientTextInALineEndsNoFieldAndBeginsNoLine", "stage 26, the agents' surface compacted"),
  ("everyToolCallCountsItsAnswersBytes", "stage 26, the agents' surface compacted"),
  ("logsFiltersByAnAttributesValue", "stage 26, the agents' surface compacted"),
  ("logsNeedsAServiceAndAWindowOfADayAtMost", "stage 26, the agents' surface compacted"),
  ("theStatusFitsItsBound", "stage 26, the agents' surface compacted"),
]

/// The texts the check must read, one of each kind: a kind that is skipped names anything it likes.
let pointerTextsRead = [
  "README.md", "DESIGN.md", "RUNBOOK.md", "server/SPEC.md", "deploy/crashcart.service",
  "scripts/release-build.sh", "server/Package.swift", "sdk/swift/Package.swift",
]

let specPath = "server/SPEC.md"
private let thisFile = "Gate/Sources/GateChecks/Pointers.swift"

/// The texts an agent reads point at what exists: in the root's documents, server/SPEC.md, the scripts, deploy/
/// and the whole-line comments of the Swift under server/ and sdk/swift, a path under one of the
/// repository's folders is a file or folder git lists, and a document named in capitals (`DESIGN.md`) is one of the
/// root's; a test named in a `Tests:` list of server/SPEC.md's section 10 is a test function. A glob, a path with a
/// placeholder and a build product under `.build` name no one file and are not read. `unbuilt` is let dangle, each
/// entry until it exists or no text names it.
func danglingPointers(_ files: [RepositoryFile]) -> [Finding] {
  danglingPointers(files, unbuilt: notYetBuilt)
}

func danglingPointers(_ files: [RepositoryFile], unbuilt: [Unbuilt]) -> [Finding] {
  var existing: Set<String> = []
  for file in files {
    existing.insert(file.path)
    var folder = file.path[...]
    while let slash = folder.lastIndex(of: "/") {
      folder = folder[..<slash]
      if !existing.insert(String(folder)).inserted { break }
    }
  }
  let tests = testFunctions(files)
  var findings: [Finding] = []
  var read: Set<String> = []
  var met: Set<String> = []
  func refuse(_ file: RepositoryFile, _ line: Int, _ pointer: String, _ kind: String, _ fix: String)
  {
    if unbuilt.contains(where: { $0.pointer == pointer }) {
      met.insert(pointer)
      return
    }
    findings.append(
      finding(file.path, line, "names \(kind) \(pointer), which does not exist: \(fix)"))
  }
  for file in files {
    guard let text = pointerText(of: file) else { continue }
    read.insert(file.path)
    for pointer in pathPointers(in: text) where !existing.contains(pointer.text) {
      refuse(
        file, pointer.line, pointer.text, "the path",
        "correct the path, or the text if what it named is gone")
    }
    for pointer in documentPointers(in: text) where !existing.contains(pointer.text) {
      refuse(
        file, pointer.line, pointer.text, "the document",
        "name a document of the repository's root, or server/SPEC.md by its path")
    }
    guard file.path == specPath else { continue }
    let named = testPointers(in: file.text)
    for pointer in named where !tests.contains(pointer.text) {
      refuse(
        file, pointer.line, pointer.text, "the test",
        "name a test function as it is written (a Swift `@Test func` under server/Tests, Gate/Tests or "
          + "sdk/swift/Tests, a Kotlin `fun` under sdk/android/src/test), or write the test")
    }
    if named.isEmpty {
      findings.append(
        Finding(
          place: specPath,
          message:
            "names no test in a `Tests:` list under `## 10. `, so the check of the tests it names reads "
            + "none: correct testPointers in \(thisFile) if the section moved"))
    }
  }
  for path in pointerTextsRead where !read.contains(path) {
    findings.append(
      Finding(
        place: path,
        message:
          "is not among the texts read, so the check of what texts point at reads too little: run "
          + "RunGateChecks from the repository's root, or correct pointerTextsRead in \(thisFile) if the file "
          + "moved"))
  }
  for exempt in unbuilt {
    let exists = existing.contains(exempt.pointer) || tests.contains(exempt.pointer)
    if !exists, met.contains(exempt.pointer) { continue }
    findings.append(
      Finding(
        place: specPath,
        message: "\(exempt.pointer) is let dangle until \(exempt.stage) and "
          + (exists ? "exists now" : "no text names it")
          + ": remove it from notYetBuilt in \(thisFile)"))
  }
  return findings
}

/// The bytes of `file` a pointer is read in, line for line: the whole of a document or a script, the
/// whole-line comments of a Swift file, and nil for any other file.
private func pointerText(of file: RepositoryFile) -> [UInt8]? {
  let path = file.path
  let isDocument = !path.contains("/") && file.fileExtension == ".md"
  let isOperation = ["scripts/", "deploy/"].contains { path.hasPrefix($0) }
  if isDocument || isOperation || path == specPath {
    return file.bytes
  }
  let isSwift = ["server/", "sdk/swift/"].contains { path.hasPrefix($0) }
  guard isSwift, file.fileExtension == ".swift", !file.isUnderTestdata else { return nil }
  var comments = file.bytes
  var lineStart = 0
  while lineStart < comments.count {
    let lineEnd = comments[lineStart...].firstIndex(of: UInt8(ascii: "\n")) ?? comments.count
    let words = comments[lineStart..<lineEnd].drop { $0 == UInt8(ascii: " ") }
    if !words.starts(with: "//".utf8) {
      for index in lineStart..<lineEnd {
        comments[index] = UInt8(ascii: " ")
      }
    }
    lineStart = lineEnd + 1
  }
  return comments
}

private func isAny(_ byte: UInt8, of characters: String) -> Bool {
  characters.utf8.contains(byte)
}

/// Each path under one of the repository's folders that `text` names whole.
func pathPointers(in text: [UInt8]) -> [(line: Int, text: String)] {
  var found: [(offset: Int, text: String)] = []
  for root in pointerRoots {
    for start in text.offsets(of: "\(root)/") {
      // the tail of a longer path or name is no pointer
      if start > 0, isWord(text[start - 1]) || isAny(text[start - 1], of: "./<>*{}$-") {
        continue
      }
      var end = start
      // a byte past ASCII is a placeholder's (…)
      while end < text.count,
        isWord(text[end]) || isAny(text[end], of: "./+*{}<>$-") || text[end] >= 0x80
      {
        end += 1
      }
      // a sentence's period, or a folder's closing slash
      while end > start, isAny(text[end - 1], of: "./+-") {
        end -= 1
      }
      let path = text[start..<end]
      // a glob, a placeholder and a shell variable name no one file
      if path.contains(where: { isAny($0, of: "*{}<>$") || $0 >= 0x80 }) { continue }
      let name = String(decoding: path, as: UTF8.self)
      // a build product, which git does not list
      if name.split(separator: "/").contains(".build") { continue }
      found.append((start, name))
    }
  }
  return found.sorted { $0.offset < $1.offset }.map { (text.line(of: $0.offset), $0.text) }
}

/// Each document `text` names in capitals with no folder before it: one of the repository's root.
func documentPointers(in text: [UInt8]) -> [(line: Int, text: String)] {
  var found: [(line: Int, text: String)] = []
  for dot in text.offsets(of: ".md") {
    let end = dot + 3
    if end < text.count, isWord(text[end]) { continue }
    var start = dot
    while start > 0, isCapital(text[start - 1]) || text[start - 1] == UInt8(ascii: "_") {
      start -= 1
    }
    guard start < dot, isCapital(text[start]) else { continue }
    if start > 0, isWord(text[start - 1]) || isAny(text[start - 1], of: "./-") { continue }
    found.append((text.line(of: start), String(decoding: text[start..<end], as: UTF8.self)))
  }
  return found
}

private func isCapital(_ byte: UInt8) -> Bool {
  byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")
}

/// Each test server/SPEC.md's section 10 names: in a stage's text from `Tests:` to the next stage, a name in
/// backticks written as a test function is, one lower-camel-case word.
func testPointers(in spec: String) -> [(line: Int, text: String)] {
  let stageStart = #/\d+\. \*\*/#
  var found: [(line: Int, text: String)] = []
  var isInSection = false
  var isInTests = false
  var opensInsideBackticks = false
  for line in numberedLines(spec) {
    if line.text.hasPrefix("## ") {
      isInSection = line.text.hasPrefix("## 10. ")
      isInTests = false
    }
    guard isInSection else { continue }
    var words = line.text
    if words.prefixMatch(of: stageStart) != nil {
      isInTests = false
    }
    if let tests = words.firstRange(of: "Tests:") {
      isInTests = true
      opensInsideBackticks = false
      words = words[tests.upperBound...]
    }
    guard isInTests else { continue }
    // every second piece is inside backticks, and a span may go on to the next line (a command's)
    let pieces = words.split(separator: "`", omittingEmptySubsequences: false)
    for (index, piece) in pieces.enumerated()
    where (index % 2 == 1) != opensInsideBackticks && isTestName(piece) {
      found.append((line.number, String(piece)))
    }
    opensInsideBackticks = (pieces.count % 2 == 0) != opensInsideBackticks
  }
  return found
}

private func isTestName(_ name: Substring) -> Bool {
  guard let first = name.utf8.first, first >= UInt8(ascii: "a"), first <= UInt8(ascii: "z") else {
    return false
  }
  return name.utf8.allSatisfy(isWord) && name.utf8.contains(where: isCapital)
}

/// The names of the test functions: a Swift `func` whose `@Test` opens its line, under a package's Tests folder (one
/// inside a string, a test's planted source, is none), and a Kotlin `fun` under the Android SDK's test sources.
private func testFunctions(_ files: [RepositoryFile]) -> Set<String> {
  var names: Set<String> = []
  let swiftTests = ["server/Tests/", "Gate/Tests/", "sdk/swift/Tests/"]
  for file in files {
    let bytes = file.bytes
    let mark: String
    let keyword: String
    if file.fileExtension == ".swift", swiftTests.contains(where: { file.path.hasPrefix($0) }) {
      (mark, keyword) = ("@Test", "func ")
    } else if file.fileExtension == ".kt", file.path.hasPrefix("sdk/android/src/test/") {
      (mark, keyword) = ("fun ", "fun ")
    } else {
      continue
    }
    for start in bytes.offsets(of: mark) {
      let indent = bytes[..<start].reversed().prefix { $0 != UInt8(ascii: "\n") }
      if mark == "@Test", indent.contains(where: { $0 != UInt8(ascii: " ") }) { continue }
      // the function an attribute is on is the next one written
      var at = start
      while at < bytes.count, !bytes.holds(keyword, at: at) {
        at += 1
      }
      let name = bytes[at...].drop(while: isWord).drop { $0 == UInt8(ascii: " ") }.prefix(
        while: isWord)
      names.insert(String(decoding: name, as: UTF8.self))
    }
  }
  return names
}
