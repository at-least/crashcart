# crashcart server: the specification

For agents. This is the design the server in server/ is built from. Once a part is built, its code is the spec
for what code can say (a constant's value, a route, a column); this file keeps what code cannot: what crashcart is
for, what the outside fixes, the concepts and their names, why each rule and threshold is what it is, and what makes
each known mistake impossible. When this file and the built code disagree, one of them is a bug, and the change that
settles it corrects both. "The Go server" in it is the first crashcart, which this one replaces; its code is not in this
repository.

## 1. What crashcart is for

iOS and Android apps tell crashcart what happened in production. They send their platform's own crash, hang and exit
reports through crashcart's SDK, with the app's log lines. CI registers each release with its commits and uploads its
symbol files. A release becomes a **deploy** when enough production installs report it, and crashcart then compares
it with the releases before. Whatever got worse becomes a **finding**: a new or returning crash, a higher error or
crash rate. A crash that has kept hitting users for a week becomes a finding too. A coding agent, run daily, takes the
open findings, reads each one's brief, fixes the code and names the fix commit. crashcart closes a finding only on
evidence: a deploy that holds the fix commit, followed by a window in which the problem did not come back. A person
is told only what no agent can act on: an escalation, a finding no agent took within a day, or a fix that never
shipped.

crashcart supports iOS and Android apps, nothing else: no servers, no OpenTelemetry, no scheduled jobs' check-ins, no
health checks. It is one process and one SQLite file on one machine, for one owner who debugs their own apps.

## 2. What the outside fixes

None of these can be redesigned; the design takes them as they are.

- **Android**: `ApplicationExitInfo` (API 30+) is read by a later launch. Its fields: reason, status, importance, pss,
  rss, timestamp, description, pid, and the trace stream (an ANR's text dump; a native crash's tombstone protobuf from
  API 31, from a buffer other apps' crashes overwrite, so it can be absent). Before Android 11 there are no records. A
  record holds no Java stack, so the SDK's uncaught-exception handler keeps one. A record names no app version, so the
  SDK plants the release with `setProcessStateSummary`, capped at 128 bytes. The reason is not what tells a crash or a
  hang: Android kills a crashed process for something else while its crash dialog shows (`REASON_EXCESSIVE_RESOURCE_USAGE`, on API
  34's emulator), and an ANR stopped by the user leaves `REASON_USER_REQUESTED` with the dump; a record with a kept Java stack is a crash, one with a thread dump
  a hang. R8 writes `r8-map-id-<id>` as the source file of every class it processes; `-renamesourcefileattribute`
  removes it. Play's testing tracks and production install the same build.
- **iOS**: MetricKit hands `MXDiagnosticPayload` to an in-app subscriber as `jsonRepresentation()`, whose times name
  no time zone. A device (iPhone SE, iOS 26.5.2) delivered a crash diagnostic within 10 s of the next launch; a
  simulator (iOS 27.2) delivered nothing in 105 s. A 12 s block of the device's main thread brought no hang diagnostic
  in 120 s, and no metric payload has been seen. A frame is a binary's UUID and an offset; a payload
  says which binary a frame is in, not whose it is. MetricKit cuts a deep crashed thread to its 7 innermost and 20
  outermost frames with no marker (seen on iOS 26.5.2), so a stack overflow arrives as 27 frames whose fault address lies
  in the thread's stack guard; an optimized unbounded recursion may arrive as a `cpuExceptionDiagnostic` instead, which
  crashcart does not read. TestFlight and the App Store run the same binary.
- **Symbol files and the tools' answers**: R8's `mapping.txt` with its `# pg_map_id` header (ProGuard's mapping has no
  id); a dSYM's DWARF file found by LC_UUID; an unstripped ELF library found by its GNU build id. A name is right when
  R8's retrace, the NDK's llvm-symbolizer, c++filt, atos or swift-demangle gives it; their answers are recorded in the
  testdata by the scripts beside it.
- **The tombstone schema**: Android's `tombstone.proto` (platform/system/core/debuggerd/proto), at Android 14's
  release tag, under Apache 2.0 (THIRD_PARTY_NOTICES.md names it).
- **Telegram's Bot API**: sendMessage, getMe, and a 403 when a chat blocks or removes the bot.
- **Stores**: nobody knows the moment a store releases a build, and a rollout can be staged or halted.
- **The box**: one Debian 13 machine, systemd with a watchdog, Caddy in front for TLS, one disk under
  /var/lib/crashcart. Old app builds stay on phones for months.

## 3. Concepts and names

One name per concept, in code, SQL, CLI and JSON alike.

| Name | Meaning |
|---|---|
| project | one app, iOS or Android; it has ingest keys. There is no project kind |
| release | (project, version, build): what the SDK reads from the build and the release step registers |
| registration | CI's record of a release's commits, sent by the release step; never a deploy |
| install | one copy of an app on one device, a random UUID the SDK keeps; never an account |
| launch | one start of the app's process with the SDK started in it; a **session** is a launch |
| line | one log line an install wrote through the SDK |
| report | one platform report: an Android exit record or a MetricKit diagnostic, stored as the platform wrote it |
| error | a report that is a crash or a hang; a kill is a report, not an error, and a crashed session when the user could see the process (6.2) |
| group | the errors with one fingerprint in a project |
| unsymbolicated error | an error read while a symbol file its deciding frames need was missing or unreadable: it joins no group and is counted for its release (6.2) |
| deploy | a release whose `production` launches came from `LiveInstalls` installs, its testers' included, with its commit range |
| verification | the judging of a deploy, in one to four **rounds** |
| round | one window of a deploy's verification, over sessions, ending in a verdict: pass, regressed or inconclusive. The first begins at the deploy, a later one when the release's installs have grown tenfold since the verdict before (6.4) |
| finding | one thing to do, with its subject, state, evidence and log |
| symbol-less binary | a binary of the app's own that a person declared, by its file name in a project, to have no symbol file and never get one (a vendor's library); its frames are read as a platform's are (6.2) |
| setup gap | a release step's missing part (a registration, a symbol file); computed when read, never stored |
| brief | a finding rendered for an agent: Markdown, bounded, deterministic |
| symbol file | what a release step uploads so frames resolve: an R8 mapping, a dSYM's DWARF file, an unstripped ELF library; found by the debug id inside it |
| credential | an ingest key (a project's) or an API token (scope `ci` or `agent`) |

A finding's subject and state are enums, so a state that cannot occur cannot be written:

```swift
enum FindingSubject: Codable, Hashable {   // what a recurrence must match
  case group(id: GroupID, rule: GroupRule) // GroupRule: newError, errorReturned, errorRate, ongoing
  case crashRate                           // the project's sessions
}
enum FindingState: Codable {
  case open
  case fixed(commit: CommitSHA, declaredAt: Timestamp, by: TokenName)
  case verified(byDeploy: DeployID, at: Timestamp)
  case dismissed(reason: String, by: TokenName, at: Timestamp)
}
enum FindingEvidence: Codable {           // what opened it
  case regression(Regression, deploy: DeployID, sessions: Int) // a deploy's look
  case ongoing(Ongoing)                    // the daily pass: the group's week
}
enum FindingLogEntry: Codable {
  case opened(Evidence), openedOngoing(Ongoing), note(String), moved(FindingState), escalated(String),
    recurred(Evidence, deploy: DeployID), told(PersonReason, unsettled: [UnsettledFix]),
    untold(PersonReason, unsettled: [UnsettledFix])
}
enum PersonReason: String, Codable, CaseIterable { case escalated, waiting, staleFix }
```

A transition is one pure function, `next(_ state:, _ event:, now:) throws(Refusal) -> FindingState`. Each refusal
(`fix` of a commit already deployed, `reopen` of a finding not dismissed) is a case of `Refusal`, worded once at the API.
Every subject is verified by a deploy, so no finding verifies itself.

## 4. The data

SQLite through OneDB, which carries its own SQLite. A row's columns are read by name into the type the place asks for,
an id, a time or a plain enum by its raw value (`SQLiteRow.raw`, which refuses a value the type does not hold) and any
other value of ours by its Codable JSON (`SQLiteRow.json`; written through `OneRPCWire.encoder`, declared `JSONTEXT`, so
hazard 7's test tells it from text). Times are `Timestamp`, Int64 microseconds, so a nanosecond `Date` never meets a
microsecond column. The schema is version 1, its statements in Schema.swift run in one write with
`PRAGMA user_version = 1`, by `init` alone; every other command refuses a file of another version, 0 being a file
crashcart did not make. No database is in use before
the switch, so version 1 is edited in place until then. Every command closes the database before it ends
(`Store.close`), which leaves every write in the file itself and no `-wal` beside it.

- `projects(id, slug UNIQUE)`, `ingest_keys(key, project_id, created_at)` (`key list` names the newest),
  `api_tokens(name, hash, scope, created_at)`
- `releases(id, project_id, version, build, registered_at NULL, commits JSON NULL, debug_ids JSON, app_binaries JSON NULL, installs)`,
  `UNIQUE(project_id, version, build)`. `debug_ids` holds every debug id of the app's own the release named, with its
  kind and, when a report's frame said it, its binary's file name (`binaryName`, which a declaration of a symbol-less
  binary takes): the launch's (the iOS executable's UUID, the R8 map id) and those its reports' frames named in the app's own
  binaries (an embedded framework listed in `platform.ios.appBinaries`, an NDK library inside the APK, under `/data/app/`).
  System libraries are never the app's: a report names a dozen beside its own, and no upload can answer them.
  `app_binaries JSON NULL` is the binaries a production launch of the release listed (`platform.ios.appBinaries`), recorded
  once: a diagnostic of the release is grouped by them whichever build's launch sends it.
- `release_installs(release_id, install)`: a release's distinct production installs, the first `maxCountedInstalls`
  (10,000) of them, and `releases.installs` their count, written with each row, so no batch counts rows. `install` is
  the first 8 bytes of the SHA-256 of the release's id and the install's, as an integer: it tells a new install from
  one seen before, and it names no install and links none across releases, so it may be kept past `keptDays`, as it
  must be (an install counted again after a sweep would be growth that never was, or deploy a release twice). A row
  takes about 15 bytes, so a release at most some 150 KB. It is never swept.
- `deploys(id, release_id, at, previous_id NULL, range JSON, round_from, verification JSON, earlier_verdicts JSON)`,
  where `range` is `known([CommitSHA])` or `unknown(reason)`. `verification` is the newest round's: `watching(nextLookAt)`
  or `decided(Verdict, Evidence)`; `round_from` is when that round began, the deploy's own time for the first; and
  `earlier_verdicts` is the verdicts of the rounds before it, oldest first, each with its evidence.
- `batches(project_id, batch_id, received_at)`, primary key (project_id, batch_id): a batch is stored once.
- `reports(id, project_id, release_id, install_id, received_at, kind, dedupe_key UNIQUE, blob_key NULL,
  symbolication JSON, next_try_at NULL, group_id NULL, launch JSON)`. `launch` is what the launch that sent it said of where it ran
  (whether it counts, its OS version and device model, the app's binaries on iOS: those the report's own release
  recorded, else the sending launch's `platform.ios.appBinaries`), which grouping and the counts read beside the body. `kind` is `androidExit` or `metricKitDiagnostic`. `dedupe_key` is (install,
  pid, timestamp) for an exit record and the payload's hash for a diagnostic. `symbolication` is `waiting`,
  `done(Resolved)` (the worker read the report: its outcome, and its error's exceptions with their frames, each
  frame saying what its symbol file named), `raw(Unresolved)` (the body is no report the server reads, or its file is
  gone) or `failed(FailedRead)` (a file it needs could not be read: which, the attempts, and when it is read again,
  which `next_try_at` repeats, written with it, so the queue's query reads a plain index and parses no JSON); the table is the
  symbolication queue.
- `groups(id, project_id, fingerprint, title, first_release_id, UNIQUE(project_id, fingerprint))`, `first_release_id`
  the release of its first production report, which new_error reads: the fingerprint is the SHA-256 of
  the outcome and each exception's type with its innermost 5 deciding frames (function names, or the binary's file
  name and offset where none names one; no lines); the title the first exception and its message's first line.
- Counts, written in the transaction that stores what they count: `session_minutes(project, release, minute,
  sessions, crashed)`, `error_minutes(group, release, minute, count)`, `group_releases(group, release, events)`,
  `unsymbolicated_minutes(release, minute, missing JSON, count)` (the unsymbolicated errors, by the sorted symbol
  files each lacked),
  `group_installs(group, hour, install)` capped at `InstallsPerHour`, `group_shares(group, dimension, value, count)`
  over `os_version` and `device_model`.
- `lines(project, release, install_id, from, to, received_at, blob_key)`: `from` and `to` are the client's times,
  which the window reads; `received_at` is the batch's arrival, which dated its file and which the sweep reads
- `findings(id, project_id, subject JSON, state JSON, escalation JSON NULL, opened_at, evidence JSON)`, `evidence` a
  `FindingEvidence` (the deploy whose look opened it with the regression it found, or the ongoing week), `escalation`
  its reason and time while a person is asked, and
  `finding_log(id, finding_id, at, author, entry JSON)`: one log, so who moved a finding with which words is one read.
- `symbol_files(project_id, debug_id, kind, blob_key, uploaded_at)`, primary key (project_id, kind, debug_id)
- `notifications(id, finding_id, reason, chat, due_at, sent_at NULL)`, one row per chat, `chats(chat, last_delivered_at
  NULL, last_refused_at NULL)`
- `tool_days(day, tool, token, calls)`: how often each agent tool is called.
- `symbolless_binaries(project_id, name, reason, declared_at)`, primary key (project_id, name): the declared
  symbol-less binaries, with why a person declared each
- `kept_installs(project, day, install)`

Bodies are files under `BLOB_DIR` (default `blobs/` beside `DATABASE_PATH`): a report's body, a batch's lines, a
symbol file. A row names its body by `blob_key`. A body is written to a temporary file and renamed over its key, so a
crash never leaves a short body that reads as whole; a write that fails deletes its temporary file (a full disk
would stay full of a 500 MiB upload that never got its name), and `serve` deletes at its start those a kill left
under `symbols/` (`serve: interrupted uploads deleted`), where nothing else deletes; a dated body's goes with its
day. What crashcart creates is its user's and group's to read and no one else's: every command sets its umask to 027
at the entry (the admin commands run outside the unit and its `UMask=`) and sets the database, its `-wal` and `-shm`
to 0640 when it opens them, so a file made readable by all is private from the next command on. The database holds
the ingest keys, the tokens' hashes and users' lines. A dated body's key is `<dir>/<project>/YYYY/MM/DD/HH/…`, so the
sweep deletes a day as one directory, which also takes a body nothing names.

## 5. The surfaces

### 5.1 The SDK and its API

The SDK's surface is the same on both platforms: `Crashcart.start(url, key)` (Android also takes `context`), first
thing at launch, and `Crashcart.log(severity, message)` with four severities: info, warn, error, fatal. It brings
no dependency that pulls further libraries into an app, since it serves other apps too (a Connect client once brought
okhttp, moshi, coroutines, ktor-http and kotlin-reflect into one); the one allowed is Kotlin's own serialization
(kotlinx-serialization-json, which depends only on the Kotlin standard library, and its compiler plugin at the app's
Kotlin version, 2.2 or later, which kotlinx-serialization-json 1.9.0 and the plugin need; the
generated file and each of the SDK's files that names `kotlin.time.Instant` opt into `kotlin.time.ExperimentalTime`
themselves, so an app's build sets nothing). An app takes it at a tag of this repository (`v<major>.<minor>.<patch>`,
one tag for both platforms). `start` never fails the app: a disk failure stops recording for the launch with one line
(Android `System.err`, iOS `os.Logger`); a line logged before `start` is dropped with one line; a failed send is
reported once per failure streak. What the device does never fails the app; one mistake in the app's own code
does, at its first run: a second `start` ends the app (Android throws IllegalStateException, iOS traps), since a second
recorder on the queue would seal the first's lines and count a second session. Only a disk that cannot be written stops recording: an `install_id` file that cannot
be read as a lowercase UUID (empty, cut, a directory in its place) is replaced by a new id on both platforms, said in
a `warn` line, `crashcart.install status=unreadable_id action=new_install`, since the server refuses a launch that
names none and stopping would stop every later launch. One process records, the app's own: an Android app's other
processes and an iOS app extension record nothing (below).

Every batch goes to `POST /v1/SendBatch`, the API's one method, with the ingest key as `Authorization: Bearer`,
answered 200 and the batch's `batchID`, or a status and the error shape, where 400 alone tells the SDK to drop the
batch. Android sends gzipped (`java.util.zip`); iOS sends plain, as Foundation has deflate and not the gzip frame. A batch is sealed on the device as the JSON it sends, and the
SDK deletes its oldest batches past the cap, so no batch is too large for ever: the Swift SDK before each send, the
Android SDK while crashcart cannot take them (a send failed, or waits out its backoff), so a launch's large exit
records all go when it can. The SDKs' cap and
ingest's body limit are one number, 5 MiB (`batchLimitBytes` in CrashcartWire), on the body as sent and as inflated; a
body past it is answered 400, since it will never fit, and the SDK drops it. The Swift SDK seals lines at 500 a batch, or sooner
before they pass half the limit, so long lines make more batches instead of one past it; a batch that would still pass
it (one line or one MetricKit payload past the limit) is never written, and a `warn` line of its own says what went.
A trim on either platform deletes log batches before starts and crash reports, oldest first within each, and says
what it deleted in one `warn` line of the same words on both, so one query reads both platforms' trims:
`crashcart.queue status=full dropped_lines=N dropped_payloads=M dropped_starts=K`, a payload being a MetricKit
payload on iOS and an exit record on Android. A `warn` line also says the lines a previous launch left unreadable (a
last line cut by a kill, a launch file it cannot decode). An iOS executable linked without an LC_UUID ends the app at `start`, as an Info.plist without
a version or a build does: no dSYM could be found for its frames.

- **One source.** The API is a OneRPC schema, sdk/swift/Schema/v1/Batches.swift, plain Swift no target compiles:
  `SendBatch`'s input and output, the types its fields hold, and the error shape (`ErrorBody`). Gate's
  GenerateAPI writes from it, with OneRPC at an exact tag and sdk/swift the root its paths follow from,
  `API.generated.swift` in CrashcartWire (the types and the client the Swift SDK calls; a target of
  sdk/swift/Package.swift and of the root Package.swift, so the SDK still takes nothing from outside, and the server
  takes sdk/swift by path for it), the server's `API.server.generated.swift` in CrashcartWireServer (`oneRPCAnswer` and
  the handler protocols, so a method the server does not handle does not compile; a target of sdk/swift/Package.swift
  alone, which HTTP alone takes, as no app needs it), and the Android SDK's `Api.generated.kt` (kotlinx.serialization
  types and the client, each `internal`, so an app that takes the SDK can name none of them). GenerateAPITests, in the
  gate's tests, fails while a generated file differs from what the schema generates. The wire format (JSON names, a
  missing or null key refused unless its field is `T?`, numbers, times) is OneRPC's and is tested in OneRPC on every
  shape it writes: no test here holds it, and no coder of it is written here.
- **The batch.** `batchID` and the launch's `installID` are lowercase UUIDs; `launch` holds `version` and `build` (two
  fields), `environment`, `osVersion`, `deviceModel`, and `platform`, which is `ios` or `android` with what that
  platform's builds alone have; `logs` is the lines, and `reports` what the platform kept of a process's end or a hang,
  each an `androidExit` or a `metricKitDiagnostic`. Ingest (`Ingest.plan`) refuses with 400 a batch whose ids are no
  UUIDs, an empty `version` or `build` (no release is named ""), an exit record's `traceBase64` that
  is no base64 or a number of its past Android's 32 bits, each naming its field's path; it skips a line of a severity
  it does not know, counted in the batch's journal line (`unreadable`); an `environment` other than `production` counts nothing; a key it does
  not know is ignored, so a later SDK's new field or list reaches an older server as nothing, never as a refusal. A
  batch without a field sdk/swift/Schema/v1 does not write `T?`, or of a platform or a report of no known kind, is a 400
  too, OneRPC's, which names the field; a body that is wrong as a whole, or that holds a fraction or a number past
  Int64 in an integer field, whose place Foundation's decoder does not give, has no field to name, and its answer no
  `source`.
- **The answer** to a stored batch, now or before, is 200 and its `batchID`. An SDK takes nothing else for stored: a 200
  without it is the answer of something in front of crashcart (Caddy gives an empty one where no route matches), which
  stored nothing, and the batch waits as after a 5xx. Deleting it would lose every report while one line of the
  Caddyfile is wrong.
- **A launch is a session.** The SDK seals a batch at `start` with `launchStart` true, whatever else the launch does;
  later batches of the launch have it false. The server counts a session when it first stores a production batch with
  `launchStart`, so a retry (same `batchID`) counts nothing.
  A process Android starts on its own is a launch like one the user starts, and a session: Android starts the top
  activity's process again, with the same intent, when the process died in native code before the activity was
  resumed and its death reached the activity manager before debuggerd's report of the crash did (API 34: `Start proc
  … for top-activity` a few milliseconds after `has died`, with no `Force finishing activity` between), so an app
  that crashes there is at times counted two sessions and two crashes for one tap, which is what its user saw.
- `platform.android.r8MapID` is left out for a build R8 did not process.
- A time is OneRPC's, `Date` in Swift and `Instant` in Kotlin, the milliseconds since the epoch on the wire (`at`).
  A time outside the years OneRPC takes is its 400, which names the field in `source` too, so the SDK drops the batch.
  `Timestamp` (Int64 microseconds) holds every time inside them.
- `payloadJSON` keeps MetricKit's bytes exactly as Apple wrote them; the server decodes only the fields it reads. A
  payload names its own app version and build, which are its release, whichever launch sent it.
- `traceBase64` is the exit record's trace stream as Android wrote it; only the server decodes a tombstone, so
  neither SDK carries a protobuf library. A native crash's tombstone carries more than its crash: debuggerd writes in
  the process's logcat tail (`log_buffers`), its open files' paths (`open_fds`), its command line and the memory beside
  each thread's registers (`memory_dump`), any of which may hold a user's data. Ingest drops those four before the
  body is written (Reports' `kept`), keeping the signal, the causes, the threads' stacks and registers, the mappings
  and the abort message; an ANR's text dump, every thread's stack, is kept as it came.
- A field is added, never renamed or retyped, and an added field is written `T?`, as the server refuses a batch that
  lacks any other: a release sends what it was built with for months.

The SDKs differ where the platforms do. Android reads `getHistoricalProcessExitReasons` at `start` on its own thread
and sends each record it has not sent, at once as it sends the launch's `start` (and trims past the cap), since an app
crashing at start never reaches the 30 s tick that seals and sends its lines; it plants `crashcart\n<version>\n<build>` as the process state summary; it
reads the R8 map id from a frame of its own code; its uncaught-exception handler keeps the `printStackTrace` text,
and the launch that reads the record of that pid puts it in, waiting a day for the record, since Android writes it a
moment after the process dies. Only an Android app's main process records: another of its processes
(a `:remote` service, WorkManager's or LeakCanary's, whose `Application.onCreate` calls `start` too) plants its release
and keeps an uncaught exception's stack in the main process's directory under its pid, which the main process's next
launch joins to Android's record of it, and drops its lines with one line; two processes on one queue would delete
each other's files and count two sessions a launch. Only an iOS app records, for the same reason: in an app extension
(a `.appex`, whose container is not the app's) `start` records nothing, said in one line, and its lines are dropped, said
once. iOS subscribes to MetricKit and sends each diagnostic payload; its environment is `debug` where the app's
build compiles the package with `DEBUG` set (the doc comment of `Crashcart` says which builds do), else `production`;
it sends its executable's LC_UUID and the bundle's binaries (`platform.ios.appBinaries`), since a payload names a
frame's binary but not whose it is. Android's debuggable build is `debug`, any other `production`.

What the Android SDK reads from the device or the app is read up to a bound, so no batch it seals passes the cap and
no read holds the app: a line's message, its stack included, is cut at 65,536 characters, and the launch's lines are
sealed once they pass 1 MiB as well as at 500 lines; a record's trace is read up to 2 MiB and left out past it (a cut
tombstone reads as nothing); a kept Java stack is cut at 131,072 characters, a record's description and process name
at 1,024, the launch's version, device model and OS version at 256; a summary past Android's 128 bytes is not planted,
and its records name no release; crashcart's error answer is read up to 64 KiB; a record's trace is read only for
a record not already queued, as Android returns its whole history at every launch; a record is known by its pid and
time, not by the newest time queued, which a clock once wrong ahead would leave hiding every later record. A batch past
the cap is never sealed, and a `warn` line counts those that went; one on the disk past it (an older SDK's) is deleted
unsent, its lines counted as a trim's are. A send HttpURLConnection refuses by throwing (a header with a line
break, a permission) is a failed send, said once a streak, and a URL that is none or not http's or https's fails no
`start`: every send waits; any other runtime exception on the SDK's thread (Android's, across IPC) stops recording for
the launch with one line, as a disk failure does. A sealed batch file the SDK cannot decode is deleted unsent, said in
a `crashcart.send status=refused` line; a launch or line file it cannot decode is read as nothing, counted in the next
launch's line. OneRPC decodes a file as it does a body, so one that lacks a field not written `T?` (an older SDK's) is
such a file.

### 5.2 CI

- `POST /api/v1/symbols?project=` with the symbol file as the body (at most 500 MiB: a length
  declared past it is refused before a byte is read, and a body is cut where it passes it) and a `ci` token. The server
  reads the id from the file (the R8 mapping's `# pg_map_id`, each Mach-O slice's LC_UUID in lower case, an ELF's
  whole GNU build id in lower-case hex, as a tombstone's frame names it), so a release step needs bash and curl and no
  crashcart command, and answers the ids it read. A mapping without `pg_map_id` is refused: nothing in the app would
  name it; so is a stripped binary, which names no line. The body is stored once per id, under
  `symbols/<project>/<kind>/<debug id>`, an upload of the same kind and id replacing it.
- `POST /api/v1/releases?project=&version=&build=` with the commits, newest first, as the body, one whole SHA (40 or
  64 hex digits) a line as `git log --format=%H -n 1000` prints them (LF or CRLF), a line of anything else refused: a
  registration. The step needs no previous release's name: a range starts after the previous deploy's newest commit,
  which must be among them. The
  release step sends it last, so a release whose symbol files were refused is not registered. It never makes a
  deploy, and CI never waits for a verdict.
- `project create` prints both curl calls and the SDK's start call.

### 5.3 The agents

An agent gets crashcart's answers, never its database: no SQL, no free text. Report text is client input, and whatever
an agent can run, a crafted message can ask it to run; so client text in any answer is fenced and marked untrusted.
What an agent needs and the brief lacks goes into the brief.

One rule holds for a client's or an agent's text on every surface (the brief, a tool's JSON answer,
Telegram): no character a terminal or an editor acts on rather than shows reaches it, each a question mark
in its place, by Unicode category (`isActingCharacter`: a control but tab and line feed, a format character such as a
bidirectional override or a zero-width one, a line or a paragraph separator), since an ingest key is in every app
binary and such a character reorders, hides or erases the words beside it. One function replaces them,
`withoutActingCharacters`, at each surface's one exit rather than field by field, so a new field cannot miss it: the
brief's fence, the encoder of every JSON answer (`encoded`, which also replaces the JSON escape of one, `\u001b`,
that a reader decoding the answer would print as the character), and Telegram's message.

- **One tool table** (the `Tools` target), read by both the CLI (`crashcart <tool> --<parameter> <value>`, with
  `CRASHCART_URL` and `CRASHCART_TOKEN`) and MCP (`POST /mcp`, an agent token), and the one function that answers a
  call serves both. MCP keeps numbers as written (a whole number read as Int64, another through Decimal) and trims
  arguments. The CLI prints the answer's body, and exits 2 for a refusal the call caused (a 4xx), 1 for the server's
  or the network's.
- **Work**: `findings [--all] [--cursor <id>]` lists what an agent can start now: open findings not escalated, and each
  project's setup item while it has a gap. A page holds 50 findings (`maxWorkRows`) by id; `about.cut` names the
  cursor of the next (the findings after that id), and the setup items come on the page that ends the findings. `brief --id`, `fix --id --commit` (refused for a commit a deployed
  release registered; the commit is required, a whole SHA, as MCP runs no git and a short one matches no registered
  commit), `note --id --text`, `dismiss --id --reason`,
  `reopen --id --reason`, `escalate --id --reason`. An id is a finding's number or `setup-<slug>`. A note's text and a verb's reason
  hold at most 16 KiB (`maxVerbTextBytes`, the tool table's, so the CLI and MCP refuse a longer one in the same words):
  a finding's brief shows its log. A verb is a POST whose arguments are its body,
  one JSON object as MCP's tools/call takes (the CLI sends it so; a query's arguments are the URL's query), since the
  HTTP parser answers a URL past its length with no words; it is
  counted in its own transaction; a refused one is counted after it.
- **The setup item** is `setup-<project slug>`. A gap is a production release's (one a production install sent; a
  batch of another environment names no debug id, as a debug build's binaries are not the release step's): a deploy with no registration, or
  a debug id of the app's own with no symbol file. Its brief lists each gap with the step that fills it, the project's name in the step's URL. A missing
  symbol file has two ways out, and the gap's step says both: the release step uploads the file, or, for a binary
  no symbol file exists for (a vendor's library shipped stripped), a person declares it symbol-less with the admin
  command the step writes out, the project's and the binary's names filled in (`declareCommand`; only for a native
  binary whose name a frame said and `isBinaryName` takes, so a name a client crafted writes no word of the step).
  A declared binary's ids are no gap, in every release, those that named them before the declaration too, as a gap
  is computed when read. An R8 mapping has no such way: the app's own mapping is always the release step's to
  upload. `fix`, `note`, `dismiss`, `reopen` and `escalate` refuse the setup item, saying it leaves the list when
  the missing file is uploaded, its binary declared or the registration arrives. Until then, the errors that need
  the file are unsymbolicated (6.2): they open no finding, and their release's deploy neither passes nor verifies a fix (6.4),
  which the `deploys` tool says with their count and the files.
- **The brief** is a `Brief` value (the `Brief` decision target) built from values and rendered to Markdown, at most
  64 KiB (`maxBriefBytes`), the same bytes for the same data (no time relative to now, no locale). Its sections:
  Verdict (the look's or the daily pass's numbers), Suspect commits (the deploy's range), Group (title, first
  release, events by release), Related groups (others first seen in its first release), Earlier findings (of its
  group or the crash rate), Crashes by group (the deployed release's), What its events ran on, Samples (the group's
  first read report and its two newest, each with its install's last 15 lines in the 10 minutes before the report
  arrived: a report's own time is the client's, and only an exit record has one), Missing (the release step's gaps of
  the releases it names, and what was cut), Notes (the log), Next. The brief tool answers it as the body
  (`text/markdown`), which MCP hands the model and the CLI prints; its refusals keep the one error shape. Every text a
  client or an agent wrote (titles, messages, frames, versions, devices, debug ids, lines, notes, reasons) is cut
  by bytes and stands only inside a fence marked `untrusted`, its backticks made apostrophes and every
  acting character a question mark (above), so a quote is no longer than its cut, and it can close no fence and
  write no heading or instruction of the brief's; a list past 10 rows shows 10, the group's newest releases. To fit, the rendering keeps fewer samples,
  frames, lines and notes in steps down to a floor every list and text of which is cut by count and bytes, and Missing
  says what was cut. `brief --id setup-<slug>` lists the setup item's gaps with their steps (the words `Setup`'s
  `Gap.step` holds for the findings tool too) and, under a missing symbol file, the ids of the newest 3 reports
  (`maxLackingReports`) with a kept body one of whose frames lacked it, each read with `event --id`: an unsymbolicated
  error is in no group, so no query lists it, and the brief is where whoever fills the gap finds the bodies 6.3 keeps
  (no `events` parameter for them: the brief knows which they are). Each rule's golden file is server/testdata/brief/<rule>.md, rewritten
  by `RECORD_BRIEFS=1` on BriefTests.
- **Six queries** with typed, closed parameters: `projects`, `groups`, `timeline` (a group's events, or a project's
  sessions and crashed sessions, by hour), `events` (a group's reports, newest first, each with whether its body is
  kept; or with `--unsymbolicated` in place of `--group` the project's unsymbolicated errors, each with the files it
  lacked as it was read, so whoever fills a gap finds their bodies), `deploys`, `logs` (`--install` reads one install's lines). A query exists only where the brief
  cannot know the window. `groups` and `timeline` count by whole minutes (installs by whole hours); `events` pages by
  `before_id`, `logs` by `from_ms` and `skip` (the lines at that time already shown). Every answer has an `about` envelope: `no_data` for empty (zeros read as a quiet hour), a
  refusal for a window past retention, where a partial window starts, and what cut an answer. A window is
  `from_ms`/`to_ms`, the last 24 hours when left out, echoed in `about`; `deploys` alone refuses no window and calls
  none partial, as a deploy's row holds its verdict and evidence and is never swept, and it answers the project's
  newest deploy whatever the window, so the deploy a finding names is always one the tool shows; client text is a field named `untrusted_…`.
- `event --id`: the client's body beside its resolved frames, cut to fit, with `truncated: true` when cut. An event's
  id is its report's.
- `attention`: what waits on a person, for the agent a person asks (5.4).
- **One error shape** everywhere, App Store Connect's: `errors[]` of status, `code`, title, detail, `source.parameter`,
  and `meta.retry_after_seconds` in the body, since MCP hands a model the body alone. `code` is an enum:
  `PARAMETER_ERROR.INVALID|ILLEGAL|REQUIRED|OUT_OF_RETENTION`, `NOT_AUTHORIZED`, `FORBIDDEN_ERROR`, `NOT_FOUND`,
  `METHOD_NOT_ALLOWED`, `STATE_ERROR`, `GONE`, `UNSUPPORTED_MEDIA_TYPE`, `UNEXPECTED_ERROR`, `SERVICE_UNAVAILABLE`,
  `QUERY_TIMEOUT` (never retried unchanged), `BUSY` (retried after its time). Its privacy thresholds and noise are not
  taken: they would hide what debugging needs.
- Agent reads run on the pool's read-only connections, each interrupted past `queryTimeLimit` (10 s) and answered
  `QUERY_TIMEOUT` (504; the CLI exits 1, as the call was no mistake); a reader in WAL mode never waits on the writer,
  so a read answers `BUSY` (503, retry after 10 s) only when other reads held every reader for that whole time and it
  never ran (the lever's `crowded`). The interrupt is held on a Store of the test's own, and the answer through the entry
  points by `DATABASE_FAILS_WHILE`'s `late` (5.5), since a read that really runs 10 s is no test.
- **Every tool call is counted**, refused ones too: a journal line (tool, token, duration, outcome) and a `tool_days`
  count, in the call's own transaction for a verb that writes, and in one of its own after a query, whose read runs
  on the read-only pool. `crashcart-admin tool-calls` prints each tool's calls over the last 30 days, so a query
  nobody calls is found and removed, its answer moved into the brief if a brief needs it.

### 5.4 The person

- **No page.** A person reads crashcart through an agent, as they read everything else of it: the `attention` tool
  answers what a page would show, and the server serves no HTML, signs no one in and keeps no session (`GET /` is a
  404 of the one error shape). Configuration is the CLI and the environment. What a person would read of one finding
  (its facts, its state, its log) is its brief.
- **The `attention` tool** (an agent token and no parameter; of 5.3's table, so the CLI and MCP answer it alike)
  answers three lists:
  - `needs`: each finding with a standing reason, by id, with its project, rule, group, its group's title
    (`untrusted_title`), its state and its reasons: `escalated` (with the agent's words, `untrusted_words`),
    `waiting`, `staleFix` (with `unsettled`, `unsettledFixWords`' sentence), each with `since_ms`, when its occasion
    began.
  - `notices`: what no finding holds, so no agent has it as work, decided from values by `standingNotices` (the
    `Findings` target) and each worded in its `detail`: `telegramOff` (serve runs without
    Telegram's settings, so no finding reaches a person who asked nothing), `chatRefuses` (a chat Telegram refuses, of those
    `TELEGRAM_CHAT_IDS` still names: its last refusal is newer than its last delivery), `reportsWaiting` (reports
    waiting over 10 minutes, `backlogStaleAfter`), `reportsFailed` (reports whose read failed), `unsymbolicated` (a
    project's unsymbolicated errors of the last week, with the files they lacked, once they are as many as open an
    ongoing finding, 6.5), `noSignal` (nothing ever arrived for a project), `staleSignal` (nothing for 24 hours,
    `signalStaleAfter`) and `noDeploy` (a project sends, and no release of it became a deploy). A release step's
    gaps are not among them: they are the setup item's, which `findings` lists.
  - `dismissed`: the findings dismissed in the last 7 days (`dismissedDays`), newest first, each with its reason
    (`untrusted_reason`), who dismissed it and when, so a person can review agents' dismissals; `reopen` undoes one.

  `about.no_data` is true when all three are empty: nothing waits on a person. `needs` and `dismissed` each stop at
  50 (`maxWorkRows`), and `about.cut` then says of how many. A client's or an agent's text is a field named
  `untrusted_…`, with no acting character (5.3's rule): the agent that reads the answer to a person reads it as data,
  as it reads a brief's fences.
- A `HEAD` of any path is answered as its `GET` without the body, so an uptime probe that sends one reads the
  status a GET would and writes no `api: refused` line.
- **Telegram** is what reaches a person who asked nothing, as there is no page. It is on with `TELEGRAM_BOT_TOKEN` and
  `TELEGRAM_CHAT_IDS`; one without the other, or a value that cannot be read, stops `serve`, so a mistake is never
  taken for off. With neither, `serve` runs without it: the `telegram: off` line at start and the attention tool's
  notice `telegramOff` say so, and the person pass logs each reason due as `untold(reason)` in place of `told`, which
  queues nothing. So no unsent message piles up, and Telegram turned on later never tells at once, each in a message of
  its own, of every finding that has waited for months: those stay in the attention tool's `needs`, and one message to
  each chat says how many they are and that they are there (`telling`, the `Findings` target). It is queued as any other
  is: the first person pass with Telegram on logs each reason left untold that still stands as `told` (`told together`),
  which holds the once, and queues its notification to each chat; a chat's due notifications of such reasons are claimed
  together, sent as one message that counts their findings as they stand at that send, and end together.
  A reason left untold that does not stand at the start (a stale fix a deploy watches) is counted when it stands again.
  What begins to stand from then is told on its own. A notification left unsent when Telegram went off is deleted (`telegram: dropped`), as an outage's
  messages would else be sent months later, and its reason, if it still stands, logged as `untold` unless another chat
  took it. So is one queued for a chat since taken out of `TELEGRAM_CHAT_IDS`, at the first person pass without the
  chat, one line counting them (`telegram: dropped for chats taken out`): a message goes only to a chat the settings name
  now. Its reason is left as `told` while a chat still set is to take it, too; one that no chat took and that waits for no chat still set is
  logged as `untold` and so counted, in the same pass, to the chats now set.
  It sends three reasons: `escalated`, `waiting` (open past `AgentWait`), `staleFix` (fixed past `FixStaleAfter`, no deploy having
  verified or reopened it, and none that registered the commit still watching). The attention tool's `needs` and Telegram read one list of reasons, so they never disagree. A person is told once
  an occasion of a reason (an escalation, a time the finding became open, a fix declared): the person pass logs
  `told(reason)` on the finding, which holds the once, and queues one notification a chat, in place of one of the same reason still unsent there
  (an escalation made again before its message is sent is one message). A
  notification is claimed in a transaction (due again a minute later, at most 5 messages a tick) and sent outside any, at least
  once; its reason is read again at the claim, and one that no longer stands (the finding moved: an escalation ended, a
  fix declared or deployed, a dismissal) is deleted unsent (`telegram: passed`), as a person told of a reason that has
  passed is asked to act on nothing; a 403 (the chat blocked or removed the bot) or a 400 (Telegram refuses the chat or the message) ends it as the
  chat's refusal, as sending it again changes nothing; any other failure leaves it, and the tick's other sends, to the
  claim's end, so a Telegram that does not answer (a call is given 10 s) holds no tick past the watchdog. Each chat keeps its last delivery and last
  refusal; the attention tool names a chat whose last refusal is newer than its last delivery. At start serve asks getMe: a token
  Telegram refuses (401, 404) stops it, as nothing would be delivered; no answer is journaled. The message names the
  finding, its project, subject and reason, and quotes an escalation's words cut at 1,000 UTF-16 units (Telegram
  counts 4,096 of them), with no `parse_mode`. `TELEGRAM_API_URL` is https, or http to 127.0.0.1 alone. The token is in the Bot API's URL, so no journal line names the URL.

### 5.5 Server admin

`crashcart-admin` runs the `crashcart` binary with the service's settings and user: `init` (makes the database and
the blob directory, once, at install, and refuses a `DATABASE_PATH` that holds a file; no other command makes either,
so a path written wrong is refused and never served as an empty database), `serve`, `project create|delete
<slug>` (delete takes its rows, files and keys; a project's and a token's name is a lower-case letter, then lower-case
letters, digits and hyphens, 64 at most, `isName`, since it stands bare in a URL's query, in `setup-<slug>` and in the
commands the brief and `project create` print), `key create|list|revoke` (`list` prints how to send with the newest
key), `token create <name> [--scope ci|agent]|list|revoke` (a token is shown once), `binary declare <project> <name> --reason
<text>|list <project>|undeclare <project> <name>` (a symbol-less binary, 6.2: the name is the binary's file name as
the setup gap shows it, `isBinaryName`: ASCII letters, digits and `._+-`; the reason holds `maxVerbTextBytes`; no
tool and no token declares, as it changes what every later crash of the project is grouped by; the table's row holds
the reason and the time, and `serve`, which sees the table change within a tick, journals `binary: declared` and
`binary: undeclared`, since an admin command is another process whose output no journal keeps; a change made while
serve is stopped is journaled by systemd-run's own line alone), `tool-calls`, `version` (the commit the binary was built from, `-dirty` after it when the checkout had changes; the
manifest hands the build's `CRASHCART_VERSION` to the one C target, `CVersion`, as a macro, and any other build says `dev`), `help`.
Built with swift-argument-parser; a mistake is answered in the command's own words with exit 2, and an unknown project
is named. A setting a command cannot work with is refused before it does anything, exit 2, in words that name the
setting, its value and the fix, never a library's error alone: a `DATABASE_PATH` whose directory does not exist or
cannot be written, that is a directory, a file the user cannot write, no database or no file at all (but for
`init`); a `BLOB_DIR` that does not exist (but for `init`, which makes it) or takes no file (every command writes and
deletes one file there, so a batch never meets it first as a 500); a
`LISTEN_ADDR` that is not `<host>:<port>` split at its last colon (an IPv6 host stands in brackets), whose port is
past 65535, where another process listens or whose host is none of the machine's (HTTP hands the entry a
`ListenFailure`, so NIO's errors stay in HTTP); one of Telegram's two settings without the other, chat ids that are no whole numbers, or a `TELEGRAM_API_URL` that is neither https nor http to 127.0.0.1, with Telegram off too (5.4); a `PUBLIC_URL` that is no http or https URL with a host. It reads `DATABASE_PATH`, `BLOB_DIR`, `CLOCK_FILE` (the acceptance tests' lever on time, a
path: every crashcart process's clock stands at the instant the file holds, in microseconds since the epoch,
until the test writes another, so a restart is a later hour or day and nothing a test counts on in one second, minute
or hour depends on the machine's speed; a file that holds none is refused; never set on the box), `WORKER_OFF` (`1` runs serve without its symbolication worker, so
what it stores waits for the next start whatever the machine's speed; never set on the box),
`DATABASE_FAILS_WHILE` (an absolute path: while a file is there every write of a process's database fails, and every
read too unless the file's text is `writes`; with the text `late` nothing fails, and a read with a time limit is
answered as one that ran past it; with `crowded` the same, as one no reader was free for; with `held <n>` nothing fails, and each write after the process's first n waits
until its pass is stopped; so a test sees a running server's database fail, time out, wait and answer again; never
set on the box),
`LISTEN_ADDR` (default 127.0.0.1:9003; port 0 takes a free one, which the
journal's `serve: listening` line names), `PUBLIC_URL` (which `project create` prints the SDK's and CI's calls
with), `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_IDS` (whole numbers apart by commas), `TELEGRAM_API_URL` (default
`https://api.telegram.org`; the tests' fake Bot API) and `NOTIFY_SOCKET` (systemd's: `READY=1` once serve listens,
`WATCHDOG=1` after each tick's passes, which `WatchdogSec` waits for). `/health` answers `ok` with the backlog (reports waiting, and failed reads), and 503 with the reason in the journal when the
database does not answer: it reads the backlog in a write transaction that writes nothing, since a reader's snapshot
answers beside a writer that fails, and ingest needs the writer; so it waits while a long write holds the writer. Each refusal and decision is one JSON journal line (`ingest: refused` with the `project` once its key named one, `ingest: old format refused`, `api: refused` with the `token`'s name once it was read and the `project` the request named,
`verdict`, `ongoing`, `sweep`, `told`, `told together`, `untold`, `telegram: sent`, `telegram: passed`, `telegram: dropped`, `telegram: dropped for chats taken out`; `serve: caught up` once the start's passes ran), so a run can be explained from the journal. Every line on stdout is JSON with `time`
(UTC to the millisecond, `2026-12-11T07:27:18.123Z`, so the lines of one second keep their order), `level` and `msg`;
a line the journal does not take (a full disk, a reader gone) is dropped, and serve ignores SIGPIPE, so no write of
a line ends the server: the server's own lines are typed events written by `journal(_:)`, each a `JournalEvent` whose type
says its level, so none is written without one: `error` for a failure of the server's or of what it depends on (a
500, a pass the database stopped, a read that failed, a notification Telegram did not answer), `warning` for what a
person should look at (a chat's refusal, `serve: test levers set` at a start with a test's lever set, `telegram: off` at one without Telegram's settings), `notice` for a
refusal a client or a person caused (a 4xx), `info` for what was stored or decided; a stop cancels
the passes and writes no failure. The libraries'
(Hummingbird's, NIO's) swift-log records go through Journal's LogHandler, bootstrapped at the entry, as JSON lines
with their label and metadata, at `LOG_LEVEL` and above (swift-log's levels, trace to critical; default `notice`,
which keeps request-by-request records out; another word is refused at the entry; the server's own lines are written
at every level;
AsyncHTTPClient logs nothing unless handed a Logger, and is handed none).

## 6. Rules

### 6.1 Ingest

- A batch is one write transaction: its `batches` row, its session, its release and installs, its lines' file, its
  reports with their bodies. What was answered 2xx survives a crash. A batch already stored is answered 200 and
  changes nothing.
- 429 (`BUSY`, retry after 1 s) past 200 requests a second per project, from an actor `serve` owns; the first refusal
  of a second is logged.
- A report's release is the one it names (an exit record's planted release, a diagnostic's own version and build),
  and the launch's when it names none.
- A production batch adds its install to `release_installs`; the third distinct install (`LiveInstalls` = 3) makes the
  release a deploy at that moment, registered or not. Three, so that a build on the developer's own device and one
  other is no deploy yet, and the testers' crashes of a build are judged as soon as a few run it; the number is a
  guess, measured on no app. It says nothing of how many will run the release: a later round does (6.4). A later
  install may begin one, in the same transaction.
- What counting installs costs: a batch makes a digest and looks one row up by its key; an install's first batch of a release, at most `maxCountedInstalls` times, also writes a row and the count and reads
  the release's deploy. A release at the limit reads its count and no more.
- Only `production` counts toward deploys, sessions and rules. A batch of any other environment, `debug` or a word this
  server does not know, is stored and judged by nothing.
- A tester's launch is `production`: TestFlight and the App Store run the same binary, as Play's testing tracks and
  production do, and no launch says which of them its install came from (a MetricKit crash does, in its payload's
  `isTestFlightApp`, which the server does not read). So more than two testers make a release a deploy before it is in
  the store, and its window starts then. A verdict given before the store has the build is about its testers alone; one
  given after is about its testers and its users together, as are the release's sessions, installs, crashes and rates.
  The same build reaching the store begins no second deploy, but a second round once its installs have grown tenfold
  and are 100 at least (6.4). A release that stays below that is not judged again: what its users meet after its
  verdict is found by the daily pass alone, a week after its first report and past its thresholds (`ongoing`, 6.5).

### 6.2 Symbolication and grouping

- One worker task drains `reports` whose symbolication is `waiting`, in id order, and is woken by ingest. A restart's
  first pass is its ordinary pass, so nothing is recovered separately and ingest never answers 503 for a full queue.
  A report whose body or symbol file cannot be read is `failed` (`worker: failed`), its body kept, and the pass goes
  on, so one such report holds no other; it is due again a minute later, the wait doubling with each attempt up to a
  day, and the tick wakes the worker each second, so a due one is read without a batch. A body whose file is gone is
  `raw`, and so is one whose reading costs more than its budget (`tooMuchWork`, hazard 10). A failure
  of the database ends the pass (`worker: stopped`), and the report stays due.
- A MetricKit payload's first crash diagnostic is read: no payload holding two, or a hang diagnostic, has been seen.
- A symbol file is parsed once for a report, with no cache between reports (measured under a second for a real 87 MB
  mapping; a synthesized 75 MB one of long members takes 3.3 s in release). An obfuscated JVM
  stack is retraced by the map id its frames carry as their file name; an address in a Mach-O or ELF symbol file is
  named by DebugInfo; Swift and C++ names are demangled by SwiftDemangle and CxxDemangle; a tombstone is decoded with
  swift-protobuf's types generated from `tombstone.proto`. Innermost frame first everywhere. A Java stack or an ANR
  dump is read up to 1,024 frames an exception (the JVM's MaxJavaStackTraceDepth) and 64 causes, and only a cause's
  first `... N more` copies frames, so what a report allocates grows with its bytes and no faster.
- The worker reads the symbol files of the app's own binaries alone (a Java frame's mapping; a native frame's
  binary the app ships, as grouping tells it): a file uploaded under the id of a platform's binary names no frame, so
  a platform's frame is its binary and offset, or the unwinder's name, in every report.
- **A symbol-less binary's frame is read as a platform's.** A vendor's library shipped stripped never gets a symbol
  file, and as an unsymbolicated error its every crash would hold each deploy's window for good. So a person declares
  it (`binary declare`), per project and by the binary's file name, which is what stays true across releases: the
  library ships in every release under one name with a new build id, so a declaration by id or by release would be
  made again at each release. From then on the worker reads no symbol file for it (one uploaded under its id names no
  frame, so its frames are the same in every report), its frames are among the app's own that decide a group, each
  told by the binary's name and its offset, or the unwinder's name, and lack no file: its crashes make groups,
  open findings (`new_error` in the release that first has them, `ongoing` after their week) and hold no window
  back, and its ids are no setup gap. An offset is stable within one build of the binary: a new build of the
  vendor's library makes new groups, which is honest, as it is new code. The worker reads the declarations for
  each report, as another process makes them. A declaration is not retroactive, as a late symbol file is not:
  stored reports are not regrouped, and the unsymbolicated errors a window counted before it stay counted, so a
  deploy still watching then stays unable to pass or to verify a fix, and the next deploy is clean. Taking a
  declaration back (`binary undeclare`) is not retroactive either: the groups made meanwhile stay, and the errors
  read after it lack their file again. A frame of a declared binary beside one of a binary that lacks its file
  leaves the error unsymbolicated, for that other file.
- A report is symbolicated once. A symbol file that arrives later does not touch stored reports: re-symbolicating would
  regroup a report after its counts were taken, and the first batch of the release already named the missing file.
  Errors that arrive after it are named and grouped as usual.
- **An unsymbolicated error makes no group.** A fingerprint is its frames' names, and a frame's name changes when its
  symbol file arrives (a library's offset becomes a function, an obfuscated class its original): grouped before the
  file and after it, one crash would be two groups, and a fix of the first would be verified while the second went on.
  So an error one of whose deciding frames lacked its file when it was read joins no group and opens no finding:
  the file was missing, or was there and could not be read, which depends on the report's other files (hazard 10's
  shared budget); for a Java stack a mapping any of its frames names, since that mapping names the exception's class
  too. It is counted for its release with the files it lacked (`unsymbolicated_minutes`), still ends its session
  crashed, so crash_rate holds, keeps its body by the keep rule (6.3), and the setup gap names the missing file. What
  the fingerprint does not read holds nothing back: a frame past the five that decide, a platform's frame, and a frame
  its file names nothing at (`unnamed`, its binary and offset in every report while that file stands). A hang follows
  the same rule, having the same fingerprint.
- The report keeps the platform's body, frames symbolicated in place; there is no crash shape shared by both
  platforms, since the two share neither fields nor what one report is.
- Grouping: an iOS crash by its app's own frames (frames in the binaries its own release's launches listed, so a
  crash the next build's launch sends, whose list may differ, joins the group of those its own build sent; the
  sending launch's `platform.ios.appBinaries` for a release no launch of which was seen); an Android crash by the Java stack or
  the tombstone's crashing thread (its frames in the app's own libraries, under `/data/app/`, when it has any); an ANR
  by its dump's main thread. A kill opens no group. An error the app caught is a line at ERROR, read with `logs`, and
  opens no finding. A report of a launch that does not count (any environment but `production`) is
  symbolicated, and its row says what it was; it joins no group, is counted nowhere, and its body is deleted.
- The worker's transaction for one report sets its symbolication, its group, the counts, the debug ids of the app's
  own its frames named (a gap where no symbol file answers one), and whether its body is kept. The counts' minute and
  hour are the report's arrival, never the worker's clock, as a restart's pass runs late.
- A session is crashed in the minute its report arrives, of the release the report names (an exit record's planted
  release, a diagnostic's own version and build; a diagnostic's times name no time zone): on Android an exit record that
  is a crash, an ANR, or a kill for memory or resources of a process the user could see (`importance`); on iOS a crash
  diagnostic. A crash is reported by the next launch, so the crashed count trails the sessions by a launch.

### 6.3 Keeping

Bodies and lines grow with bugs, releases and days, never with users: only enough reports per group are needed.
What counts a session or a crash, or deploys a release, is never capped: each batch and report has one small row,
swept with the rest at 30 days, and a release keeps a digest of each install up to the `maxCountedInstalls` the
rounds of 6.4 are told by.

- Every report has a row and is counted. Its body is kept for a group's first 3 reports in each release
  (`KeepFirstPerRelease`: new_error and the brief's first sample read them) and 2 an hour, the first ones counted
  among them, from an install kept that day (the brief's newest samples); past those it is deleted after its
  transaction. A project's first 100 installs of a day (`KeepInstallsPerDay`) keep their lines and bodies, so a
  sample ends with its install's last lines; another install's lines are not stored, and any launch's install takes a
  place. A report that is no error keeps no body; an unsymbolicated error, which has no group, keeps its by the same
  rule counted over its release's unsymbolicated errors (the first 3 of the days its counts are kept, which are swept
  with the other minutes, and 2 an hour), for whoever fills the gap to read. The keep rule is a pure function of the counts.
- Rules and counts read only the aggregates, never report rows, so a sweep cannot make a group look resolved:
  `group_releases` is never swept, or a swept count would read as new and open a false new_error.
- Distinct installs are an exact set of up to `InstallsPerHour` (10) per group and hour, said as "at least" past it:
  ongoing needs 3, and no threshold needs more than a small exact count, so no HyperLogLog.
- Reports, bodies, lines, batches and their counts (the count minutes, the installs' hours, `tool_days`) are kept 30
  days (`keptDays`, which the apps' privacy labels declare); all but the count minutes from the start of that day,
  reports, lines and batches by their arrival, so the sweep deletes their rows, then each older day's directory of bodies
  (`<kind>/<project>/YYYY/MM/DD`, walked as the directories that exist), and a month's or a year's directory it
  emptied. The sweep never deletes a count minute an
  undecided round still reads (`earliestMinuteRead`, the window before of a look at its deadline, or the verdict of the
  round before where that is earlier): that bound holds it, whether the sweep runs before a look or after it. It holds
  no install's id, which a count minute does not have. Symbol files are never swept: an old build stays on phones
  for months.

### 6.4 Deploys and verification

- A deploy's commit range is the registered commits newer than the previous deploy's commit; a project's first deploy
  has none (`unknown(.baseline)`). It is unknown when that
  commit is not among them (a shallow checkout) or either release was never registered; a late registration fills it
  in, and a fix declared meanwhile is then brought by that deploy, which judges it at its round's verdict, the one it
  watches for or a later one (a verdict already given judged no fix, and `staleFix` tells a person once no round that
  could judge it watches). A release a later deploy replaced adds nothing.
- **A project's first deploy is a baseline.** Its verdict is `inconclusive(reason: .baseline)` and it opens nothing: on an
  empty database every existing error would read as new. Errors that last are found by `ongoing` after its week, and
  fix matching starts at the second deploy.
- A verification first looks an hour after its deploy (at the deploy its release has three sessions), then hourly,
  and decides
  when the release has `sessionsToDecide` sessions and every report of its window after (of a later round, since the last verdict) is read (a waiting or failed
  report's crash is not yet counted, and a verdict without it would pass a release that crashed), or at
  `AdoptionDeadline`
  (14 days), since an app reaches users over days of review and staged rollout. `sessionsToDecide` is the sessions
  in which a doubled crash rate would show 5 crashes, `ceil(5 / (2 × smoothedRate))`, held between `MinSessions` (100)
  and 5,000; waiting dilutes the early bias, since a crash ends a session at once and a healthy one ends when the user
  leaves. The window before is as long as the window after (a later round's is longer, below), over the project's other releases. A halted rollout ends
  inconclusive at the deadline unless a rule found a regression. No data is `inconclusive`, never `pass`.
- **Many more installs are judged again.** A verdict says what the installs the release had then met, and a release
  goes from testers to the store, or through a staged rollout, after it. So a decided deploy begins another round, the
  same verification over a new window, at the install that brings its release to `roundGrowth` (10) times the installs
  it had at its last verdict and to `roundMinInstalls` (100) at least.
  - The numbers: at ten times, nine of ten installs are ones the last verdict did not know; fewer installs than the
    `MinSessions` a rate needs would be long in bringing them, so three testers becoming thirty is no round. Installs
    are counted to 10,000, so a release has at most four rounds (a first one, then at 100, 1,000 and 10,000 installs at
    the earliest), and in practice two or three, as its installs grow while a round watches. A verdict given on more
    than 1,000 installs is the release's last. That leaves two things unjudged: a release that 30 installs ran at its
    first verdict and that never reaches 300, and the later stages of a rollout to far more than 10,000. All three are
    guesses, measured on no app.
  - The window after runs from the round's beginning, not from the last verdict: the sessions between are the few
    installs' of before and would dilute a rate that rises among the many. The window before is the 14 days before the
    round's beginning (`AdoptionDeadline`, the longest a first round's is), over the project's other releases, never
    this release's own sessions. It is not as short as the window after: by then the release may run most sessions, and
    the others' in the same hour would be too few to give a rate, or so few that chance in them passes for a rise.
    Where the 14 days held fewer than `MinSessions` sessions no rate is compared, error_rate's included, and the
    verdict says `tooFewBefore`. Its first look, deadline, sessions to decide, rules and reasons are the first round's.
  - A new or returned error needs no rate, so it is read from the last verdict on, the time between the rounds
    included: what happened there opens its finding at the round's first look, an hour after it begins. So are the
    recurrence of a fix that holds at one event, judged at the round's verdict, which waits for every report since the
    last verdict to be read, and the unsymbolicated errors, any of which may be a new error or the one a fix was for:
    one since the last verdict keeps the round from a `pass` and its fixes from being verified. A count already swept when the round began (6.3's 30 days) is not read.
  - A project's first deploy has no later round: there is still nothing before it to compare with, and `ongoing` finds
    what lasts.
  - Nothing asks whether a newer deploy exists. A newer release on three testers' devices has replaced nothing, and one
    that has replaced this one stops its growth, which begins no round. A round under way goes on to its verdict, as a
    first one does.
  - The verdicts of earlier rounds stand as they were given and are kept: a later pass takes back no finding. The
    `deploys` tool answers the newest round and the earlier verdicts, each with its number and the installs it was
    given on, as the journal's `verdict` line, a finding's brief and Telegram name the round that found it. A verdict
    by itself tells no person anything, the first or a later one: only a finding's reasons do (6.5).
- A look counts whole minutes: the window after runs from the round's first minute (the deploy's, for the first round)
  to the look's, or to the deadline's for a look a stopped server made late, so no look reads further back than one at
  the deadline; the window before ends just before it. At the decision, regressions make it `regressed`; else no session of the
  release is `inconclusive(noData)`, `sessionsToDecide` sessions a `pass` when the window before had `MinSessions`
  (else `inconclusive(tooFewBefore)`: its crash rate was compared with nothing, and no data is never a pass), and fewer
  `inconclusive(deadline)`.
- A window with unsymbolicated errors never passes (an error in a declared symbol-less binary is none from its
  declaration on, 6.2): what they are is unknown, so where every other rule would say
  pass the verdict is `inconclusive(unsymbolicated)`. Every verdict's evidence holds their count and the files they
  lacked, as they were when the errors were read, since a file may have arrived by the verdict. The regressions the
  window does show still make it `regressed` and open their findings: a named new error, and a crash_rate rise,
  which counts them as crashed sessions. A verdict inconclusive for another reason (too few sessions, or too few
  before) keeps that reason, and the `deploys` tool says the window's unsymbolicated errors beside it from the evidence.
- new_error and error_returned hold at a group's first event, so any look that sees one opens its finding at once (a
  quiet release would otherwise wait out its deadline with a known regression), and the release still waits for its
  verdict, which judges the rates and the fixes it brought on the whole window.
- error_returned is a group whose newest finding no look of this deploy opened was verified by an earlier deploy, and
  was not error_rate's: an error_rate fix leaves the group's usual rate, which error_rate judges. So a return is the
  deploy's where it came back: an older deploy still watching, its window holding the group's first crash, opens
  nothing, and the return's own finding does not turn the group into error_rate's at the verdict. The deploy's release
  must also have registered the verified fix's commit: an old build deployed after the fix never held it, and its
  crashes are the error the fix removed, not a return.
- The deploy that verified a fix can see it fail: an error whose fix this deploy's earlier round verified is
  error_returned when it comes after that verdict. A rate (error_rate, crash_rate) whose fix it verified is judged at
  each later verdict over the rate before the regression the fix was for, as the fix itself was (6.5), since the
  window before holds the releases that still have the regression: risen over it, it is a regression of that rate with
  a finding of its own, whose brief names the finding the fix was for (`returnOf`).
- A deploy whose look fails is journaled (`verify: failed`), looked at again an hour later, and the pass goes on to
  the next. A failure of the database ends the pass (`verify: stopped`), and the next second's looks again.
- A deploy's range is computed when it is made, and again when its release or the previous deploy's release is
  registered; a release never deployed has no range.
- `rose(count, expected)`: count ≥ 5, count ≥ 2 × expected, and the Poisson tail P(X ≥ count | expected) < 0.001.
- The rules, each opening a finding at a look, never at ingest: new_error and error_returned at the first look that
  sees them (above), error_rate and crash_rate at the verdict (a rate opened on its first event would carry a count
  of 1, and a fix is judged against the window's counts):
  - `new_error`: a group whose first production report is in this release. A group's first report is its first
    grouped one, so the first release after a symbol file arrives reads as new for a crash older than it: the rule
    still opens the finding (a new crash must not be hidden), and the brief says what is known. Where releases
    before the group's first still count unsymbolicated errors that lacked a file of the group's frames
    (`mayHaveHidden`: a file that names them now or one their symbol-less binary was declared without, by its id,
    so the first release after a declaration is not blamed for the vendor's old crash; or any R8 mapping where a
    mapping names them, each build's having an id of its own), Group lists those releases with their counts and files, and Suspect commits says no commit of
    the deploy is a suspect yet. It is read from `unsymbolicated_minutes` when the brief is, so it goes with those
    minutes' sweep.
  - `error_returned`: a group with a verified finding that has reports in this release, which holds the fix.
  - `error_rate`: a group's count `rose` over what its count in the window before predicts, `(before + 1) /
    sessions_before × sessions_after` (+1 smoothed, so a group absent before is not infinitely surprising).
  - `crash_rate`: crashed sessions `rose` over `(crashed_before + 1) / sessions_before × sessions_after` (+1 smoothed,
    so a window with no crash still shows a doubling), with at least `MinSessions` on each side.
- There is no performance rule: no app has been seen to need one, and no hang diagnostic has been seen.
- Evidence is a Codable value; its sentences are rendered when read.

### 6.5 Findings

- `open` → `fixed` → `verified`, plus `dismissed`; `reopen` undoes a dismissal that was wrong. No state is a dead end.
  An agent saying "fixed" moves a finding to `fixed`, no further.
- A fix is verified by a deploy whose build holds the commit, followed by a verification with no recurrence; a
  recurrence in that window reopens it. A fixed finding is judged at each decided verification of a deploy whose
  release's own registered commits hold its commit (an old build deployed after a newer one holds none of the newer
  one's commits, whatever the ranges say; an unregistered release judges no fix), on that deploy's window after (6.4 says what a later
  round reads since the last verdict): a group's error
  happening at all is a recurrence (error_rate's, and a crash rate's, rising over the rate before the regression,
  scaled by sessions); `MinSessions` sessions without one verify it, in a window with no unsymbolicated error: any of
  those may be the error the fix was for, so such a window verifies no fix, though a recurrence it shows still
  reopens one; fewer sessions, or such a window, leave it fixed for the next deploy, and
  `staleFix` tells a person of one no deploy settles: past `FixStaleAfter` with no deploy holding its commit still
  watching, whether none holds it, one decided on too few sessions or on a window with unsymbolicated errors, or one
  was registered after its verdict, which judged no fix. Its words say which: each decided deploy whose release
  registered the commit is an `UnsettledFix` (the deploy, and `unsymbolicated`, `tooFewSessions` or `decidedBefore`),
  computed by `unsettledFix` from what `judgeFix` read and worded once by `unsettledFixWords`, which the attention tool, Telegram,
  the brief's Next and the `told` and `untold` entries (holding them as they stood then) all show, naming the
  setup item's brief where a missing symbol file is the cause; whether the commit was merged and released is asked
  only where no deploy's release holds it.
- A verdict's regression meets the newest finding of its subject (of a group, whatever its rule, so a group has one
  finding to work on at a time: a new_error of one live release and an error_rate of another, or an ongoing finding
  and a deploy's rise, are one finding): an open or fixed one logs `recurred`, a verified one is followed by a
  finding of its own (unless this is a later round, a later deploy than this one verified it, and this one's
  registered commits do not hold the fix: what its users meet is what the fix removed, so it only logs `recurred`), a dismissed one is as the dismissal rule says. A deploy settles with a finding once: a watching
  deploy's every look sees its new and returned errors again, and its verdict once more, so a finding the deploy opened
  or whose recurrence it logged is left as it is by its later looks and its later rounds, and its fix judged at the
  verdict logs no second `recurred`: one regression is told once. One thing changes it: a dismissed rate (error_rate or
  crash_rate) that a later round of the same deploy finds risen over the rate it was dismissed at, by the test of the
  dismissal rule below, reopens, standing for the new rate. Where another deploy's finding of the rate came after it and
  is dismissed as well, the rate this deploy had dismissed is still what its own later rounds are held against. And a
  finding whose fix this deploy verified is settled no longer: a regression of it since has a finding of its own.
- A dismissal holds for the same subject: a group's recurrence logs `recurred` on it (a typed entry, not words); a
  dismissed `error_rate` reopens only when its count `rose` over the dismissed rate scaled by sessions (the same test
  as every rate: at least twice it and unlikely by chance, not merely above it); a crash rate's opens anew. One pure
  function, `settlement`, decides what a regression does with the newest finding of its subject.
- `escalate` asks a person once per reason and leaves the work list; any move (a fix, a closing, a recurrence that
  reopens it) ends it. A verified or dismissed finding is not escalated.
- A dismissed error_rate that reopens above its rate stands for the rate it reopened at, which a later dismissal holds.
- `ongoing`: once a day, a group at least a week old (its earliest counted event; a baseline's errors are found
  "after its week") that hit at least 3 installs (`ongoingMinInstalls`) and 10 reports (`ongoingMinEvents`) over the
  last week, that no finding ever named, and with no event in a release whose deploy still watches (that verdict
  judges it, and would open a second finding of the group). Below those it is one person's bad day;
  the numbers are guesses, measured on no app.
  A project has at most 3 open (`ongoingPerProject`): a backlog opens a few, and the next wait until those are
  fixed or dismissed. Deploy rules compare a release with the one before, so a problem older than both is invisible to
  them; this rule is why.
- An unsymbolicated error has no group, so `ongoing` never sees it, and no agent can produce a file the release step
  lacks: a project's unsymbolicated errors of the last week are a notice of the attention tool once they are
  `ongoingMinEvents`, by events alone (an error with no group has no installs counted), naming the files they lacked
  and the setup item's brief. It is computed when the tool is asked, as the setup gaps are, and leaves when the
  week's count falls; it opens no finding, and Telegram is not told, as nothing stored holds its once.
- `AgentWait` is 25 h, past the daily agent run: a finding that run has not reached is not yet a person's.
  `FixStaleAfter` is 7 days: a fix no deploy has settled by then was likely merged under another commit or never
  merged, or its deploy could not judge it.

### 6.6 Periodic work

`serve` runs one TaskGroup: the HTTP server, the symbolication worker (woken by ingest and by the tick), and one tick a
second that runs, in order, the daily pass (ongoing, then the sweep; at start and every 24 h, and an hour after one the database or the disk
stopped, `daily: stopped`), the verifications whose
`nextLookAt` passed, the person pass (the reasons from the findings, then sending the notifications due), wakes the
worker for a failed read come due, and feeds the systemd watchdog, so a stuck pass stops the feeding; a pass still
running after 30 s (`passRunsLongAfter`) is journaled by a task of its own (`serve: pass running long`, its name and
start), so the line before systemd's `Watchdog timeout` names the pass that did not return. The order is
fixed, so every run does the same work in the same order; no pass relies on another having run first in its tick
(the sweep's bound keeps what a look reads either way). What is due is read from the domain rows;
there is no schedule table, so no lost or stale schedule row exists to rebuild, and a tick that finds nothing due
writes nothing. Each pass is idempotent, so running one again at a restart harms nothing.

## 7. Hazards, and what makes each impossible

Each was met in the Go server this one replaces or in the Swift ports; the mechanism and the layer that holds it are part of the design.

1. **Map order.** Rows inserted, lines printed or keys encoded in a dictionary's order differ between runs; Swift's
   `Dictionary` order is seeded per process. An accumulator that is written, printed or encoded is an
   `OrderedDictionary` (swift-collections) or an array sorted by a named key. Every `JSONEncoder` comes from one
   factory that sets `.sortedKeys`, CrashcartWire's generated `OneRPCWire.encoder`. A `Set`'s order is seeded the same way. Held
   by the gate (a swift-syntax check refuses a `Dictionary` type or an inferred dictionary literal under Sources/, and a
   `Set` type or a `Set(…)` not sorted where it is made (`Set(x).sorted()`, `Array(Set(x)).sorted()`), except a lookup
   marked `// lookup: <reason>` on the line before its declaration, and `JSONEncoder()` outside the generated file) and by a test
   that produces each golden output (brief, answers, row ids) in two processes and compares them.
2. **A write outside a transaction.** Only the `Store` target and its tests import OneDB. Its write functions take a `WriteTx`, which
   only `Store.write { tx in … }` makes (one OneDB write transaction); reads get a `ReadTx` from `Store.read`. Held by
   the compiler: OneDB hands out no connection, and runs no statement outside the body of a `read` or a `write`. The
   gate's import check refuses OneDB elsewhere, and its swift-syntax check a `SQL(trusted:)` outside the tests, which
   would take a text built at run time as a statement.
3. **Waiting on the network while holding the writer.** OneDB's `write` takes a synchronous closure, so an `await` on
   Telegram inside `Store.write` does not compile. Held by the compiler, and by a gate test that plants such a call
   and expects the build to fail: the gate typechecks server/testdata/plants/await-in-store-write.swift
   against the built Store as it is and with `-D PLANT`, and expects the compiler's refusal at its line. A blocking wait
   does compile (a semaphore's `wait`, `sleep`, `usleep`, `nanosleep`): a swift-syntax check refuses one inside a
   closure passed to a call named `write`, or inside a function handed a `WriteTx`, which only runs inside one.
4. **A nil read as a value, a zero meaning none.** Optional for what may be absent, enums with associated values for
   what depends on a case (`FindingSubject`, `CommitRange`, `Symbolication`, setup gaps). Held by the compiler, and by
   swift-format's NeverForceUnwrap in the gate.
5. **A decision woven into I/O.** The decision targets (`Ingest`, `Verify`, `Findings`, `Keep`, `Setup`, `Grouping`, `Brief`,
   `Domain`, `CrashcartWire`, and the readers: `Budget`, `Retrace`, `DebugInfo`, `SwiftDemangle`, `CxxDemangle`,
   `Tombstone`, `Reports`, `Symbolicate`) depend on no OneDB, Hummingbird, AsyncHTTPClient, Store, Outbound or networking; no target
   but `HTTP` imports Hummingbird, none but `Outbound` AsyncHTTPClient, and none but those two NIO. Held by the gate: its import check (a
   target imports one of the package's targets, or a product server/Package.swift names, only as its own direct
   dependency; OneDB only in Store, Hummingbird and HTTPTypes only in HTTP, AsyncHTTPClient only in Outbound, NIO only
   in those two, each also in its target's own tests; no
   `@_exported` import, which would hand a module past the check; `import FoundationNetworking` nowhere), and its
   manifest check, which reads server/Package.swift as `swift package dump-package` gives it and refuses such a
   dependency, direct or not, and `Store` as HTTP's: HTTP reads and writes through `Service` alone, whose `store`
   and `blobs` are internal, and the values it reads back are Domain's. A decision target's sources also run no
   program and call no service by a way no import shows: a swift-syntax check refuses there `Process` and `NSTask`,
   the C library's `posix_spawn`, `system`, `popen`, `fork` and `exec` calls, `URLSession` (Foundation's own on
   macOS) and `socket` and `getaddrinfo`, so symbolication is crashcart's own code in its process. SwiftPM's `--explicit-target-dependency-import-check error` cannot hold this: under Swift 6.4's
   default build system it refused nothing (an import of a target no dependency named built with exit 0), and the
   deprecated native one let a dependency's dependencies through.
6. **A clock read inside a decision.** Decisions take `now: Timestamp`; only entry points read the clock. Held by a
   swift-syntax check refusing in decision targets `Date()`, `Date(timeIntervalSinceNow:)`,
   `Date.timeIntervalSinceReferenceDate`, `systemUptime`, a clock type's `.now` and `ContinuousClock` and
   `SuspendingClock` themselves, and the C library's and Core Foundation's clock calls (`time`, `clock_gettime`,
   `gettimeofday`, `clock`, `mach_absolute_time`, `CFAbsoluteTimeGetCurrent`). The environment is read at an
   executable's entry alone (`Main.swift`, `main.swift`), which passes the values down: a swift-syntax check refuses
   `ProcessInfo.processInfo.environment` and `getenv`/`setenv` in any other source file.
7. **Text parsed back as data.** Rows hold Codable facts; words are rendered only at the edge (brief, a tool's answer, CLI,
   Telegram). The only stored text is what a person, an agent or a client wrote. Held by a gate test listing every
   TEXT column against an allow-list of such text.
8. **One report counted twice.** `batches` and `reports.dedupe_key` are unique, and counts are written in the
   transaction that inserts what they count, so a conflict means already counted. Held by the schema and acceptance
   tests.
9. **State shared between tasks** (the rate limiter, Telegram's send slot). Each is an `actor`
   owned by `serve`. Held by Swift 6's strict concurrency.
10. **Deep recursion on input from outside.** A Swift stack overflow kills the process. Every recursive reader has a
    length and a depth bound that throws: the demanglers, DebugInfo (`maxResolveFunctionDepth` 32, its trees walked
    without recursion), swift-protobuf's `messageDepthLimit` for a tombstone. A tree's release is not one `deinit` frame
    per level: CxxDemangle stores its tree in an arena (one array addressed by index), and SwiftDemangle's value nodes
    hand their children to a loop as they go. The readers run on the cooperative pool (8 MiB a thread on Linux, the
    stack limit's default); SwiftDemangle and CxxDemangle are built optimized in every configuration, since an
    unoptimized printer's frame is tens of kilobytes: the stack a test measures is the server's. A MetricKit payload's
    frames nest as JSON, which Foundation's JSONDecoder refuses past 512 levels: a crashed thread deeper than 253
    frames leaves its payload `raw(notAMetricKitPayload)`, and no coder of JSON is written here. A tombstone is
    decoded with `messageDepthLimit` 10, twice its deepest message. Held by tests of the
    deepest input each reader accepts and one level more, run on the pool. The bounds were measured against Linux's
    8 MiB thread stacks (the deepest accepted names use 384 KiB in SwiftDemangle and 384 KiB in CxxDemangle, which a
    test holds on a thread of that size): before a static musl build or a macOS run is relied on, whose threads' stacks
    are smaller, they are measured again there or the work moves to a thread of a set stack size.
    What a reader allocates or loops over grows with its input's bytes and no faster, so a crafted input is refused
    rather than aborting or stalling the worker or the upload. Every reader entry they call (`SymbolFile`, `makeTable`,
    a table's `locations`, `SymbolFile.slices`, `Mapping(parsing:)`, `MapID(mapping:)`, `readTombstone`, `Reports.read`,
    `symbolicate`, `identify`, and `Remapper`, a mapping's lookups) takes a `WorkBudget` (the `Budget` target) of the
    bytes it allocates for what it reads (a section's copy, an inflated section, a decoded name) and the steps of its
    loops: `WorkBudget(reading:)` gives `baseBytes` (64 MiB) and `baseSteps` (16 Mi), and `bytesPerByteRead` (16) and
    `stepsPerByteRead` (8) for each byte read, and never more bytes than `maxBytes` (1.5 GiB, where a 500 MiB upload
    needs about 900 MiB), where the fixtures spend at most 1.8 bytes and 0.4 steps a byte and a 75 MB mapping 1.03
    steps. A spent budget throws `TooMuchWork`: the upload answers 400 (`UploadRefusal.tooMuchWork`); a symbol file the
    worker parses, within a budget of its own size, names no frame (`unreadable`); a report whose body, or whose frames'
    lookups, drawn from a budget of the body's size, cost more is `raw(tooMuchWork)`. A report's symbol files and their
    parsing share `maxBytes` (`symbolicate`'s `sharing`, which the worker gives it, so a test sets it small): files
    past it together leave the report `raw(tooMuchWork)`, and a file parsed once the
    others spent the rest names no frame, so a report naming many large files holds no more than one budget. An upload
    is held once, its parts appended as they arrive. Work is shared rather than
    repeated: an ELF or Mach-O string table's string (a symbol's or a section's name) is decoded once however many names
    point at it, the symbols' sort ranks each name's string once, a section name longer than any DWARF section's is not
    copied, and a DWARF string's bytes are drawn at each decode; units that share a line program read it once, and a
    function's sequence is found by a binary search; an ELF's relocation symbols are read once, and of debug sections of
    one name only the last is read; a tombstone's mappings are indexed once; a mapping is parsed once a report, and its
    frames are remapped one at a time until an exception's frames are kept. A number from outside is checked before
    arithmetic or a subscript uses it: a universal Mach-O's slices are at most 64 and apart, an ELF's compressed
    sections inflate to 1 GiB together, units read `.debug_abbrev` once, a LEB128 is at most 32 bytes, CxxDemangle
    prints at most 64 KiB, one obfuscated frame retraces to at most 1,024 and an exception keeps at most
    `maxFramesPerException` (1,024) frames. Held by a test of each bound, and of each input once crafted to abort or
    hang a reader (`CraftedInputs`, which the readers' tests build), and by the gate: a swift-syntax check refuses a
    `for`, `while` or `repeat` loop in DebugInfo, Retrace, Reports, Symbolicate or the Tombstone reader whose body does
    not open with a plain `try budget.step(…)` (DebugInfo's `try budget.draw(…)`, of steps), so every turn draws, and a
    for-in with a `where` clause or a case pattern, whose filtered turns skip the body; either stands with `// bounded:
    <why its bound is a constant or already drawn>` among the comments before it, and a marked loop that also draws is
    refused, so the marker cannot outlive the draw. A draw of a literal 0 is no draw, and a draw whose count comes to
    0 as it runs (a variable, an empty line) still draws one step, as `step` draws one at least; a `forEach`, a `reduce` or a
  `sequence(…)` in those readers stands only with the marker before its statement, as each iterates like a loop; and a
  reader takes its `WorkBudget` from its caller, none but Symbolicate (which gives each symbol file one of its size)
  making one. Iteration by another closure (`map`, `filter`) or by recursion is held by
    the crafted inputs' tests and by `ReaderFuzz`, an executable target the gate runs after the tests: the crafted
    inputs, then 5 s of random mutations of server/testdata's fixtures (a bit, a byte, a large integer, an inflated
    LEB128, a cut, a repeated run), each through the entries the worker and the upload call (a mapping also through
    `symbolicate`, with a report of 64 causes naming it), a new seed each run, with `SWIFT_DETERMINISTIC_HASHING` set so
    one repeats; its watchdog fails the gate when one input takes more than 20 s of processor time or the process grows past `maxBytes` and 512
    MiB resident (checked after each input as well), leaving the input, and on Linux the gate caps its address space at
    4 GiB and its run at 120 s. The demanglers are left out of the rule: a name's length and its nesting are bounded
    where it is read, so no loop of theirs outgrows its name.
11. **A refusal worded in an internal term.** Errors are typed (`throws(IngestRefusal)`, `throws(UploadRefusal)`,
    `throws(Refusal)`, `throws(QueryRefusal)`, `throws(AdminRefusal)`, a storage failure a case of the last two), and one switch per surface maps each case to its status and words. Held by the compiler's
    exhaustiveness.
12. **Untyped text in the journal.** A line whose keys no compiler checks cannot be queried by the runbook. Held by a
    swift-syntax check refusing `import Logging` and `Logger(` outside Journal, HTTP and the executable's entry, and
    by an acceptance test that every line serve writes parses as JSON with the common keys.
13. **Code only Linux's Foundation accepts.** The gate runs on Linux and on macOS, and the two Foundations differ: a
    for-in over a FileManager directory enumerator builds on Linux and is refused by macOS's in async code. Held by a
    swift-syntax check refusing a for-in over `enumerator(…)`, or a name bound to one, unless it iterates `.allObjects`.
    Foundation on macOS also brings in the Objective-C runtime's types (`Method`, `Ivar`, `Category`, `Protocol`, `IMP`,
    `Selector`, `ObjCBool`, `objc_property_t`), so a top-level type of one of those names builds on Linux and is
    ambiguous on macOS in a module that imports both: a swift-syntax check refuses such a declaration, and one named
    under Apple's prefixes `objc_`, `mach_` and `NS`, where macOS declares more (`objc_super`, `mach_header`, `NSZone`).
14. **A closure compiled under another's name.** Swift 6.4.3 gives a closure in a macro's argument (`#expect(rows.filter
    { … }.isEmpty)`), written inside a closure's body, the mangled name of the next closure of that body, and emits only
    the first: the second call runs the first closure's code with no warning (the emulator test's findings filter
    answered the setup filter's empty rows; the object file held no code of the second). Held by a swift-syntax check
    refusing, inside a closure, a freestanding macro whose arguments hold a closure: the value is bound to a `let`
    first. A function's body and a macro's trailing closure (`#expect(throws:) { … }`) were not seen to do it.
15. **Foundation's Process on Linux.** Swift 6.4.3's `Process.run` lists /proc/self/fd to close the child's
    descriptors and copies each entry's 256-byte name field out of readdir's buffer: with about 1,350 descriptors
    open the last entry's copy reads past the buffer, a signal 11 when the next page is unmapped. The acceptance
    tests reached 1,600 (Process also kept each child's two output files open), and a loop of the harness's calls
    died in 5 runs of 8. Held by the gate: CrashcartHarness's `spawn` (the C library's posix_spawn, the child closing
    every descriptor from 3 itself and starting with no signal blocked, which the tasks' threads block) is the one way
    a program is run, a test's command through its `run`; a swift-syntax check refuses `Process` and `NSTask` in
    every target, and the C library's spawn, fork and exec calls outside CrashcartHarness; the gate's own
    package, which the check does not read, runs every program by posix_spawn too (github.com/at-least/OneGate). A child's end says whether
    it exited or a signal ended it (`ChildEnd`), so a signal's number is never read as an exit status.

## 8. How it is verified

- **Acceptance tests** are the `AcceptanceTests` target, whose only dependencies are `CrashcartHarness` (starts the
  built `crashcart` binary, server/.build/debug/crashcart, which `swift test` builds, by posix_spawn (hazard 15), on a free port with a SQLite file and a `BLOB_DIR` of the test's own, and runs a Telegram
  Bot API and systemd's notify socket in process, on POSIX sockets, as only HTTP and Outbound take NIO), `CrashcartWire` (to build batches)
  and, on macOS, `CrashcartSDK` (an app's client of the same HTTP surface: its queue and sender against the server). They go in through HTTP and the CLI and read back
  through them. Every process of a test's folder reads the test's own clock (`ServerClock`), which stands still until the test moves it, so no test rests on
  how long its steps take; a test that reads back lines a real device stamped, as the iOS app's does, runs its server on the machine's (`withServerOnTheMachinesClock`). At most `testsAtOnce` of them hold a folder, and so run servers, at once (`withFolder`); the rest wait. The gate's import and manifest checks keep them from Store, OneDB or a decision target. They are written from this file.
- **Each acceptance test is seen failing** on a planted mutation of the code that decides it, before its stage is
  committed.
- **Unit tests** of the decision targets take values and no database. `Store` tests write a SQLite file of their own.
  The readers' tests read the recorded answers of the platforms' tools under server/testdata.
- **The API**: GenerateAPITests holds the generated files to sdk/swift/Schema/v1's schema, and OneRPC's own tests hold
  its wire format on Linux's and Apple's Foundation and in Kotlin; `Ingest.plan`'s unit tests hold what ingest refuses,
  skips and counts; AcceptanceTests on macOS (the SDK is Apple's alone) runs the Swift SDK's real queue and sender
  against a harness server of its own: what it stores, what it refuses, and the recorded iPhone payload passed through
  the subscriber's path, a new error whose brief names the frames of the fixture dSYM.
- **The person's reading**: the `attention` tool through the CLI and MCP (AcceptanceTests), its notices decided from
  values (FindingsTests). No page is served, so no test opens a browser, and every test of the server is Swift.
- **Android end to end** on Linux, on an emulator (API 34, e2e/android, started by its emulator.sh), AcceptanceTests'
  `anAndroidAppsCrashesAreBriefedWithTheirFrames`, run when `ANDROID_HOME` is set, one run at a time on a machine
  (CrashcartHarness's `withMachineLock`, an flock whose file names its holder: checkouts are tested in
  parallel on one machine, and two runs on the one emulator read each other's crashes): it builds the e2e app's release
  with the SDK, runs `release.sh` (mapping, native libraries, registration with the APK's version and build) against a
  harness server, deploys that release by the emulator's install beside two of the test's after a baseline, crashes
  Java and native code, relaunches, and asserts through the CLI, an hour later by the clock lever, that each crash's
  new_error brief names the retraced and symbolicated frames and that the project has no setup gap. Its three launches
  are three sessions: the e2e app finishes its activity before it crashes in native code, so Android starts no
  process of its own after the crash (5.1; without it one native crash in ten to twenty was followed by a fourth
  launch, and a tenth session when that process lived to write its start), and the test launches again only once
  Android's exit records name the crash, since `pidof` finds no process Android has started and not yet named, and
  the next launch's stop then came before the crash. A count that is not the expected one, or a group that never
  comes, prints each stored batch's journal line, the activity manager's lines of the app's process starts and
  deaths, and the exit records.
- **iOS on a Mac**: a simulator gets no MetricKit, so the Mac runs `swift test` of the SDK, and AcceptanceTests'
  `theIOSAppsReleaseStepAndLaunchReachTheServer` generates the e2e app (e2e/ios/project.yml, by xcodegen, into an
  ignored project), builds it with the SDK from the root Package.swift, runs its release step (e2e/ios/release.sh: the
  dSYM's DWARF uploaded, the release registered) against a harness server on the Mac, installs it on the
  simulator `CRASHCART_SIMULATOR` names, launches it, and reads its lines back and no setup gap. The gate's
  `tests-on-macos` step makes that simulator for the run and deletes it after (OneGate's `withSimulator`); run by hand with none, the test fails
  with the command that gives it one;
  the recorded iPhone payload goes through the SDK's subscriber path in `aMetricKitCrashSentByTheSwiftSDKIsBriefedWithItsFrames`.
  A person checks a real device's crash after each SDK release, and its payload is recorded as new testdata.
- **The release binary**: `gate linux` builds what the box runs (scripts/release-build.sh: the release configuration
  with `--static-swift-stdlib`, since the plain release build needs 13 libraries of the toolchain that no Debian
  package holds; stripped; stamped with the commit, 5.5's `version`) and the gate's ReleaseSmoke.swift runs that file: it
  runs on Debian 13 alone and refuses one that loads a library of a package (`dpkg -S`) outside the run section of
  debian/packages.txt, needs a glibc symbol newer than Debian 13's 2.41, looks for a library in a home directory, or
  says another version than the checkout's; then `init` makes its database in an empty directory, and there, under
  the unit's umask, serve listens, the database is 0640, a project is created, RUNBOOK.md's
  deploy-check batch is answered 200 and an old format's 400, `/health` and the attention tool (asked with a token made there) answer, SIGTERM ends it
  with 0 and the journal holds no `error` line. `gate release-check` adds the same run alone in a bare `debian:trixie`
  container holding only the run section's packages, as an account without rights; RUNBOOK.md's install
  step runs it before the binary is copied. Neither is part of `gate test`: the release build takes 20 s when nothing
  changed, 1.5 to 2 minutes after a change to a base module and 3 to 4 from nothing, so a break only the release
  configuration shows is found at `gate linux`, not at a commit's gate.
- **The gate** (`gate test` before each commit, the test steps that have not passed for the files they read; `gate test --all` every step; each
  runs `gate`, OneGate's command, which builds the package Gate/ and runs its program, its parts in Gate/Sources/gate,
  after Gate's own tests, which run again only when Gate/ changed; Gate/, the server and the SDK are built with SwiftPM's
  native build system, deprecated but rebuilding an edit in seconds where the default one's planning alone takes about
  10). Before Gate's tests, OneGate's standard: the layout by swift-format, shfmt and, on Linux, ktfmt, the shell scripts by shellcheck, every Swift target's
  settings, and no configuration of the repository's own. Its logic is Swift, which a compiler checks, where a shell
  script would run on past a mistake. A part on Linux alone: ShellCheck over server/testdata's scripts, which the standard leaves out. The server's part: the checks of section 7 (Gate,
  its own package so the server never links swift-syntax, with a planted case of each in its tests), the repository's checks, the build with
  warnings as errors, strict memory safety and the upcoming features that make an import, its access and an `any`
  written (each Swift target's `strict`, which the manifest check holds for the server's), each ending it where it fails; then, every one run whatever the others gave, the server's unit, acceptance and end-to-end tests, and `ReaderFuzz` (hazard 10).
  Those tests are a step for each system, `tests-on-linux` and `tests-on-macos`, as each builds and runs some that the other does not. Then the SDKs'
  parts the same way, the Kotlin one's on Linux and the Swift one's on macOS. Both systems have every part and step: a run that passes names those it left to the other system, and the last line of one that fails each step that failed
  (github.com/at-least/OneGate, at an exact tag, whose own gate tests it). One run of `gate test` holds the machine at a
  time, a second waiting and saying so, as two checkouts' runs would share its cores and its one Android emulator.
- **The repository's checks** are Gate's too, run in the same step over the files git lists (those it has
  and, but for the first check, those not yet added and not ignored), each with a planted case in its tests and a
  refusal when it reads too little:
  - No text marks whose decision a sentence is, with a date or without: a test named for the behavior holds it, and
    the sentence keeps its reason. Read in the documents, the sources (Kotlin, Swift), the scripts, the workflow and Gradle files, and deploy's units.
  - A symbol file has one name in every text and identifier.
  - A Swift file whose first line ends `(THIRD_PARTY_NOTICES.md).` is named in THIRD_PARTY_NOTICES.md, by its path,
    a `{A,B}.swift` list or its folder's `*.swift`.
  - No file under a testdata folder holds a home directory's path with an account's name; `shared` stands for one.
  - No build file (a Package.swift, Package.resolved, .gradle file) names Sentry.
  - The Android SDK takes kotlinx-serialization-json and its two plugins alone; the root Package.swift and
    sdk/swift/Package.swift name no package and the targets CrashcartWire and CrashcartSDK, the second depending on
    the first alone, and sdk/swift/Package.swift also CrashcartWireServer, depending on CrashcartWire alone;
    Gate/Package.swift takes swift-syntax, OneRPC and OneGate alone. The packages server/Package.swift names are
    held by the manifest check against the list of section 10, by URL (its direct ones: what they bring is theirs).
  - The two SDKs offer one surface: every declaration an app can name (Swift read with swift-syntax, Kotlin by its
    declarations' keywords) has the same name on both, letter case apart, and both have the severities info, warn,
    error and fatal; and the Android SDK's cap on a batch is CrashcartWire's, which the Swift SDK and ingest read.
  - Texts point at what exists: in the root's documents, this file, scripts/, deploy/
    and the whole-line comments of the Swift under server/ and sdk/swift, a path under one of the repository's folders is a
    file or folder git lists and a document named in capitals is one of the root's; a test named in a `Tests:` list
    of section 10 is a Swift `@Test` function or a Kotlin test `fun`. A glob, a path with a placeholder and a build
    product name no one file and are not read; what a stage not built yet will make is listed, and leaves the list
    once it exists.

## 9. Not in this server

- OpenTelemetry traces and logs, server projects, a project's kind, request counts and latency histograms, the
  latency rule, the error surge, health checks and outages, jobs and check-ins, the `trace`, `spans` and `checkins`
  queries: crashcart supports apps only.
- MetricKit's metric payload: none has been seen and nothing reads one.
- The release step as a stored finding with a dismissal per release: setup gaps are computed and cannot be dismissed.
- The schedule table, the in-memory symbolication queue and its 503, `pending` copies of reports: the domain rows say
  what is due, and `reports` is the queue.
- A dropped flag per notification: Telegram trouble is one fact per chat.
- The Go server's data, its batch formats and stored formats: the server starts on an empty database and an old
  build's batches are not received. `POST /v1/batches` is answered 400 before any key is read, its body unused, which
  is not support for the old format: an SDK before `SendBatch` drops a batch on 400 alone and sends it again for good
  on any other answer, so the 400 tells the builds still installed to stop (`ingest: old format refused`, a line a
  second at most with how many were answered since the line before).

## 10. Build order

Each stage is gated (`gate test`) and committed alone. A
stage names the tests that hold it; an acceptance test is seen failing on a planted mutation before its commit. The
server's dependencies are these and no other (held by the gate's manifest check, whose list a stage adds a package's
URL to), each added by the stage that first needs it: zstd's own SwiftPM package
(3), swift-syntax (6, in Gate alone), OneRPC (7, in Gate alone, which generates the API's code), OneDB (8), swift-collections (where an ordered accumulator is first written),
Hummingbird 2, swift-http-types and swift-nio (named for the types of Hummingbird's and AsyncHTTPClient's answers that
HTTP and Outbound read), swift-argument-parser and swift-crypto (SHA-256 of a
token and a diagnostic; Apple's, already built for AsyncHTTPClient) (9), swift-protobuf
(11), AsyncHTTPClient (9, in Outbound); zlib
is the system's (3); swift-log, the language's own logging API, through which Hummingbird and NIO log, in Journal, HTTP
and the executable's entry alone.

What the server or an SDK needs is taken in this order:

1. What the language or the platform has built in: Foundation's Codable, the platform's zlib, and an SDK's HTTP
   client (URLSession on Apple platforms, where it is the mature one; HttpURLConnection on Android).
2. Else the package published by the format's or the language's own project: swift-protobuf, swift-argument-parser,
   swift-collections, swift-syntax, swift-log, kotlinx.serialization, zstd's own SwiftPM package, and outbound HTTP (the CLI's
   calls to the server, the test harness's, Telegram's Bot API) by AsyncHTTPClient, the Swift Server Workgroup's client
   on SwiftNIO, the same on Linux and macOS: on Linux URLSession is FoundationNetworking, a separate implementation
   over libcurl. Only the `Outbound` target imports it, as one target each imports Hummingbird and OneDB: a request
   (method, URL, headers, body) in, its status, headers and body out, `OutboundError` typed; the CLI, the harness and
   Telegram call it.
3. Else the most established package built on the official base, its reason written beside it: Hummingbird 2 on
   SwiftNIO, since Swift has no official HTTP server library (SwiftNIO
   is the low-level base; apple/swift-http-api-proposal with swift-server/swift-http-server is an experimental
   proposal, seen 2026-12-10). The framework is so the dependency most likely to be replaced, and replacing it must
   touch one module: Hummingbird and its types are imported only by the outermost HTTP target, which owns the
   routes and turns a request into a call with the server's own values and a result into a response, as only Store
   imports OneDB. NIO's types stay in HTTP and Outbound: an import is internal unless it says `public`, so the compiler
   refuses one in a declaration Outbound exports.
4. A coder or decoder of a standard format (JSON, protobuf, zlib, zstd) is never written by hand.
5. The API between the SDKs and the server is the owner's OneRPC (github.com/at-least/OneRPC, at an exact tag, in
   Gate alone): both sides' types and calls are generated from one schema, sdk/swift/Schema/v1, so neither side's
   code can drift from the other's, and what it generates is plain Codable and kotlinx.serialization, which rules 1 and
   2 take.
6. SQLite is the owner's OneDB (github.com/at-least/OneDB, at an exact tag): SQLite's own interface is C, and OneDB holds
   by the compiler what this server asks of storage (no statement outside a transaction, no `await` while the writer is
   held, no value joined into a SQL literal as text; its one way round, `SQL(trusted:)`, the gate refuses), stops a read at its time limit, and carries SQLite itself, so the binary
   runs the one its tests ran, whatever the box's Debian holds.

1. **The readers kept.** Take the readers ported from the Go server. Remove Histogram, Counts, ReleaseStep and Verify
   (Verify and the setup gaps are written anew in stages 13 and 14, taking the judge's cases from the Go server where they still
   hold). Move internal/*/testdata to server/testdata/<package>/, repointing the record scripts, the Swift
   tests and the repository AGENTS.md's On macOS paths. Tests: the ported Retrace, SwiftDemangle, CxxDemangle and
   DebugInfo suites against the moved testdata.
2. **The demanglers bounded.** CxxDemangle and SwiftDemangle release a tree without a frame a level, refuse a name
   past a length bound, count depth and throw `tooDeep`, and run on the cooperative pool; CxxDemangle's 1 GiB-stack
   thread goes. Depends on 1. Tests: the recorded answers unchanged, and a too-deep and a too-long name for each.
3. **DebugInfo reads what it refuses.** Compressed debug sections (zlib, zstd): zlib inflated by the system's
   (a system-library target: macOS's SDK, Debian's zlib1g-dev, Swift's Static Linux SDK), zstd by facebook/zstd's own
   SwiftPM package at a pinned release, built from its C source on every platform; no decoder is written here, as no
   JSON coder is. The relocations of a relocatable file's debug sections are applied as Go's debug/elf does (listed in
   THIRD_PARTY_NOTICES.md), for the machines the NDK builds for. Depends on 1. Tests: a fixture built with `-gz=zlib`
   and `-gz=zstd` and an object file of each NDK ABI, each answering as llvm-symbolizer recorded.
4. **DebugInfo compared with the tools.** Real symbol files, not only the small fixtures: dSYMs of real apps, built
   and recorded on a Mac (no path naming an account), and Android .so files built with several NDK
   versions on Linux, with compressed and uncompressed debug sections. Every function, several addresses each (hundreds
   of thousands of addresses): llvm-symbolizer's answers for ELF and atos's for Mach-O are recorded, and DebugInfo's
   are compared with them one by one; the Go server's package, while it existed, answered the same addresses as a third
   opinion. Each disagreement is reduced to its smallest case, fixed, and kept as a fixture with its recorded answer;
   a difference that is the tool's own is recorded as such with its reason, as retrace's differs.txt holds R8's. The
   stage is done when the comparison is clean; the corpus stays outside the repository (its size, and app binaries),
   its counts and the tools' versions written in the commit, and the reduced cases live in server/testdata. Depends
   on 3. Tests: the reduced cases, each answering as its tool recorded.
5. **The readers in Swift's own shape.** SwiftDemangle, CxxDemangle, DebugInfo and Retrace are each restructured as
   Swift would write them from the start: enums with associated values and exhaustive switches for node kinds and DWARF
   forms instead of kind integers with optional payload fields (a demangler's node keeps one type, its kind an enum and
   its text, index or children one enum, since a substitution puts any node anywhere), value types, Optional for
   absence, typed throws, a parser as small composable functions over a byte cursor, names by the Swift API Design
   Guidelines (not the C++ or Go function names), and no state shared through a long-lived mutable object where a value
   passed and returned does. Every recorded answer (swift-demangle's, c++filt's and the Go tables', atos's,
   llvm-symbolizer's, R8's retrace cases) and stage 4's comparison stay unchanged, which is what holds the rewrite. A
   new upstream release is taken by rerunning the record scripts against the new tool and fixing what differs, not by
   diffing source. Depends on 4. Tests: the recorded answers and the comparison, unchanged; mutation checks rerun per
   module.
6. **The gate's checks.** A swift-syntax tool run by the gate (section 7: Dictionary types, `JSONEncoder()`, clock
   reads, imports, a for-in over a directory enumerator), NeverForceUnwrap, and the manifest check of each target's
   dependencies (the decision and acceptance targets', OneDB in Store alone, Hummingbird in HTTP alone, NIO in HTTP and
   Outbound, AsyncHTTPClient in Outbound alone), written so they hold once those targets exist.
   Depends on 1. Tests: a planted case of each check is refused.
7. **The API.** sdk/swift/Schema/v1's OneRPC schema and Gate's GenerateAPI (OneRPC at an exact tag, in the gate's
   package alone), writing CrashcartWire's `API.generated.swift`, CrashcartWireServer's `API.server.generated.swift` and
   the Android SDK's `Api.generated.kt`; `Domain` (Timestamp, the ids, `FindingSubject`, `FindingState`, `Verdict`,
   `Refusal`, `PersonReason`, `Line`) in server/. Tests: `theGeneratedFilesAreWhatTheSchemaGenerates`; the stored JSON
   of a finding's subject and state.
8. **Storage.** OneDB, the schema of section 4, `Store` (the only target importing OneDB, `WriteTx` and `ReadTx`),
   `Blobs` (temporary file and rename, dated keys). Depends on 6, 7. Tests: Store tests on SQLite files of their own;
   the TEXT-column allow-list; the planted `await` inside `Store.write` fails to build;
   `aWriteThatFailsLeavesNoTemporaryFile`, `theTemporaryFilesAKilledUploadLeftAreDeleted`,
   `theSweepLeavesNoEmptyMonthOrYear`.
9. **Ingest and admin.** Hummingbird 2 in the HTTP target alone (held by the gate's import and manifest checks),
   `Outbound` (AsyncHTTPClient), the `Ingest` decision target (a batch's plan, the rate window), `Service` (the calls
   the surfaces make), the `crashcart` executable (`init`, `serve`, `project`, `key`, `token`, `version`),
   `POST /v1/SendBatch` through OneRPC's `oneRPCAnswer` (auth, rate limit, body limit, gzip, one transaction a batch, sessions, release installs, deploys
   by `LiveInstalls`, lines, reports waiting), `/health`, the tool table with MCP and the CLI, the tool-call count and
   `tool-calls`, and the first tools `projects` and `logs`. Also `CrashcartHarness` and `AcceptanceTests`. Depends on 8.
   Tests: `aBatchSentAgainIsStoredOnce` (its lines, read with `logs`), `aLineOfAnUnknownSeverityIsLeftOut`,
   `aBurstPastTheRateLimitIsAnswered429`, `anOldSDKsBatchIsAnswered400SoItsBuildDropsIt`,
   `aBatchPastTheBodyLimitIsRefused`, `cliMistakesAreAnsweredInTheirWords`,
   `aSettingServeCannotStartOnIsRefusedNamingItAndItsFix`, `aPathWrittenWrongIsRefusedAndNeverMadeAnEmptyDatabase`,
   `projectCreateNeedsAPublicURLAppsCanReach`,
   `whatCrashcartCreatesOnlyItsUserAndGroupRead`, `serveDeletesWhatAKilledUploadLeftAtItsStart`,
   `tokensAreShownOnce`, `everyRouteAnswersTheErrorShape`, `aMissingParameterIsRequiredOnEveryPath`,
   `mcpKeepsNumbersAsWritten`, `everyToolCallIsCounted`, `aProjectsAndATokensNameAreLettersDigitsAndHyphens`,
   `aRefusalInTheJournalNamesItsProjectAndItsToken`,
   `healthAnswers503WhileTheWriterFailsThoughReadersAnswer`, `aDatabaseLeverThatIsNoAbsolutePathIsRefused`,
   `aStopIsNoFailureInTheJournal`, `theTestLeversSetAreAWarningAtStart`, `aLogLevelThatIsNoLevelIsRefused`,
   `serveGoesOnWhenItsJournalsReaderIsGone`, `serveGoesOnWhenItsJournalCannotBeWritten`.
10. **Symbol files.** `POST /api/v1/symbols`, reading each kind's id, refusing a mapping without `pg_map_id`.
    Depends on 1, 9. Tests: `eachKindOfSymbolFileIsFoundByItsId`, `aMappingWithoutAMapIdIsRefused`,
    `aSymbolFileDeclaredPastTheLimitIsRefusedUnread`,
    `aDeletedProjectTakesItsFilesAndItsKeys`.
11. **Reports read and symbolicated.** `Tombstone` (`tombstone.proto` pinned to one AOSP tag, the generated Swift
    committed, regenerated by scripts/tombstone-proto.sh naming that tag, protoc's and protoc-gen-swift's versions; its
    last line records its inputs' hash, the .proto's and the script's, which the gate compares, so it needs neither
    protoc nor the network; the gate's Dictionary check leaves protoc-gen-swift's output alone, where a proto map is
    one), `Reports` (an exit record's crash, hang or kill; the ANR dump's main thread;
    a MetricKit diagnostic's crashed thread), `Symbolicate` (pure, given the symbol files' bytes), the worker, which
    logs how many frames had a symbol file and still got no name (so a reader's gap shows in production) and names
    each file that was there and did not parse (`unreadable_files`, an upload to make again), and the
    `event` tool. Depends on 2, 3, 10. Tests: recorded tombstones, ANR dumps and the iPhone payload; a too-deep
    tombstone; `aReportLeftWaitingByAStopIsSymbolicatedAtStart`, `aLateSymbolFileLeavesStoredReportsAlone`,
    `anEventIsItsBodyBesideItsFrames`, `aReportWaitsWhileTheDatabaseFailsAndIsReadOnceItAnswers`.
12. **Grouping and counts.** `Grouping`, `Keep`, the counts and debug ids in the worker's transaction, crashed sessions,
    and the `groups`, `timeline` and `events` tools. Depends on 11. Tests: `aLaunchIsOneSessionWhateverItsBatches`,
    `aBatchSentAgainCountsItsSessionOnce`, `aLaunchOfAnotherEnvironmentThanProductionCountsNothingAndKeepsNoBody`,
    `anANRIsAHangGroupedByItsMainThread`,
    `aVisibleKillIsACrashedSessionAndNoGroup`, `reportsPastTheKeptOnesAreStillCounted`,
    `anExitRecordWithAJavaStackIsACrashGroupedByIt`, `aQuestionSaysNoDataAndRefusesWhatIsNotKept`,
    `answersAndRowIdsAreTheSameInTwoProcesses`, `aJavaCrashBeforeItsMappingArrivesIsNoGroupOfItsOwn`,
    `aCrashWithNoFrameOfTheAppsOwnIsGroupedAndItsDeployCanPass`,
    `aSymbolFileUnderTheIdOfABinaryTheAppDoesNotShipRenamesNoFrame`,
    `aDiagnosticALaterBuildSendsIsGroupedByItsOwnBuildsBinaries` and
    `unsymbolicatedCrashesKeepTheirFirstThreeBodiesInARelease`; with the attention tool (19),
    `errorsNoSymbolFileNamesForAWeekAreANotice`; with the verdicts and the admin commands
    (13-15), `aDeclaredSymbollessBinarysCrashIsAGroupAndItsDeployVerifiesAFix`,
    `aLongLivedCrashInADeclaredSymbollessBinaryIsOngoingAfterItsWeek`,
    `aMissingSymbolFilesGapSaysBothWaysOutAndADeclaredBinaryIsNoGap`,
    `aBinaryIsDeclaredListedAndUndeclaredByTheAdminAlone`,
    `theEventsToolListsTheUnsymbolicatedErrorsWithTheFilesTheyLacked`, and the units
    `aCrashInADeclaredSymbollessBinaryIsGroupedByItsNameAndOffsets`,
    `aDeclaredBinaryBesideOneThatLacksItsFileStillMakesNoGroup`, `aDeclaredSymbollessBinaryIsNoGap`,
    `aGapOfABinaryThatCanBeDeclaredSaysBothWaysOut`.
13. **Deploys and verification.** The registration route and commit ranges, `Verify` written to section 6.4, the
    verification pass, findings opened by verdicts, the `deploys` tool. Depends on 12. Tests:
    `aReleaseIsDeployedByThreeProductionInstalls`, `theFirstDeployIsABaseline`, `aNewCrashInTheReleaseIsNewError`,
    `aCrashFromATestFlightTesterOpensAFinding`,
    `aRisingGroupIsErrorRate`, `aDoubledCrashRateIsCrashRate`, `aServersClockStandsStillUntilTheTestMovesIt`, `aReleasesFirstLaunchesCountInItsWindowThoughTheMachinesMinuteEndsBetweenThem`,
    `aHaltedRolloutEndsInconclusive`,
    `aLateRegistrationFillsTheRange`, `noDataIsNeverAPass`, `aReturnInAnOlderDeployStillWatchingOpensNothing`,
    `anOldBuildWithoutTheFixOpensNoReturn`, `aGroupCrashingInTwoLiveReleasesHasOneFinding`,
    `aRisingGroupWithAnOngoingFindingHasOneFinding`, `aDeployWithAnUnsymbolicatedCrashInItsWindowCannotPass`,
    `aVerdictInconclusiveForTooFewSessionsStillNamesItsUnsymbolicatedErrors`,
    `anUnsymbolicatedCrashBesideANamedNewErrorStillOpensItsFinding`,
    `aCrashRateRiseOfUnsymbolicatedCrashesIsStillCrashRate`. Its later rounds:
    `aRateThatRisesOnlyAmongTheLaterInstallsOpensAFinding`, `aNewCrashAfterAVerdictIsFoundAtTheNextRoundsFirstLook`,
    `growthUnderTheFloorAndABatchSentAgainBeginNoRound`, `growthBeforeTheFirstVerdictIsPartOfIt`,
    `aNewerReleaseEndsNoRound`, `aFixTheFirstVerdictVerifiedIsSeenToFailInTheNextRound`,
    `aRateWhoseFixTheFirstVerdictVerifiedIsSeenToFailInTheNextRound`,
    `aReturnIsToldThoughItsDeployLoggedARiseBeforeItVerifiedTheFix`, `aFixIsJudgedByWhatCameSinceTheLastVerdict`,
    `aDismissedRateIsToldNoSecondTimePastANewerDeploysFinding`, `anOlderDeploysRoundOpensNothingOfWhatALaterOneFixed`, `anEscalatedFindingIsLeftAsItIsByItsDeploysNextRound`,
    `aRoundWaitsForAReportOfTheTimeSinceTheLastVerdict`,
    `aDismissedRateMeetsItsDeploysNextRound`.
14. **Findings and setup.** `Findings` (`next`, dismissal outcomes, fix matching), `Setup` (gaps from facts), the
    work verbs and the setup item. Depends on 13. Tests: `theWorkListIsWhatAnAgentCanStart`,
    `aFixIsVerifiedOnlyByADeployThatHoldsIt`, `aRecurrenceInTheFixsWindowReopensIt`,
    `aVerifiedErrorThatComesBackIsErrorReturned`, `aDismissedRateReopensOnlyAboveItsRate`,
    `aFixOfADeployedCommitIsRefused`, `aMissingSymbolFileIsAGapFromTheFirstBatch`, `theSetupItemRefusesEveryVerb`,
    `aVerbsTextPastItsLimitIsRefusedInWordsByTheCLIAndMCP`,
    `aSymbolFileArrivingLateSplitsNoGroupAndItsWindowVerifiesNoFix`,
    `aNewErrorWhoseFileArrivedLateSaysItMayBeOlderThanItsRelease`,
    `aFixWaitsForALaterDeployWhenItsWindowHoldsAnUnsymbolicatedCrash`.
15. **The daily run and Telegram.** Ongoing, the person pass, notifications, the Telegram actor (sending through
    Outbound), the sweep, the
    watchdog. Depends on 14. Tests: `aGroupHittingUsersForAWeekIsOngoing`, `ongoingKeepsThreeOpenPerProject`,
    `anOngoingGroupHasThreeInstallsAndTenReportsAtLeast`, `anOngoingGroupWaitsWhileAWatchedReleaseHasIt`,
    `aFindingNoAgentTookForADayIsToldToAPerson`, `aFixNeverDeployedIsToldToAPerson`,
    `anEscalationTellsAPersonOnceAndLeavesTheWorkList`, `aNotificationWhoseReasonPassedIsNotSent`,
    `anEscalationMadeAgainBeforeItsMessageIsSentIsOneMessage`,
    `aFixADeployBroughtButCouldNotSettleIsToldToAPerson`, `aFixRegisteredAfterItsDeploysVerdictIsToldToAPerson`,
    `aStaleFixSaysWhichDeploysHeldItAndWhyNoneSettledIt`, `aRedirectTelegramAnswersIsFollowedNowhere`,
    `eachTelegramAnswerEndsOrKeepsItsNotification`, `aGetMeThatGetsNoAnswerIsJournaledAndServeRuns`,
    `theSweepDeletesAReportPastRetention`, `theSweepKeepsWhatAVerificationReads`,
    `anEscalationsWordsAreCutInTelegramsMessage`,
    `aTelegramThatSaysNothingFailsItsSendAtTheTimeLimitAndThePassesGoOn`,
    `workThatRunsLongIsSaidOnceWhileItRunsAndQuickWorkNever`.
16. **The agents' surface.** The `Brief` value and its Markdown (one golden file per rule, bounded, fenced client
    text), and the work list's cursor. Depends on 15. Tests: `clientTextCannotWriteTheBrief`, `noSurfaceShowsACharacterItWouldActOn`,
        `aBriefIsTheSameBytesInTwoProcesses`, `aBriefFitsItsBound`, `theWorkListPagesByItsCursor`,
    `theSetupBriefNamesTheKeptReportsThatLackedEachFile`, `theDeploysToolListsADeployWhateverItsAge`,
    `eventsPageByTheIdBeforeTheirLast`, `aQuestionPastItsTimeLimitIsAnsweredQueryTimeout`.
17. **The Android SDK** (Linux). The generated `Api.generated.kt` (kotlinx-serialization-json and the serialization
    compiler plugin, the SDK's one dependency; no org.json, no JSON text assembled by hand) and its client over
    HttpURLConnection, `launchStart`, the planted version and build; e2e/android/release.sh registers with `version=`
    and `build=`, read from the APK; the e2e driver is AcceptanceTests'. Depends on 7, 16. Tests: `theSDKsKeepNoBatchPastTheBodyLimit`, `aJavaStackJoinsTheExitRecordOfItsPid`; the emulator test of section 8,
    `anAndroidAppsCrashesAreBriefedWithTheirFrames`.
18. **The Swift SDK** (macOS). The SDK compiles `CrashcartWire` and calls its generated client, `launchStart` and
    plain JSON; the iOS e2e app (e2e/ios) and its release step are made. Depends on 7, 16. Tests: `swift test` in
    sdk/swift, the real sender to a harness server, the iOS e2e of section 8.
19. **The person's reading.** The `attention` tool (its three lists filled by `Service`, its notices decided by
    `standingNotices`), no page, and `serve` without Telegram's settings. Depends on 15. Tests:
    `serveStartsWithoutTelegramsSettingsAndSaysSoInOneLine`, `telegramOffIsANoticeOfTheAttentionToolUntilItIsSet`,
    `whatNeedsAPersonWhileTelegramIsOffIsInNeedsAndCountedInOneMessageOnceItIsOn`,
    `whatWasLeftUntoldIsCountedOnceForEachChatWithoutTheFindingsResolvedMeanwhile`,
    `aCountTelegramDidNotTakeIsSentAgainAndCountsAnew`, `aCountLeftUnsentWhenTelegramGoesOffIsSentOnceItIsOnAgain`,
    `noCountIsSentWhereNothingLeftUntoldNeedsAPerson`, `aCountAChatRefusesIsNotSentAgain`,
    `aFindingLeftUntoldForTwoReasonsIsCountedOnce`, `aReasonLeftUntoldThatStandsAgainLaterIsCountedThen`,
    `aReasonLeftUntoldIsCountedOnceAndAgainOnlyWhenItIsLeftUntoldAgain`,
    `aMessageLeftUnsentWhenTelegramGoesOffIsDroppedAndUntoldUnlessAnotherChatTookIt`,
    `aMessageDroppedForAReasonThatPassedEndsNoLaterOccasionOfIt`,
    `aMessageQueuedForAChatTakenOutOfTheSettingsIsDroppedAndCountedInOneLine`,
    `whatOnlyChatsTakenOutWereToTakeIsLeftUntoldAndCountedToTheChatsNowSet`,
    `theAttentionToolAndTelegramReadOneList`, `aDismissalIsListedWithItsReasonForAWeek`,
    `aChatTelegramRefusesIsOneNotice`, `aProjectThatNeverSentAndOneWithNoDeployAreNotices`,
    `theAttentionToolTakesAnAgentTokenAndNoArgument`, `noPageIsServed`, `aHeadIsAnsweredAsItsGetWithoutTheBody`,
    `aToolTheServerCannotReadForIsAnsweredWithoutTheCauseAndThePassesStop`,
    `needsAndDismissalsStopAtFiftyAndSayOfHowMany`, `reportsNobodyReadAreNotices`,
    `reportsWaitingLessThanTenMinutesAreNoBacklog`, `aSignalIsStaleFromADayOld`,
    `unsymbolicatedErrorsAreANoticeOnceTheyWouldOpenAnOngoingFinding`,
    `theNoticesStandInOneOrderTheServersFirstThenEachProjects`.
20. **The repository's tests in Swift.** What the root Go tests held is Gate's repository checks
    (section 8): no text marks whose decision a sentence is, a symbol file has one name, texts
    point at what exists (paths, the root's documents, and the tests this section names), every ported Swift file is
    in the notices, the SDKs' dependencies are the allowed list and one surface, no fixture names an account, no
    build file names Sentry; that symbolication runs in process is hazard 5's (a decision target's imports, its
    dependencies, and no program run or network call in its sources), and the server's packages are this section's
    list, held by the manifest check. Depends on 1-19. Tests: a planted case of each, among
    them `aMarkOfWhoseDecisionASentenceIsIsRefused`, `theOtherNameOfASymbolFileIsRefused`,
    `aDanglingPathDocumentAndTestAreRefused`, `aPortedSwiftFileTheNoticesDoNotNameIsRefused`,
    `theAndroidSDKTakesKotlinsSerializationAlone`, `theSwiftSDKTakesNoPackage`, `aNameOneSDKAloneOffersIsRefused`,
    `aFixtureThatNamesAnAccountIsRefused`, `aBuildFileThatNamesSentryIsRefused`, `aDecisionTargetRunsNoProgram`,
    `aDecisionTargetCallsNoService`, `theServerTakesOnlyThePackagesItsBuildOrderLists`; and the repository as it
    is passes each when the gate runs.
21. **The switch.** The first production server of this code, in place of the Go server. Depends on 1-20.
    - Before it: what told the Go server by a check-in that a scheduled job had run, a database's dump first, is told
      by something else, since a backup that silently stops is the one loss nobody would notice once check-ins go.
    - The server starts on an empty database, by RUNBOOK.md's steps, on the owner's word to deploy; the two never run
      side by side. CI and agents take new keys and tokens, apps send only `SendBatch` from their next build, and
      their release steps send `version=` and `build=` as two parameters.
    - Before the first app build that sends `SendBatch` goes to review, the API is frozen, since that build stays
      installed for years: `GenerateAPI release` is a step that tagging the SDK runs, and the
      API.released.txt it writes into sdk/swift/Schema/v1 is committed; and
      `aBatchOfTheKeysInstalledAppsSendIsStillTaken` goes, as `generate` then refuses every field added to a released
      method, a `T?` too. From then on a new kind of report is a case more of `Report`, its server deployed before the
      SDK that sends it (an older server answers the case 400, and the SDK deletes the batch), and any other change is a
      method of another name or a `v2` beside `v1`. Until then the schema changes freely, a field added to a batch as
      `T?`.
    - Tests: `theRunbooksQueriesRunOnADatabaseTheServerMade` (every `sql` block of RUNBOOK.md, run with the sqlite3
      CLI on a database made through the entry points; it fails where the CLI is not installed).
    - A week after it: Android's sessions (launches) are compared per release against its exit records, which every
      process death leaves. Their difference should be the processes still alive or not yet reported; a larger one
      goes to the owner before an Android crash_rate finding is acted on.
22. **Thirty days after the switch.** Depends on 21. `tool-calls` is read; a tool no agent called is removed, its answer
    moved into the brief where a brief needs it.
