# crashcart

server/SPEC.md is the server's design and DESIGN.md an app's setup, both for agents; README.md is for people. This file
holds only what the global CLAUDE.md asks of every repo.

## On macOS

`ask-mini` and `ask-lab` find the repo's session by its folder (`~/projects/crashcart`) and open one when none is
open. Only this is done on the mini; the server (`server/`, built on lab with swift.org's toolchain by
`scripts/server-gate.sh`), the Android SDK
and its end-to-end test (`make test`, on lab's emulator) stay on lab:

- The Swift SDK's acceptance and end-to-end tests: `scripts/server-gate.sh` on the mini builds AcceptanceTests with
  CrashcartSDK (macOS alone), and `theIOSAppsReleaseStepAndLaunchReachTheServer` needs xcodegen (Homebrew) and uses the
  checkout's own simulator `crashcart-<checkout folder>`, which it creates when missing.
- The Swift SDK: `scripts/swift-gate.sh` (swift-format, `swift build` at the root, `swift test` in `sdk/swift`; the root
  `Package.swift` is what an app takes the SDK by, so a change to either is built there before a version is tagged).
  `scripts/swift-format.sh format` rewrites the SDK's formatting.
- The reference answers of Apple's tools, which the server's `swift test` reads on any machine:
  `server/testdata/debuginfo/record-atos.sh` (atos; after a fixture is rebuilt or `record-llvm-symbolizer.sh` ran on
  lab) and `server/testdata/swiftdemangle/record-swift-demangle.sh` (swift-demangle; when the port moves to another
  Swift tag).
- The Mach-O fixtures of `server/testdata/debuginfo`: `src/names/build-macho.sh <out dir>` (names.dSYM),
  `src/swift/build.sh <out dir>` (SwiftApp.dSYM's DWARF file and SwiftAppNoDebug) and `src/swift-shapes/build.sh <out
  dir>` (SwiftShapes.dSYM's DWARF file), run from a path that names no account; the scripts print the debug ids the
  tests name.

From lab: `ask-mini crashcart "<message>"`; the mini answers with `ask-lab` (global CLAUDE.md, Tools).
