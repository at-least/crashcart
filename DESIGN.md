# vigil

For agents. vigil is a post-deploy verifier for iOS and Android apps: after every deploy it answers "did this
release break anything", and hands each answer to a coding agent as a unit of work. Its one reader is an agent
in a Claude Code session the developer opens, which pulls through the tools, `vigil status` first; vigil tells
no person anything by itself.

server/SPEC.md is the server's design: the concepts and their names, the API, the data, the rules and why each is what
it is. This file holds what is beside the server: how an app is set up to send what the rules read, and what the
platforms were seen to do. A constant's value, a route or a flag is read in code, never here; when this file and the
code disagree, the code is right and this file is the bug.

No SDK, service or wire format of Sentry's is used, in an app, in CI or here (the open-source code symbolication is
ported from is in THIRD_PARTY_NOTICES.md).

## An app's setup

An agent configuring an app follows this; `vigil-admin project create` prints the calls with the project's key.

- The app starts vigil's SDK once, first thing at launch. It takes the SDK at a tag of this repository
  (`v<major>.<minor>.<patch>`, one tag for both platforms), fetched by git and pinned in the app's repository:
  `sdk/android`, a Gradle source dependency `vigil:vigil-sdk:<tag>` (how is in its build.gradle), and
  `sdk/swift`, a Swift package which the root Package.swift exposes as a remote package.
- The release step runs in the job that builds a release, from the checkout it was built from: each symbol file, then
  the release (`e2e/android/release.sh` is a whole one). `version` and `build` are what the SDK reads from the build; a
  second spelling is a release nothing reports. Its `service` is the platform's, `ios` or `android`, as each app's
  SDK sends under its platform's name.
- The release step registers the release with the commits the build holds, its own first: the commit is what reported
  data cannot carry, and fixes are matched by it. A shallow checkout leaves the range unknown.
- An error the app caught and cannot recover from is logged at `error` (or `fatal`): a request that failed for good,
  a purchase or a save that did not go through, a response it could not decode. vigil groups it by where it was
  logged and judges it as a crash, so an agent gets a finding of it; a condition the app handles as designed (the
  user offline, a cancel) is under the service's threshold (`error` unless `vigil service set` sets another), a line
  alone, or it opens findings no fix can close. The message names
  what failed and why, never an id or the user's data: the title quotes its first line, and the group is the site's
  whatever the message.
- A logger of the app's own that calls `Vigil.log` makes every error its own site unless it passes the caller's
  site on. In Swift it takes `fileID: String = #fileID, function: String = #function, line: Int = #line` and forwards
  the three to `Vigil.log`. In Kotlin the site is the caller's stack, the logger's frame first, so nothing is
  forwarded: the logger and its caller are both frames of the site.
- A piece of work the user waits on (a purchase, a sign-in, a sync) is a `Vigil.operation(name)`, ended once with
  `ok` or `failed(reason)` on every path, a thrown one too: one never ended is a failure at the next launch. Its name
  is a fixed word, never an id or a path, as each name is counted apart. Each request it makes carries its
  `traceparent` and `tracestate` as headers, so a server's lines and spans of that request are its trace.
- vigil takes the platform's report as correct and runs nothing beside it, and it reaches as far back as the
  platform's own reporting: a collector of its own for an older system is not one a project this size keeps stable.

### Android

- Symbol files: `app/build/outputs/mapping/release/mapping.txt`, and each unstripped library under
  `app/build/intermediates/merged_native_libs/release/`, for an app that has any.
- An app adds nothing to its build for vigil: R8 names each build itself (seen with R8 9.4.14). A uuid a Gradle
  task writes into an asset was rejected for that. R8 rules with `-renamesourcefileattribute` remove the map id, and
  the app's Java crashes then find no mapping.
- A process has one state summary (`setProcessStateSummary`), where the SDK plants the release: an app that sets its
  own loses the release of its exit records.

### iOS

- Symbol files: `DEBUG_INFORMATION_FORMAT = dwarf-with-dsym` for Release, and each file under the archive's
  `dSYMs/*.dSYM/Contents/Resources/DWARF/`. A vendor's binary framework may ship no dSYM, and is found at a crash only.
- The name of the app's build configuration decides whether its launches count: the doc comment of `Vigil`
  (sdk/swift) says which names do.
- MetricKit needs a device: a simulator delivers no payload (what was measured is in server/SPEC.md section 2).
