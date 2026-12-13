import Testing

@testable import GateChecks

/// The names a text is said to point at.
private func names(_ pointers: [(line: Int, text: String)]) -> [String] {
  pointers.map(\.text)
}

@Test func aPathUnderTheRepositorysFoldersIsAPointer() {
  let text = """
    run scripts/release-build.sh. See (server/Sources/Store/) and `e2e/android/release.sh`,
    .githooks/prepare-commit-msg, sdk/swift/Package.swift's targets, cmd/crashcart and internal/db.
    """
  #expect(
    names(pathPointers(in: Array(text.utf8))) == [
      "scripts/release-build.sh", "server/Sources/Store", "e2e/android/release.sh",
      ".githooks/prepare-commit-msg", "sdk/swift/Package.swift", "cmd/crashcart", "internal/db",
    ])
  #expect(pathPointers(in: Array(text.utf8)).map(\.line) == [1, 1, 1, 2, 2, 2, 2])
}

@Test func aGlobAPlaceholderABuildProductAndAnotherRootsPathAreNoPointers() {
  let text = """
    server/Sources/*/Main.swift, server/testdata/{a,b}.txt, server/Tests/<target>/, scripts/$name.sh,
    server/Sources/DebugInfo/…, server/.build/debug/crashcart, ~/projects/other/scripts/run.sh,
    https://example.com/server/x, github.com/at-least/crashcart/internal/db, observer/x, a/b/c, server /x
    """
  #expect(names(pathPointers(in: Array(text.utf8))) == [])
}

@Test func aDocumentInCapitalsIsAPointer() {
  let text =
    "README.md, (DESIGN.md), THIRD_PARTY_NOTICES.md and NO_SUCH.md; not server/SPEC.md, a.md, Readme.md"
  #expect(
    names(documentPointers(in: Array(text.utf8))) == [
      "README.md", "DESIGN.md", "THIRD_PARTY_NOTICES.md", "NO_SUCH.md",
    ])
}

private let spec = """
  ## 9. Not in this server

  Tests: `notInSectionTen`.

  ## 10. Build order

  A stage names the tests that hold it, as `thisOneIsBeforeAnyList` is not.

  1. **The readers.** Merge. Depends on 0. Tests: the recorded answers, `swift test`, `aReaderIsBounded`,
     `Store.write`, `start`, `aSecondLineIsRead` and `-gz=zstd`; `tsc
     --noEmit` runs, then `aKotlinTestIsFound`.
  2. **The gate.** Its `notATestName` checks.
     Depends on 1. Tests: a planted case of each, `noSuchTestIsWritten`.

  ## 11. After

  Tests: `afterSectionTen`.
  """

@Test func theTestsSectionTenNamesAreRead() {
  #expect(
    names(testPointers(in: spec)) == [
      "aReaderIsBounded", "aSecondLineIsRead", "aKotlinTestIsFound", "noSuchTestIsWritten",
    ])
  #expect(testPointers(in: spec).map(\.line) == [9, 10, 11, 13])
}

/// What the planted repository's SPEC names of a stage not built yet: the check's own list empties as stages are
/// built, and these stand whatever it holds.
private let planted: [Unbuilt] = [
  ("server/later-tests", "stage 99, a later stage"),
  ("aLaterStageIsTested", "stage 99, a later stage"),
]

private func danglingPointers(_ files: [RepositoryFile]) -> [Finding] {
  danglingPointers(files, unbuilt: planted)
}

/// A repository whose texts point only at what exists, each text the check must read among them.
private func repository() -> [RepositoryFile] {
  let texts = pointerTextsRead.filter { $0 != specPath }.map {
    RepositoryFile(path: $0, text: "// see README.md and scripts/release-build.sh\n")
  }
  let unbuilt = planted.map { "`\($0.pointer)`" }.joined(separator: ", ")
  let tests = [
    RepositoryFile(
      path: "server/Tests/DebugInfoTests/ReaderTests.swift",
      text:
        "@Test func aReaderIsBounded() {}\n  @Test(.enabled(if: isLab))\n  func aSecondLineIsRead() {}\n"
    ),
    RepositoryFile(
      path: "sdk/android/src/test/java/crashcart/sdk/QueueTest.kt",
      text: "class QueueTest {\n    @Test\n    fun aKotlinTestIsFound() {}\n}\n"),
    RepositoryFile(
      path: "server/Gate/Tests/GateChecksTests/GateTests.swift",
      text: "@Test func noSuchTestIsWritten() {}\n"),
  ]
  return texts + tests + [
    RepositoryFile(path: specPath, text: spec + "\n## 10. More\n\nTests: \(unbuilt).\n")
  ]
}

@Test func textsThatPointAtWhatExistsPass() {
  #expect(danglingPointers(repository()) == [])
}

@Test func aDanglingPathDocumentAndTestAreRefused() {
  let files =
    repository().map {
      // a test's planted source is no test
      $0.path.hasSuffix("GateTests.swift")
        ? RepositoryFile(path: $0.path, text: "let planted = \"\($0.text)\"") : $0
    } + [
      RepositoryFile(
        path: "RUNBOOK.md", text: "first\nrun scripts/no-such.sh, then read OPERATIONS.md\n"),
      RepositoryFile(path: "deploy/unit.service", text: "ExecStart=server/Sources/Gone/Main.swift"),
      RepositoryFile(path: "Makefile", text: "linux:\n\tscripts/no-such-build.sh\n"),
      RepositoryFile(
        path: "server/Sources/Domain/Ids.swift",
        text:
          "let path = \"internal/gone\"\n  // as internal/gone/ids.go did\n/// See NOWHERE.md.\n"),
      RepositoryFile(path: "sdk/android/src/main/A.kt", text: "// internal/gone"),
      RepositoryFile(path: "server/testdata/src/A.swift", text: "// internal/gone"),
      RepositoryFile(path: "docs/notes.md", text: "internal/gone"),
    ]
  #expect(
    danglingPointers(files) == [
      Finding(
        place: "server/SPEC.md:13",
        message:
          "names the test noSuchTestIsWritten, which does not exist: name a test function as it is "
          + "written (a Swift `@Test func` under server/Tests, server/Gate/Tests or sdk/swift/Tests, a Kotlin "
          + "`fun` under sdk/android/src/test), or write the test"),
      Finding(
        place: "RUNBOOK.md:2",
        message:
          "names the path scripts/no-such.sh, which does not exist: correct the path, or the text if what "
          + "it named is gone"),
      Finding(
        place: "RUNBOOK.md:2",
        message:
          "names the document OPERATIONS.md, which does not exist: name a document of the repository's "
          + "root, or server/SPEC.md by its path"),
      Finding(
        place: "deploy/unit.service:1",
        message:
          "names the path server/Sources/Gone/Main.swift, which does not exist: correct the path, or the "
          + "text if what it named is gone"),
      Finding(
        place: "Makefile:2",
        message:
          "names the path scripts/no-such-build.sh, which does not exist: correct the path, or the text if "
          + "what it named is gone"),
      Finding(
        place: "server/Sources/Domain/Ids.swift:2",
        message:
          "names the path internal/gone/ids.go, which does not exist: correct the path, or the text if "
          + "what it named is gone"),
      Finding(
        place: "server/Sources/Domain/Ids.swift:3",
        message:
          "names the document NOWHERE.md, which does not exist: name a document of the repository's root, "
          + "or server/SPEC.md by its path"),
    ])
}

@Test func anotherRepositorysPathIsNoDanglingPointer() throws {
  let external = try #require(externalPaths.first)
  let files =
    repository() + [RepositoryFile(path: "DESIGN.md", text: "its \(external.path) says how")]
  #expect(danglingPointers(files) == [])
}

@Test func whatAStageNotBuiltYetIsLetNameLeavesTheListOnceItExists() {
  let built = RepositoryFile(path: "server/later-tests/package.json", text: "{}")
  #expect(
    danglingPointers(repository() + [built]).map(\.message) == [
      "server/later-tests is let dangle until stage 99, a later stage and exists now: remove it from notYetBuilt in "
        + "server/Gate/Sources/GateChecks/Pointers.swift"
    ])
  let test = RepositoryFile(
    path: "server/Tests/AcceptanceTests/LaterTests.swift",
    text: "@Test func aLaterStageIsTested() {}")
  #expect(
    danglingPointers(repository() + [test]).map(\.message) == [
      "aLaterStageIsTested is let dangle until stage 99, a later stage and exists now: remove it from "
        + "notYetBuilt in server/Gate/Sources/GateChecks/Pointers.swift"
    ])
  let unnamed = repository().map {
    $0.path == specPath ? RepositoryFile(path: specPath, text: spec) : $0
  }
  #expect(
    danglingPointers(unnamed).first?.message
      == "server/later-tests is let dangle until stage 99, a later stage and no text names it: remove it from "
      + "notYetBuilt in server/Gate/Sources/GateChecks/Pointers.swift")
  #expect(danglingPointers(unnamed).count == planted.count)
}

@Test func theCheckOfPointersSaysWhatItDidNotRead() {
  let files = repository().filter { $0.path != "deploy/crashcart.service" }
  #expect(danglingPointers(files).map(\.place) == ["deploy/crashcart.service"])
  let noTests = repository().map {
    $0.path == specPath
      ? RepositoryFile(path: specPath, text: $0.text.replacing("## 10. ", with: "## 12. ")) : $0
  }
  #expect(danglingPointers(noTests).first?.place == specPath)
  #expect(
    danglingPointers(noTests).first?.message.hasPrefix(
      "names no test in a `Tests:` list under `## 10. `")
      == true)
}
