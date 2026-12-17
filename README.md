# crashcart

Agents write this project entirely. It is fully optimized for agent vibe
coding and debugging.

This README is the only file written for people. Everything else — code,
comments, DESIGN.md, RUNBOOK.md, server/SPEC.md — is written for agents: whatever code can
express is code, and comments hold only what code cannot express.

## What it is

crashcart tells a coding agent what a project's apps and servers did in
production, so it can find what broke, fix it, see whether the fix held and see
where to improve next. Only agents read it: you open a Claude Code session, and
its agent pulls from crashcart through MCP or the CLI. crashcart pushes
nothing, runs no agent of its own and has no page.

A project is one codebase: its iOS and Android apps and its servers, however
many machines they run on, all report to one crashcart. Apps carry crashcart's
own SDK (`sdk/android`, `sdk/swift`), which sends the platform's own reports
of a crash, a hang or a kill (Android's exit records, iOS's MetricKit), the
app's log lines, each error it logs with where it was logged, and operations: a
named piece of work (a purchase, a sign-in) with its outcome and duration.
Servers carry crashcart's server SDK (`sdk/server`), which takes their log lines
and the spans of each request on the same wire, and a request an app makes
carries its trace, so the app's failure and the server's lines of that request
read as one.

It aims for enough to judge, not every record: normal traffic is sampled where
it starts, at a rate crashcart sets, while a problem (a crash, an error, a
failed or too slow operation) is always sent with the lines that led to it.
That keeps a whole cluster in one SQLite file.

After each release crashcart compares it with the releases before and opens a
finding for whatever got worse: a new or returning crash or error, a higher
crash, error or failure rate, an operation that got slower or is used less.
Once a day it also opens a few for problems no finding names yet, so a project
just connected gives an agent work from its first day. An agent reads the
finding, fixes the code and names the fix commit; crashcart closes the finding
only after a release brings that commit and the problem stays away.

The code is at github.com/at-least/crashcart, under the MIT License. No SDK,
service or wire format of Sentry's is used; the open-source code crashcart's
symbolication is ported from is listed in THIRD_PARTY_NOTICES.md.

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
apps (crashcart SDK)           ──sampled records, every problem──┐
servers (crashcart SDK)        ──sampled traces, every problem───┼──► crashcart ──► SQLite, files
release and deploy steps       ──symbol files, commits───────────┘        ▲
                                                                          │ status, findings, briefs, queries
                                               an agent in a Claude Code session (MCP or the CLI)
```

The SPEC (server/SPEC.md) is the design both of these come from, including the
parts its build order has not reached yet.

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
