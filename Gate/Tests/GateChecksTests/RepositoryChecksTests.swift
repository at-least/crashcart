import Testing

@testable import GateChecks

// A mark of whose decision a sentence is and the other name of a symbol file are written in pieces here, so this file
// holds neither.
private let who = "own" + "er"
private let otherName = "deb" + "ug fi" + "le"

@Test func aMarkOfWhoseDecisionASentenceIsIsRefused() {
  let marked = [
    "the rule (\(who) 2026-01-02) stays", "plain words", "*\(who)*: keep it", "(\(who))",
    "(\(who), 2026)", "(\(who)'s choice)", "the \(who)'s decision", "kept (us" + "er 2026-11-28)",
    "the \(who) of a row, and a user (2026)",
  ].joined(separator: "\n")
  let files = [
    RepositoryFile(path: "docs/a.md", text: marked),
    RepositoryFile(path: "b.swift", text: "// (\(who.uppercased()))"),
    RepositoryFile(path: "notYetAdded.md", text: "(\(who))", isCommitted: false),
    RepositoryFile(path: "THIRD_PARTY_NOTICES.md", text: "(\(who))"),
    RepositoryFile(path: "x/testdata/recorded.md", text: "(\(who))"),
    RepositoryFile(path: "data.txt", text: "(\(who))"),
    RepositoryFile(path: "deploy/unit.service", text: "# (\(who))"),
  ]
  let findings = ownerMarks(files)
  #expect(
    findings.map(\.place) == [
      "docs/a.md:1", "docs/a.md:3", "docs/a.md:4", "docs/a.md:5", "docs/a.md:6", "docs/a.md:7",
      "docs/a.md:8", "b.swift:1", "deploy/unit.service:1",
    ])
  #expect(
    findings.first?.message
      == "holds \"(\(who) 2026\", a mark of whose decision a sentence is: remove the mark and keep the sentence's "
      + "reason, since a test named for the behavior holds it")
}

@Test func theCheckOfMarksReadsCommittedTextOrSaysItReadNone() {
  let unread = [RepositoryFile(path: "a.md", text: "words", isCommitted: false)]
  #expect(ownerMarks(unread).map(\.place) == ["git ls-files"])
}

/// A hundred files the check of a symbol file's name reads.
private func repositoryWithOneName() -> [RepositoryFile] {
  (0..<100).map { RepositoryFile(path: "filler/\($0).md", text: "a symbol file\n") }
}

@Test func theOtherNameOfASymbolFileIsRefused() {
  let said = [
    "upload the \(otherName) first", "func upload" + "Deb" + "ugFi" + "les() {}",
    "a debug id stays",
    "// the app's deb" + "ug", "// fi" + "le is uploaded", "DEB" + "UG_FI" + "LE=1",
    "debugging a profile",
  ].joined(separator: "\n")
  let files =
    repositoryWithOneName() + [
      RepositoryFile(path: "sdk/a.kt", text: said),
      RepositoryFile(path: "notYetAdded.yml", text: "# \(otherName)", isCommitted: false),
      RepositoryFile(path: "x/testdata/recorded.md", text: otherName),
      RepositoryFile(path: "THIRD_PARTY_NOTICES.md", text: otherName),
      RepositoryFile(path: "symbols.bin", text: otherName),
    ]
  let findings = otherSymbolFileNames(files)
  #expect(
    findings.map(\.place) == [
      "sdk/a.kt:1", "sdk/a.kt:2", "sdk/a.kt:4", "sdk/a.kt:6", "notYetAdded.yml:1",
    ]
  )
  #expect(
    findings.first?.message
      == "says \"\(otherName)\": say symbol file, as the setup, the help and the upload route do, since one "
      + "thing has one name")
  #expect(
    findings.dropFirst(2).first?.message.hasPrefix("says \"deb" + "ug\n// fi" + "le\"") == true)
}

@Test func theOtherNameOfASymbolFileOverADocCommentsLinesIsRefused() {
  let said = "/// the app's deb" + "ug\n/// fi" + "les are uploaded"
  let files = repositoryWithOneName() + [RepositoryFile(path: "sdk/A.swift", text: said)]
  #expect(otherSymbolFileNames(files).map(\.place) == ["sdk/A.swift:1"])
}

@Test func theCheckOfASymbolFilesNameSaysItReadsTooLittle() {
  #expect(otherSymbolFileNames(repositoryWithOneName()) == [])
  #expect(
    otherSymbolFileNames(Array(repositoryWithOneName().dropFirst())).map(\.place) == [
      "git ls-files"
    ])
}

@Test func aPortedSwiftFileTheNoticesDoNotNameIsRefused() {
  let header = "// Copyright (c) 2015 The Authors. BSD-3-Clause \(portMark)\nlet x = 1\n"
  let notices = """
    | upstream | `server/Sources/CxxDemangle/*.swift`, `server/Tests/CxxDemangleTests/{Tables,Cases}.swift` |
    | other | `server/Sources/DebugInfo/Arch.swift` and parts of `server/Sources/DebugInfo/{MachO,ELF}.swift` |
    """
  let ported = [
    "server/Sources/CxxDemangle/Parser+Types.swift", "server/Tests/CxxDemangleTests/Cases.swift",
    "server/Sources/DebugInfo/Arch.swift", "server/Sources/DebugInfo/ELF.swift",
    "server/Sources/DebugInfo/Planted.swift", "sdk/swift/Sources/VigilSDK/Planted.swift",
  ]
  let files =
    [
      RepositoryFile(path: "THIRD_PARTY_NOTICES.md", text: notices),
      RepositoryFile(path: "server/Sources/DebugInfo/Own.swift", text: "// vigil's own\n"),
      RepositoryFile(path: "server/testdata/src/Recorded.swift", text: header),
    ] + ported.map { RepositoryFile(path: $0, text: header) }
  let findings = unnoticedPorts(files)
  #expect(
    findings.map(\.place) == [
      "server/Sources/DebugInfo/Planted.swift:1", "sdk/swift/Sources/VigilSDK/Planted.swift:1",
    ])
  #expect(
    findings.first?.message
      == "says it is ported and THIRD_PARTY_NOTICES.md does not name it: add "
      + "`server/Sources/DebugInfo/Planted.swift` to its upstream's row there")
}

@Test func theCheckOfTheNoticesSaysItReadNone() {
  let own = RepositoryFile(path: "server/Sources/Domain/Own.swift", text: "// vigil's own\n")
  #expect(unnoticedPorts([own]).map(\.place) == ["THIRD_PARTY_NOTICES.md"])
  let notices = RepositoryFile(path: "THIRD_PARTY_NOTICES.md", text: "")
  #expect(unnoticedPorts([own, notices]).map(\.place) == ["git ls-files"])
}

@Test func aFixtureThatNamesAnAccountIsRefused() {
  let files = [
    RepositoryFile(
      path: "server/testdata/app.dSYM",
      bytes: [0, 0xFF] + Array("/home/shared/a.c\0/home/ada/b.c\0".utf8),
      isCommitted: true),
    RepositoryFile(
      path: "internal/x/testdata/names.o", text: "/Users/Shared/x /Users/grace.h/app/main.c"),
    RepositoryFile(path: "e2e/testdata/log.txt", text: "claude-home-linus_t-projects"),
    RepositoryFile(path: "e2e/testdata/clean.txt", text: "/home/shared/x and /home/ alone, -home-"),
    RepositoryFile(path: "server/Sources/Own.swift", text: "/home/ada/b.c"),
  ]
  let findings = accountsInFixtures(files)
  #expect(
    findings.map(\.place) == [
      "server/testdata/app.dSYM", "internal/x/testdata/names.o", "e2e/testdata/log.txt",
    ])
  #expect(
    findings.map(\.message) == [
      "holds the path /home/ada, which names an account: build it from a path that names none",
      "holds the path /Users/grace.h, which names an account: build it from a path that names none",
      "holds the path -home-linus_t, which names an account: build it from a path that names none",
    ])
  #expect(
    accountsInFixtures([RepositoryFile(path: "a.md", text: "")]).map(\.place) == ["git ls-files"])
}

/// Each build file the check of Sentry's must read, holding nothing of it.
private func cleanBuildFiles() -> [RepositoryFile] {
  buildFilesRead.map { RepositoryFile(path: $0, text: "// swift-tools-version: 6.2\n") }
}

@Test func aBuildFileThatNamesSentryIsRefused() {
  let files =
    cleanBuildFiles() + [
      RepositoryFile(
        path: "e2e/ios/Package.swift",
        text:
          "let p = 1\n.package(url: \"https://github.com/getsentry/sentry-cocoa\", from: \"8.0.0\")"
      ),
      RepositoryFile(path: "e2e/android/lib/build.gradle", text: "id 'io.Sentry.android.gradle'"),
      RepositoryFile(path: "e2e/ios/Package.resolved", text: "\"identity\" : \"sentry-cocoa\""),
      RepositoryFile(path: "server/Sources/DebugInfo/Arch.swift", text: "// Copyright Sentry"),
      RepositoryFile(path: "server/testdata/src/Package.swift", text: "// sentry"),
    ]
  let findings = sentryInBuildFiles(files)
  #expect(
    findings.map(\.place) == [
      "e2e/ios/Package.swift:2", "e2e/android/lib/build.gradle:1",
      "e2e/ios/Package.resolved:1",
    ])
  #expect(
    findings.first?.message
      == "names sentry: remove the line, since no SDK, service or wire format of Sentry's is used, in an app, in "
      + "CI or here")
}

@Test func theCheckOfSentrysSaysWhichBuildFileItDidNotRead() {
  #expect(sentryInBuildFiles(cleanBuildFiles()) == [])
  let files = cleanBuildFiles().filter { $0.path != "e2e/android/app/build.gradle" }
  #expect(sentryInBuildFiles(files).map(\.place) == ["e2e/android/app/build.gradle"])
}

private let gradle = """
  plugins {
      id 'com.android.library'
      id 'org.jetbrains.kotlin.plugin.serialization'
  }

  dependencies {
      // the SDK's one dependency
      implementation 'org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0'
      testImplementation 'junit:junit:4.13.2'
  }

  kotlin {
  }
  """

@Test func theAndroidSDKTakesKotlinsSerializationAlone() {
  #expect(gradleDependencies(gradle, path: "build.gradle") == [])
  let serialization =
    "    implementation 'org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0'\n"
  let withOkHttp = gradle.replacing(
    serialization, with: serialization + "    implementation 'com.squareup.okhttp3:okhttp:4.12.0'\n"
  )
  #expect(
    gradleDependencies(withOkHttp, path: "build.gradle") == [
      Finding(
        place: "build.gradle:9",
        message:
          "takes `implementation 'com.squareup.okhttp3:okhttp:4.12.0'`: remove it, since an app gets the "
          + "SDK with no dependency but kotlinx-serialization-json")
    ])
  let api = gradle.replacing("    implementation 'org", with: "    api 'org")
  #expect(
    gradleDependencies(api, path: "build.gradle").map(\.place) == [
      "build.gradle:8", "build.gradle",
    ])
  let withoutIt = gradle.replacing(serialization, with: "")
  #expect(
    gradleDependencies(withoutIt, path: "build.gradle").map(\.message) == [
      "takes kotlinx-serialization-json 0 times, want once: the SDK encodes its batches with it"
    ])
}

@Test func aSecondDependenciesBlockIsRead() {
  let second =
    gradle + "\n\ndependencies {\n    implementation('com.squareup.okhttp3:okhttp:4.12.0') {\n"
    + "        exclude group: 'org.jetbrains.kotlin'\n    }\n}\n"
  #expect(
    gradleDependencies(second, path: "build.gradle").map(\.message) == [
      "takes `implementation('com.squareup.okhttp3:okhttp:4.12.0') {`: remove it, since an app gets the SDK "
        + "with no dependency but kotlinx-serialization-json"
    ])
  #expect(gradleDependencies(second, path: "build.gradle").map(\.place) == ["build.gradle:16"])
  let oneLine = gradle + "\ndependencies { implementation 'com.squareup.okhttp3:okhttp:4.12.0' }\n"
  #expect(gradleDependencies(oneLine, path: "build.gradle").map(\.place) == ["build.gradle:14"])
}

@Test func aPluginAppliedInAnotherSpellingIsRead() {
  #expect(
    gradleDependencies(
      gradle.replacing("id 'com.android.library'", with: "id(\"com.android.library\")"),
      path: "build.gradle") == [])
  let applied = gradle + "\napply plugin: 'com.google.gms.google-services'\n"
  #expect(
    gradleDependencies(applied, path: "build.gradle").map(\.message) == [
      "applies the plugins id 'com.android.library', id 'org.jetbrains.kotlin.plugin.serialization', "
        + "apply plugin: 'com.google.gms.google-services', want com.android.library then "
        + "org.jetbrains.kotlin.plugin.serialization alone: a plugin is a dependency of the app's build"
    ])
  let parenthesized = gradle.replacing(
    "    id 'org.jetbrains", with: "    id('com.google.gms.google-services')\n    id 'org.jetbrains"
  )
  #expect(gradleDependencies(parenthesized, path: "build.gradle").count == 1)
}

@Test func theAndroidSDKAppliesItsTwoPluginsAlone() {
  let third = gradle.replacing(
    "    id 'org.jetbrains", with: "    id 'com.google.gms.google-services'\n    id 'org.jetbrains")
  #expect(
    gradleDependencies(third, path: "build.gradle").map(\.message) == [
      "applies the plugins id 'com.android.library', id 'com.google.gms.google-services', "
        + "id 'org.jetbrains.kotlin.plugin.serialization', want com.android.library then "
        + "org.jetbrains.kotlin.plugin.serialization alone: a plugin is a dependency of the app's build"
    ])
  let noBlock = gradle.replacing("dependencies {", with: "deps {")
  #expect(gradleDependencies(noBlock, path: "build.gradle").map(\.place) == ["build.gradle"])
}

private let sdkManifest = """
  // swift-tools-version: 6.2
  import PackageDescription

  let package = Package(
    name: "VigilSDK",
    targets: [
      .target(name: "VigilWire", path: "sdk/swift/Sources/VigilWire"),
      .target(name: "VigilSDK", dependencies: ["VigilWire"]),
      .testTarget(name: "VigilSDKTests", dependencies: ["VigilSDK", "VigilWire"]),
    ]
  )
  """

@Test func theSwiftSDKTakesNoPackage() {
  #expect(swiftSDKManifest(sdkManifest, .root) == [])
  let withPackage = sdkManifest.replacing(
    "  targets: [",
    with:
      "  dependencies: [\n    .package(url: \"https://example.com/lib.git\", from: \"1.0.0\")\n  ],\n  targets: ["
  )
  #expect(
    swiftSDKManifest(withPackage, .root) == [
      Finding(
        place: "Package.swift:7",
        message:
          "names a package with .package(…): remove it, since an app gets the SDK with no dependency"
      )
    ])
  // the call with its type written out is the same call
  let spelledOut = withPackage.replacing(
    "    .package(url:", with: "    Package.Dependency.package(url:")
  #expect(spelledOut != withPackage)
  #expect(swiftSDKManifest(spelledOut, .root).map(\.place) == ["Package.swift:7"])
  // an empty list of dependencies is none
  let empty = sdkManifest.replacing(
    "path: \"sdk/swift/Sources/VigilWire\"", with: "dependencies: []")
  #expect(empty != sdkManifest)
  #expect(swiftSDKManifest(empty, .root) == [])
}

@Test func theSwiftSDKsTargetsAreTheWireAndTheSDK() {
  let third = sdkManifest.replacing(
    "    .testTarget(", with: "    .target(name: \"Extras\"),\n    .testTarget(")
  #expect(
    swiftSDKManifest(third, .root).map(\.message) == [
      "has the library targets [\"VigilWire\", \"VigilSDK\", \"Extras\"], want VigilWire then "
        + "VigilSDK alone: the batch's types, which the server takes too, and the SDK"
    ])
  let product = sdkManifest.replacing(
    "dependencies: [\"VigilWire\"]),",
    with: "dependencies: [\"VigilWire\", .product(name: \"Lib\", package: \"lib\")]),")
  #expect(
    swiftSDKManifest(product, .root).map(\.message) == [
      "VigilSDK depends on [\"VigilWire\", \"<not a string literal>\"], want nothing but "
        + "\"VigilWire\": an app gets the SDK with no dependency"
    ])
  let wireDepends = sdkManifest.replacing(
    "path: \"sdk/swift/Sources/VigilWire\"", with: "dependencies: [\"Other\"]")
  #expect(swiftSDKManifest(wireDepends, .root).map(\.place) == ["Package.swift"])
}

/// sdk/swift/Package.swift's manifest: the root's targets and the server's side of the API.
private let withServer = sdkManifest.replacing(
  "    .testTarget(",
  with:
    "    .target(name: \"VigilWireServer\", dependencies: [\"VigilWire\"]),\n    .testTarget("
)

@Test func theServersSideOfTheAPIIsInTheSDKsOwnPackageAlone() {
  #expect(withServer != sdkManifest)
  #expect(swiftSDKManifest(withServer, .sdk) == [])
  #expect(
    swiftSDKManifest(sdkManifest, .sdk).map(\.message) == [
      "has the library targets [\"VigilWire\", \"VigilSDK\"], want VigilWire, VigilSDK "
        + "then VigilWireServer alone: the batch's types, which the server takes too, the SDK, and the "
        + "server's side of the API, which OneRPC writes beside the types"
    ])
  #expect(
    swiftSDKManifest(withServer, .root).map(\.message) == [
      "has the library targets [\"VigilWire\", \"VigilSDK\", \"VigilWireServer\"], want "
        + "VigilWire then VigilSDK alone: the batch's types, which the server takes too, and the SDK"
    ])
}

@Test func theSDKsBuildFilesAreRead() {
  let files = [
    RepositoryFile(path: "sdk/android/build.gradle", text: gradle),
    RepositoryFile(path: "Package.swift", text: sdkManifest),
    RepositoryFile(path: "sdk/swift/Package.swift", text: withServer),
  ]
  #expect(sdkDependencies(files) == [])
  #expect(
    sdkDependencies([]).map(\.place) == [
      "sdk/android/build.gradle", "Package.swift", "sdk/swift/Package.swift",
    ])
}

@Test func theGatesPackageTakesSwiftSyntaxOneRPCAndOneGateAlone() {
  let path = "Gate/Package.swift"
  let manifest = """
    let package = Package(
      name: "vigil-gate",
      dependencies: [
        .package(url: "\(gatePackages[0])", exact: "604.0.0"),
        .package(url: "\(gatePackages[1])", revision: "4d522d9"),
        .package(url: "\(gatePackages[2])", exact: "0.1.0"),
      ]
    )
    """
  #expect(gateDependencies([RepositoryFile(path: path, text: manifest)]) == [])
  let third = manifest.replacing(
    "    .package(url: \"\(gatePackages[0])",
    with:
      "    .package(url: \"https://example.com/lib.git\", from: \"1.0.0\"),\n    .package(url: \"\(gatePackages[0])"
  )
  #expect(
    gateDependencies([RepositoryFile(path: path, text: third)]) == [
      Finding(
        place: "\(path):4",
        message:
          "takes the package https://example.com/lib.git: remove it, since the gate takes "
          + "\(gatePackages.joined(separator: " and ")) alone and is otherwise its own code")
    ])
  let none = RepositoryFile(path: path, text: "let package = Package(name: \"vigil-gate\")")
  #expect(gateDependencies([none]).map(\.place) == [path, path, path])
  #expect(gateDependencies([]).map(\.place) == [path])
}
