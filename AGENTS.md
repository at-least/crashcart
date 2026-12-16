# crashcart

server/SPEC.md is the server's design and DESIGN.md an app's setup, both for agents; README.md is for people. This file
holds only what the maintainer's global ~/.claude/CLAUDE.md asks of every repo. lab (Debian 13) and the mini (a Mac) are
the maintainer's two machines: on others, read Linux and macOS.

## The gate's runs

README.md (Running it) says what runs the gate, when and where. What failed on GitHub's machines, with the run's address,
is a note on the commit: `git fetch origin '+refs/notes/*:refs/notes/*' && git notes --ref=gate-failed show <commit>`;
`gh run view <id> --log-failed` has the rest. A change that needs the Mac's word before it is on main has it from
`gate test` on the mini.

## On macOS

What an agent runs by hand is done on lab, but for this, which is the mini's alone:

- The Swift SDK's acceptance and end-to-end tests: `gate test` on the mini builds AcceptanceTests with
  CrashcartSDK (macOS alone), and `theIOSAppsReleaseStepAndLaunchReachTheServer` needs xcodegen (Homebrew) and runs in a
  simulator the gate makes for the run and deletes after it.
- The Swift SDK: `gate test` on the mini builds the root `Package.swift`, which an app takes the SDK by, and runs
  `sdk/swift`'s tests. `gate format` rewrites its layout.
- The reference answers of Apple's tools, which the server's `swift test` reads on any machine:
  `server/testdata/debuginfo/record-atos.sh` (atos; after a fixture is rebuilt or `record-llvm-symbolizer.sh` ran on
  lab) and `server/testdata/swiftdemangle/record-swift-demangle.sh` (swift-demangle; when the port moves to another
  Swift tag).
- The Mach-O fixtures of `server/testdata/debuginfo`: `src/names/build-macho.sh <out dir>` (names.dSYM),
  `src/swift/build.sh <out dir>` (SwiftApp.dSYM's DWARF file and SwiftAppNoDebug) and `src/swift-shapes/build.sh <out
  dir>` (SwiftShapes.dSYM's DWARF file), run from a path that names no account; the scripts print the debug ids the
  tests name.

From lab: `ask-mini crashcart "<message>"`; the mini answers with `ask-lab` (the global ~/.claude/CLAUDE.md, Tools).
