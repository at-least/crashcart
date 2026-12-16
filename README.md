# crashcart

Agents write this project entirely. It is fully optimized for agent vibe
coding and debugging.

This README is the only file written for people. Everything else — code,
comments, DESIGN.md, RUNBOOK.md, server/SPEC.md — is written for agents: whatever code can
express is code, and comments hold only what code cannot express.

## What it is

After each release of an iOS or Android app, crashcart compares it with the
releases before and opens a finding for whatever got worse: a new crash, a
crash that came back, a higher error or crash rate. An error the app logs (a
failed request, a purchase that did not go through) is grouped by where it was
logged and judged as a crash is, as most bugs end no process. Once a day it also opens
one, a few at a time, for a crash that no finding names yet, an older one
included, so an app just connected gives an agent work from its first day. An agent reads the finding, fixes the code and names the fix
commit. crashcart closes the finding only after a release brings that commit
and the problem stays away. crashcart itself tells no one and has no page to
open: it is built for an agent run each day that also calls the `attention`
tool, which answers what no agent can act on (the findings that wait on a
person, the server's notices and the week's dismissals), and tells the person in
its own report; a person can ask an agent for it at any time.

The code is at github.com/at-least/crashcart, under the MIT License.

Apps carry crashcart's own SDK (`sdk/android`, `sdk/swift`), which sends the
platform's own reports of a crash, a hang or a kill (Android's exit records,
iOS's MetricKit), the app's log lines, and each error it logs with where it was
logged. No SDK, service or wire format of
Sentry's is used; the open-source code crashcart's symbolication is ported
from is listed in THIRD_PARTY_NOTICES.md.

## How it fits together

```
a deploy ────► verification (the new release vs the ones before)
                    │ enough evidence, or its deadline
                    ▼
                verdict ── pass / regressed / inconclusive
                    │ regressed
                    ▼
                finding ──► an agent reads the brief, fixes the code,
                    ▲         names the fix commit
                    │ the problem stayed away
                    └──── the release holding the fix commit is deployed
```

```
apps (crashcart SDK)          ──reports, log lines──────┐
                                                        ├──► crashcart ──► SQLite, files
an app's release step (curl)  ──symbol files, commits──┘
```

## Running it

`gate test --all` is the whole gate: it runs every step its system can, and a
run that passes names those it left to the other system, Linux or macOS. `gate` is
OneGate's command (github.com/at-least/OneGate, whose README installs it), which
builds and runs this repository's Gate/. It needs:

- For the server's gate: Swift 6 and swift-format (on Linux, swift.org's
  6.4.3 toolchain, installed by swiftly, has both), and on Linux zlib's
  headers (Debian's zlib1g-dev), which the build links; a sqlite3 CLI
  (Debian's sqlite3; macOS has one), which runs RUNBOOK.md's queries; its first
  build fetches the server's packages, so it needs the network.
- For the end-to-end test of the Android SDK, part of the server's gate on
  Linux: Java, the Android SDK (with its command-line tools) and NDK at
  $ANDROID_HOME, and KVM: e2e/android/emulator.sh fetches the emulator and an
  API 34 system image once and starts an emulator of the machine's
  architecture.
- For the Kotlin SDK's gate, on Linux: Java, and the Android SDK at
  $ANDROID_HOME with the platform sdk/android/build.gradle's compileSdk names.
  detekt's configuration and the compiler's warnings are OneGate's. Its first
  run fetches ktfmt and detekt, so it needs the network.
- For the Swift SDK's gate, on macOS: Xcode, and xcodegen for the iOS app's
  end-to-end test.

It runs these in this order. It stops at the first format, build or rule check
that fails; a failing test lets the other tests run, and the last line names
every step that failed:

0. OneGate's standard (the layout by swift-format and, on Linux, ktfmt; every
   Swift target's settings), then Gate's own tests.
1. On Linux, ShellCheck over the scripts of server/testdata. Then the server's (server/): the checks of server/SPEC.md section
   7 and of the repository's texts and build files (Gate), its build
   with warnings as errors, its tests.
2. On Linux the Kotlin SDK's: detekt, the compiler with its warnings as errors, and the
   SDK's tests. On macOS the Swift SDK's: its build as an app takes it, and its
   tests.

A pass is recorded for the tree of the files and the machine's system: `gate test --all`
on a tree that already passed says so and runs nothing. `gate test`, before each
commit, runs every check and only the test steps that have not passed for the files
they read, and records no pass of the tree. `gate test --all` runs on GitHub's
machines, Linux and macOS, at each push to main (.github/workflows/gate.yml), and by
hand before a release. `gate passed` says whether a commit passed on both systems,
from the notes those runs push on it.

`gate format` rewrites the layout of the Swift and, on Linux, the Kotlin.
`gate generate` writes the generated code anew: the API's from
sdk/swift/Schema/v1, and the tombstone's when its inputs changed.

`gate linux` builds the server's binary, for a Debian 13 server, and starts it once;
`gate release-check` also runs it alone in a bare Debian 13 container.

Deployment and operations are RUNBOOK.md, an app's setup DESIGN.md, and the
server's design server/SPEC.md. All three are for agents.
