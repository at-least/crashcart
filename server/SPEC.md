# vigil server: the specification

For agents. This is the design the server in server/ is built from. Once a part is built, its code is the spec
for what code can say (a constant's value, a route, a column); this file keeps what code cannot: what vigil is
for, what the outside fixes, the concepts and their names, why each rule and threshold is what it is, and what makes
each known mistake impossible. Section 10 says which stages are built: where this file and the code of a built stage
disagree, one of them is a bug, and the change that settles it corrects both; what a stage not built yet changes is
this file's until that stage is built. "The Go server" in it is the first vigil, which this one replaces; its code
is not in this repository.

## 1. What vigil is for

vigil tells a coding agent what a project's apps and servers did in production, so that it can find what broke,
fix it, learn whether the fix held, and see where to improve next. Its reader is an agent alone: the owner opens a
Claude Code session and its agent pulls from vigil through one tool table (MCP or the CLI). vigil pushes
nothing, runs no agent, serves no page and tells no person anything by itself.

A project is one codebase: its iOS and Android apps and its servers are its **services**, and every instance of each
(an install of an app, a process of a server, however many machines a cluster runs) reports to the one vigil.
Apps send through vigil's own SDKs: their platform's crash, hang and exit reports, their log lines, an error they
log with where it was logged, and **operations**, a named piece of work (a purchase, a sign-in, a sync) with its
outcome and duration. Servers send through vigil's server SDK, on the same wire: their log lines, and each
span their framework or libraries make is an operation too. An app's request carries a W3C `traceparent`, so a failure the app saw and the server's lines of that
request are one trace.

The aim is enough to judge, never every record. Normal traffic is sampled at its source, by install for an app and by
trace for a server, at a rate vigil sets; a **problem** (a crash, a hang, a kill the user saw, a log line at or
above the threshold, a failed operation, an operation past its time budget) is always sent, with the lines that led
to it. Each record carries its sampling weight, so counts and rates are estimated from what was sampled, and one SQLite file
on one machine holds a cluster's traffic: what is written grows with the rate, and what is kept with problems and days.

CI and a server's deploy step register each release with its commits, and an app's release step uploads its symbol
files. A release becomes a **deploy** once it runs in production, and vigil then compares it with the releases
before. Whatever got worse becomes a **finding**: a new or returning crash or error, a higher crash rate or error
rate, an operation that fails more, takes longer or is used less. A problem that no finding names yet, an older one
included, becomes a finding too, a few at a time, by the daily pass (`untracked`): an existing crash is an agent's work
as much as a new one. The agent takes open findings, reads each one's brief, fixes the code and names the fix commit.
vigil closes a finding only on evidence: a deploy that holds the fix commit, followed by a window in which the
problem did not come back. What only the server knows (reports stuck, a service gone silent, a fix no deploy settled,
a release step's gaps) heads the agent's first answer, `status`.

It is one process and one SQLite file on one machine, for one developer who debugs their own apps and servers.

## 2. What the outside fixes

None of these can be redesigned; the design takes them as they are.

- **Android**: `ApplicationExitInfo` (API 30+) is read by a later launch. Its fields: reason, status, importance, pss,
  rss, timestamp, description, pid, and the trace stream (an ANR's text dump; a native crash's tombstone protobuf from
  API 31, from a buffer other apps' crashes overwrite, so it can be absent). Before Android 11 there are no records. A
  record holds no Java stack, so the SDK's uncaught-exception handler keeps one; before Android 11 the main
  process's handler's `fatal` line is a logged error at the throwable's frames, the one report such a crash leaves (a
  crash of the app's other processes before 11 leaves none, as they record no line). A record names no app version, so the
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
  vigil does not read. TestFlight and the App Store run the same binary.
- **Symbol files and the tools' answers**: R8's `mapping.txt` with its `# pg_map_id` header (ProGuard's mapping has no
  id); a dSYM's DWARF file found by LC_UUID; an unstripped ELF library found by its GNU build id. A name is right when
  R8's retrace, the NDK's llvm-symbolizer, c++filt, atos or swift-demangle gives it; their answers are recorded in the
  testdata by the scripts beside it.
- **The tombstone schema**: the field numbers of Android's `tombstone.proto` (platform/system/core/debuggerd/proto, at
  the tag android-14.0.0_r1) that the Tombstone reader reads, named where it reads them; none of the file is copied.
- **The Swift server ecosystem's APIs**: swift-log's `LogHandler`, which every logger call reaches with its level,
  message, metadata and its call's `file` (`#fileID` form), `function` and `line`; and swift-distributed-tracing's
  `Tracer` and `Instrument` (`InstrumentationSystem.bootstrap`), whose spans Hummingbird's `TracingMiddleware` and
  other libraries on that API start with no code of the server's: a route's span is named by its route's template
  (`/items/{id}`, seen with Hummingbird 2.29.0), carries `http.response.status_code`, and is set to an error status
  when the handler throws, not when it returns a 5xx answer. Its `Instrument` sees a request's headers, so the
  incoming `traceparent` and `tracestate` are read there. The W3C Trace Context's `traceparent` is a version, a
  16-byte trace id, an 8-byte parent span id and flags whose lowest bit says sampled; its `tracestate` is a list of
  `key=value` entries, each vendor's under a key of its own.
- **The reader**: an agent in a Claude Code session, through MCP or the CLI. Every tool's description is in every
  session's context, and every byte of an answer is tokens it reads: a tool and an answer each cost every session that
  meets them.
- **Stores**: nobody knows the moment a store releases a build, and a rollout can be staged or halted.
- **The box**: one Debian 13 machine, systemd with a watchdog, Caddy in front for TLS, one disk under
  /var/lib/vigil. Old app builds stay on phones for months.

## 3. Concepts and names

One name per concept, in code, SQL, CLI and JSON alike.

| Name | Meaning |
|---|---|
| project | one codebase; it has ingest keys, and its apps and servers are its services |
| service | one of a project's programs: an app's, named by its platform (`ios`, `android`), or a server's, by the name its server SDK is configured with, never `ios` or `android`; its kind is `app` or `server`, told by its name |
| release | (service, version, build): what an app's SDK reads from the build and its release step registers; a server's version, the commit its SDK is configured with, with no build |
| registration | CI's or a deploy step's record of a release's commits; never a deploy |
| instance | one running copy of a service: an app's **install** (one copy on one device, a random UUID the SDK keeps; never an account) or a server's process (a random UUID its SDK makes at the process's start) |
| session | one start of an instance: an app's launch with the SDK started in it, a server's process start |
| line | one log line an instance wrote: time, severity, message, attributes, and the trace and span it was written in |
| operation | one named piece of work with its outcome (`ok` or `failed`, with a reason), its duration and attributes, in a trace: an app's `Vigil.operation` and a server's span are both one; a **root** operation is one that began in its own process: every operation of an app, and a server's span with no parent or a remote one (its parent in another process, as its context says), which the server SDK marks `root` on the wire; a server's span is a root whether or not an app's operation is its parent |
| trace | the operations and lines of one trace id, across an app and the servers its requests reached |
| report | one platform report (an Android exit record or a MetricKit diagnostic, stored as the platform wrote it), or a logged error |
| logged error | a line at or above its service's threshold (`error` unless set), sent as a report of its own with its **site**, where it was logged: Swift's `#fileID`, `#function` and `#line`, the JVM's stack past the SDK, or a server's logger call's `file`, `function` and `line`; its **event** is an app's launch that logged it (sent once a launch with its count) or a server's one occurrence (5.4) |
| error | a report that is a crash, a hang or a logged error; a kill is a report, not an error, and a crashed session when the user could see the process (6.2); a logged error crashes no session |
| problem | what is always sent, whatever the sampling: an error, a kill the user saw, a failed operation, an operation past its time budget |
| sampling | which instances (an app's, by its install id) or traces (a server's, by trace id) send what is not a problem; a record's **weight** is the inverse of the rate it was sampled at, and a problem's is 1; a record is **sampled** when its install or trace was, a problem's too, and only sampled records are an operation's rate rules' population (6.3); a trace's decision is made where it begins and followed, at its rate, by every service it reaches, and the service whose rate made it is the record's **origin** |
| exposure | what a rate is over: an app's sessions, a server's root operations, each estimated by weight |
| group | the errors with one fingerprint in a service |
| unsymbolicated error | an error read while a symbol file its deciding frames need was missing or unreadable: it joins no group and is counted for its release (6.2) |
| deploy | an app's release whose `production` launches came from `liveInstalls` installs, its testers' included, or a server's release at its first production record; with its commit range |
| verification | the window after a deploy, over its exposure, ending in a verdict: pass, regressed or inconclusive |
| finding | one thing to do, with its subject, state, evidence and log |
| symbol-less binary | a binary of the app's own that a person declared, by its file name in a project, to have no symbol file and never get one (a vendor's library); its frames are read as a platform's are (6.2) |
| setup gap | a release step's missing part (a registration, a symbol file); computed when read, never stored |
| brief | a finding rendered for an agent: Markdown, bounded, deterministic |
| symbol file | what a release step uploads so frames resolve: an R8 mapping, a dSYM's DWARF file, an unstripped ELF library; found by the debug id inside it |
| credential | an ingest key (a project's: of kind `app`, which every app binary holds, or `server`, which only its servers' environments hold; `SendRecords` and `GetSettings` take both, each for its own platforms) or an API token (scope `ci` or `agent`) |

A finding's subject and state are enums, so a state that cannot occur cannot be written:

```swift
enum FindingSubject: Codable, Hashable {   // what a recurrence must match
  case group(id: GroupID, rule: GroupRule) // GroupRule: newError, errorReturned, errorRate, untracked
  case operation(service: ServiceID, name: String, rule: OperationRule)
                                           // OperationRule: failureRate, duration, volume, untracked
  case crashRate(service: ServiceID)       // an app's sessions
}
enum FindingState: Codable {
  case open
  case fixed(commit: CommitSHA, declaredAt: Timestamp, by: TokenName)
  case verified(byDeploy: DeployID, at: Timestamp)
  case dismissed(reason: String, by: TokenName, at: Timestamp)
}
enum FindingEvidence: Codable {           // what opened it, with the rate it was opened at
  case regression(Regression, deploy: DeployID, exposure: Exposure) // a deploy's look
  case untracked(Untracked)                // the daily pass: the subject's week
}
enum FindingLogEntry: Codable {
  case opened(Evidence, deploy: DeployID), openedUntracked(Untracked), note(String), moved(FindingState),
    recurred(Evidence, deploy: DeployID)
}
```

A transition is one pure function, `next(_ state:, _ event:, now:) throws(Refusal) -> FindingState`. Each refusal
(`fix` of a commit already deployed, `reopen` of a finding not dismissed) is a case of `Refusal`, worded once at the API.
Every subject is verified by a deploy, so no finding verifies itself.

A count is never a bare `Int` where sampling made it an estimate: what was received and what it stands for are two
types (`Sampled`, the records sampled, which a test's power reads; `Estimated`, their weights' sum, which a rate
reads), so a rule cannot divide the one by the other's exposure.

## 4. The data

SQLite through OneSQLite, which carries its own SQLite. A row's columns are read by name into the type the place asks for,
an id, a time or a plain enum by its raw value (`SQLiteRow.raw`, which refuses a value the type does not hold) and any
other value of ours by its Codable JSON (`SQLiteRow.json`; written through `OneRPCWire.encoder`, declared `JSONTEXT`, so
hazard 7's test tells it from text). Times are `Timestamp`, Int64 microseconds, so a nanosecond `Date` never meets a
microsecond column. The schema is version 1, its statements in Schema.swift run in one write with
`PRAGMA user_version = 1`, by `init` alone; every other command refuses a file of another version, 0 being a file
vigil did not make. No database is in use before
the switch, so version 1 is edited in place until then. Every command closes the database before it ends
(`Store.close`), which leaves every write in the file itself and no `-wal` beside it.

SQLite is enough because sampling bounds what is written: a service's rows a day grow with its rate and its problems,
not with its traffic, and its rate is lowered where they grow past what a day should hold (5.5, the status's
`rowsPastBudget`). Every query an agent's tool runs reads an index over (service, time) first, so its cost is the
window's rows, never the table's.

- `projects(id, slug UNIQUE)`, `ingest_keys(key, project_id, kind, created_at)` (`kind` `app` or `server`; `key list` names the newest of each),
  `api_tokens(name, hash, scope, created_at)`
- `services(id, project_id, name, kind, settings JSON, UNIQUE(project_id, name))`: made by the first record or
  registration that names it, sampled at 1; `settings` is what `service set` wrote (6.3): the sampling rate, the log
  threshold, each operation's time budget, and what an app's SDK is answered with; beside the rate, each rate it
  replaced with when (`replacedRates`), which ingest still takes for two days after (`rateHeldFor`: an install asks for
  its settings once a day, and a batch sealed before may wait a day on its device), so two changes within two days
  refuse no install that asked before both; a change drops the replaced rates past their two days.
- `releases(id, service_id, version, build NULL, registered_at NULL, commits JSON NULL, debug_ids JSON, app_binaries JSON NULL)`,
  `UNIQUE(service_id, version, build)`; a server's release has no build. `debug_ids` holds every debug id of the
  app's own the release named, with its kind and, when a report's frame said it, its binary's file name (`binaryName`,
  which a declaration of a symbol-less binary takes): the launch's (the iOS executable's UUID, the R8 map id) and those
  its reports' frames named in the app's own binaries (an embedded framework listed in `platform.ios.appBinaries`, an
  NDK library inside the APK, under `/data/app/`). System libraries are never the app's: a report names a dozen beside
  its own, and no upload can answer them. `app_binaries JSON NULL` is the binaries a production launch of the release
  listed (`platform.ios.appBinaries`), recorded once: a diagnostic of the release is grouped by them whichever build's
  launch sends it.
- `release_installs(release_id, install)`: an app release's first `liveInstalls` production installs, the rule's whole
  need, so it holds at most three rows a release and is never swept (it has no time to sweep by, and a third install
  added again after a sweep would deploy a release twice). `install` is the first 8 bytes of the SHA-256 of the
  release's id and the install's, as an integer (`installDigest`): it tells a new install from one seen before, names
  no install and links none across releases, so it may be kept past `keptDays`, as it must be.
- `deploys(id, release_id, at, previous_id NULL, range JSON, verification JSON)`, where `range` is
  `known([CommitSHA])` or `unknown(reason)` and `verification` is `watching(nextLookAt)` or `decided(Verdict,
  Evidence)`.
- `batches(project_id, batch_id, received_at)`, primary key (project_id, batch_id): an app's batch is stored once.
- `reports(id, service_id, release_id, instance, received_at, kind, dedupe_key UNIQUE, logged_at NULL, trace_id NULL,
  blob_key NULL, symbolication JSON, next_try_at NULL, group_id NULL, launch JSON NULL)`. `logged_at` is a logged
  error's own time, the instance's, which a brief's sample reads its instance's lines back from (5.3); a platform's
  report has none. `launch` is what the app's launch that sent it said of where it ran (whether it counts, its OS
  version and device model, the app's binaries on iOS: those the report's own release recorded, else the sending
  launch's `platform.ios.appBinaries`, and the rate its install was sampled at, none outside the sample, which a
  crash's session count reads), which grouping and the counts read beside the body; a server's report has none. `kind` is `androidExit`, `metricKitDiagnostic` or `loggedError`. `dedupe_key` is (install, pid, timestamp)
  for an exit record, the payload's hash for a diagnostic, (instance, batch, its place in the batch) for a
  logged error, an app's or a server's.
  `symbolication` is `waiting`, `done(Resolved)` (the worker read the report: its outcome, and its error's exceptions
  with their frames, each frame saying what its symbol file named), `raw(Unresolved)` (the body is no report the
  server reads, or its file is gone) or `failed(FailedRead)` (a file it needs could not be read: which, the attempts,
  and when it is read again, which `next_try_at` repeats, written with it, so the queue's query reads a plain index and
  parses no JSON); the table is the symbolication queue.
- `groups(id, service_id, fingerprint, title, outcome, first_release_id, UNIQUE(service_id, fingerprint))`,
  `first_release_id` the release of its first production report, which new_error reads: the fingerprint is the
  SHA-256 of the outcome and each exception's type with its innermost 5 deciding frames (function names, or the
  binary's file name and offset where none names one; no lines); the title the first exception (a logged error's
  site) and its message's first line; `outcome` its errors' (crash, hang, loggedError), which crash_rate's brief and
  the daily pass's order read.
- `instances(service_id, instance, host, first_seen)`, a server's processes alone, written once an instance: the host
  name its SDK sent, which `logs` and `trace` answer beside the instance, so an agent tells a cluster's machines apart.
- `lines(id, service_id, release_id, instance, at, received_at, severity, message, attributes JSON, trace_id NULL,
  span_id NULL, weight, context_of_report NULL, context_of_operation NULL)`, indexed by (service_id, at), (service_id,
  severity, at) and (trace_id), and by each `context_of_` where it is set: `at` is the instance's time, which a window
  reads; `received_at` its arrival, which the sweep reads; `weight` 0 for a line sent only as a problem's context (the
  report or operation it came with, whose row takes it when deleted, and the worker with the report's body), which
  counts nothing. The indexes over severity and trace come with their readers (stages 24 and 26).
- `operations(id, service_id, release_id, instance, trace_id, span_id, parent_span_id NULL, name, started_at,
  received_at, duration_us, outcome, reason NULL, attributes JSON, count, weight, sampled, origin_service_id, is_root,
  UNIQUE(trace_id, span_id))`, indexed by (service_id, name, started_at) and (trace_id), which come with their
  readers (stages 24 and 26): a sampled operation, and every failed one or one past its budget; on a server, with
  weight 0, one sent only as a held trace's context (stage 25: no app's operation is sent as context).
- Counts, written in the transaction that stores what they count: `session_minutes(service, release, minute,
  sessions_sampled, sessions_estimated, crashed_sampled, crashed_estimated)`, what was sampled (`Sampled`) beside its weights'
  sum (`Estimated`); the problem counts, whole (`WholeCount`), as every problem is sent and weighs 1 and a logged
  error's `count` feeds none (5.1): `error_minutes(group,
  release, minute, count)`, `group_releases(group, release, events)`, `unsymbolicated_minutes(release, minute, missing
  JSON, count)` (the unsymbolicated errors, by the sorted symbol files each lacked), `group_installs(group, hour,
  instance)` capped at `installsPerHour`, `group_shares(group, dimension, value, count)` over `os_version` and
  `device_model`, `operation_minutes(service, release, name, origin, minute, count, failed, over_budget, durations JSON, problems)`
  (`count`, `failed`, `over_budget` and `durations`, a histogram of fixed buckets, `durationBuckets`, by weight, from
  which a percentile is read, over the sampled operations alone, the rate rules' population, one row an origin
  (6.3); `problems` every failed or over-budget one however it came, a server's counted problems included (5.4),
  which `untracked` and the brief read; a name past the service's
  `maxOperationNames` is counted as `(other)`, 5.1), and
  `root_minutes(service, release, minute, count)`, a server's exposure.
- `findings(id, project_id, subject JSON, state JSON, opened_at, evidence JSON)`, `evidence` a `FindingEvidence`
  (the deploy whose look opened it with the regression it found and the rate it found, or the untracked subject's
  week), and `finding_log(id, finding_id, at, author, entry JSON)`: one log, so who moved a finding with which words
  is one read.
- `symbol_files(project_id, debug_id, kind, blob_key, uploaded_at)`, primary key (project_id, kind, debug_id)
- `tool_days(day, tool, token, calls)`: how often each agent tool is called.
- `symbolless_binaries(project_id, name, reason, declared_at)`, primary key (project_id, name): the declared
  symbol-less binaries, with why a person declared each

Bodies are files under `BLOB_DIR` (default `blobs/` beside `DATABASE_PATH`): a report's body and a symbol file; lines
and operations are rows. A row names its body by `blob_key`. A body is written to a temporary file and renamed over its
key, so a crash never leaves a short body that reads as whole; a write that fails deletes its temporary file (a full
disk would stay full of a 500 MiB upload that never got its name), and `serve` deletes at its start those a kill left
under `symbols/` (`serve: interrupted uploads deleted`), where nothing else deletes; a dated body's goes with its
day. What vigil creates is its user's and group's to read and no one else's: every command sets its umask to 027
at the entry (the admin commands run outside the unit and its `UMask=`) and sets the database, its `-wal` and `-shm`
to 0640 when it opens them, so a file made readable by all is private from the next command on. The database holds
the ingest keys, the tokens' hashes and users' lines. A dated body's key is `<dir>/<project>/YYYY/MM/DD/HH/…`, so the
sweep deletes a day as one directory, which also takes a body nothing names.

## 5. The surfaces

### 5.1 The apps' SDKs and their API

The SDK's surface is the same on both platforms: `Vigil.start(url, key)` (Android also takes `context`), first
thing at launch; `Vigil.log(severity, message, attributes)` with four severities: info, warn, error, fatal; and
`Vigil.operation(name, attributes)`, which begins an operation and answers it: its `traceparent`, the header the
app puts on each request the operation makes, so the server's side of it is the same trace, and its `end(outcome)`,
`ok` or `failed(reason)`, which records it with its duration (a second `end` records nothing). A line logged while an
operation runs carries its trace and span: the operation begun last and not yet ended, whatever thread or task logs
it, as neither a thread nor a task is the same thing on both platforms. An operation the launch never ended is
recorded at the launch's next start as `failed("not ended")`, under the launch that began it where that one was
outside the sample or the running launch is sampled at the same rate, else under the running launch, as an exit
record of the process before is on Android (vigil refuses a sampled batch at a rate replaced two days before, and the
record with it, and the running launch cannot know which rates vigil still holds), as a process that died inside it is a failure its user met; its duration runs to the last line its launch wrote, or is 0 if it wrote none
after the start. An operation named "" is not recorded, said in a `warn` line,
`vigil.operation status=refused reason=empty_name`, as vigil refuses one; nor one begun while 100 others run (a guess,
measured on no app), `reason=too_many_running`, as an app that never ends one would grow what the SDK keeps of them
past any bound. A line or an operation keeps its first 32 attributes ordered by key (by its Unicode scalars as sent, unnormalized: Swift's `<` on a String compares them normalized), as a Swift dictionary keeps no order. Its `traceparent` is
`00-<trace id>-<span id>-<flags>`, the ids random, the flags `01` for a sampled launch and `00` for any other; its
`tracestate` is `vigil=s:<service>;r:<rate>` (an app's service is its platform, `ios` or `android`), the rate written as the shortest decimal that reads back as it, in
plain digits with no trailing zero (`1`, `0.5`, `0.0001`), as `sdk/testdata/sampling.json` holds both SDKs to, and it
is none for a launch with no settings, whose rate is no rate vigil set. It brings
no dependency that pulls further libraries into an app, since it serves other apps too (a Connect client once brought
okhttp, moshi, coroutines, ktor-http and kotlin-reflect into one); the one allowed is Kotlin's own serialization
(kotlinx-serialization-json, which depends only on the Kotlin standard library, and its compiler plugin at the app's
Kotlin version, 2.2 or later, which kotlinx-serialization-json 1.9.0 and the plugin need; the
generated file and each of the SDK's files that names `kotlin.time.Instant` opt into `kotlin.time.ExperimentalTime`
themselves, so an app's build sets nothing). An app takes it at a tag of this repository (`v<major>.<minor>.<patch>`,
one tag for both platforms). `start` never fails the app: a disk failure stops recording for the launch with one line
(Android `System.err`, iOS `os.Logger`), but for the settings of an install id before a new one, which a launch takes
none of whether or not they could be deleted, said in that line alone; a line logged before `start` is dropped with one line; a failed send is
reported once per failure streak. What the device does never fails the app; one mistake in the app's own code
does, at its first run: a second `start` ends the app (Android throws IllegalStateException, iOS traps), since a second
recorder on the queue would seal the first's lines and count a second session. Only a disk that cannot be written stops recording (a file of the SDK's it cannot delete, too, where one left would be sent again: the operations running): an `install_id` file that cannot
be read as a lowercase UUID (empty, cut, a directory in its place) is replaced by a new id on both platforms, said in
a `warn` line, `vigil.install status=unreadable_id action=new_install`, since the server refuses a launch that
names none and stopping would stop every later launch. One process records, the app's own: an Android app's other
processes and an iOS app extension record nothing (below).

**What an install sends.** An install is sampled when the first 8 bytes of the SHA-256 of its install id, read as a
fraction, are under its service's rate; the trace ids it makes carry that as their sampled flag, and its rate in
vigil's `tracestate` entry with its service (`vigil=s:<service>;r:<rate>`), so a server follows it (5.4). A sampled install sends everything: its launch (a session), its lines, its operations and its problems. Any other
install sends its problems alone: a platform report that is one (on Android a crash, an ANR or a kill while
visible, as ingest reads it; an exit record that is none is not sent), a logged error, a failed operation and one
past its time budget, each with the last `contextLines` lines the device kept before it (a ring of the last lines,
which the SDK keeps on disk whether or not it sends them; an exit record of the process before goes with that
process's last lines), and those lines count nothing (`weight` 0): they are there for the agent who reads the
problem; a context that would carry its problem's batch past the cap is left out, as the problem is worth more. The
SDK's own lines (a trim, a refusal) of a launch outside the sample go the same way, as a later problem's context.
Android sends the exit record of the process before under that process's own launch, so its crash weighs as the
launch it ended (counted beside its session, or in no rate with its lines); a sampled one only at the rate the
running launch samples by, as vigil refuses a rate it replaced two days before, and the record with it: else under
the running launch. A site's logged error is sent once a launch, by every install, and an
operation's problem (a failure, or a run past its name's budget) once a launch for each name by an install not
sampled (a sampled one sends every operation), the first with how many times it came in the launch until it was sent, at the SDK's next tick (30 s; as the process crashes it is made a batch, which the next launch sends; a
launch killed before it sends it at the next launch with the count it had when written): an app's event is the launch that met it, and the `count` is shown in the brief and
feeds no count, as an app that fails in a loop would send thousands and one device's loop would outweigh every other
install's launches. A server counts occurrences instead (5.4), as its process lives for days. The settings come from vigil in every answer (`settings`: the rate, the threshold, each operation's
time budget), kept when the batch answered is the running launch's release (one an older release's launch left would
stamp them with that release, and the next launch would ask again), and `start` asks for them (`GetSettings`) when the last answer is older than a day (a guess, measured on no app), is
in the clock's future, or was given to another release, naming the launch's release, environment and install, which the deploy rule reads (6.1),
so every install, sampled or not, tells vigil once of each release it runs. A launch's sampling is fixed at its
start by the settings kept then: an install that has none yet (a new install id, made for one that could not be
read, takes none of the id before it), or whose last answer is older than vigil holds a rate
(two days, `rateHeldFor`) or in the clock's future, or kept in a file it cannot read, samples by none and sends its
problems alone, at the rate 1 and the threshold `error`, so a large app taking the SDK cannot flood vigil before it
has answered once.

Every batch goes to `POST /v1/SendRecords`, and the settings come from `POST /v1/GetSettings`, both with the project's `app`
ingest key as `Authorization: Bearer`, answered 200 and the batch's `batchID` with the settings, or a status and the error
shape, where 400 alone tells the SDK to drop the batch. Android sends gzipped (`java.util.zip`); iOS sends plain, as
Foundation has deflate and not the gzip frame. A batch is sealed on the device as the JSON it sends, and the
SDK deletes its oldest batches past the cap, so no batch is too large for ever: the Swift SDK before each send, the
Android SDK while vigil cannot take them (a send failed, or waits out its backoff), so a launch's large exit
records all go when it can. The SDKs' cap and
ingest's body limit are one number (`batchLimitBytes` in VigilWire), on the body as sent and as inflated; a
body past it is answered 400, since it will never fit, and the SDK drops it. The Swift SDK seals lines at 500 a batch, or sooner
before they pass half the limit, so long lines make more batches instead of one past it; a batch that would still pass
it (one line or one MetricKit payload past the limit) is never written, and a `warn` line of its own says what went.
A trim on either platform deletes log batches before starts and crash reports, oldest first within each, and says
what it deleted in one `warn` line of the same words on both, so one query reads both platforms' trims:
`vigil.queue status=full dropped_lines=N dropped_payloads=M dropped_starts=K`, a payload being a MetricKit
payload on iOS, an exit record on Android, and a logged error or a problem operation on both. A `warn` line also says the lines a previous launch left unreadable (a
last line cut by a kill, a launch file it cannot decode). An iOS executable linked without an LC_UUID ends the app at `start`, as an Info.plist without
a version or a build, or with an empty one, does: no dSYM could be found for its frames, and vigil refuses a launch
that names an empty release with 400. An Android app with no `versionName`, or an empty one, throws at `start` for the
same refusal.

- **One source.** The API is a OneRPC schema under sdk/swift/Schema/v1, plain Swift no target compiles:
  `SendRecords`' and `GetSettings`' inputs and outputs, the types their fields hold, and the error shape
  (`ErrorBody`). Gate's GenerateAPI writes from it, with OneRPC at an exact tag and sdk/swift the root its paths
  follow from, `API.generated.swift` in VigilWire (the types and the client the Swift SDK calls; a target of
  sdk/swift/Package.swift and of the root Package.swift, so the SDK still takes nothing from outside, and the server
  takes sdk/swift by path for it), the server's `API.server.generated.swift` in VigilWireServer (`oneRPCAnswer` and
  the handler protocols, so a method the server does not handle does not compile; a target of sdk/swift/Package.swift
  alone, which HTTP alone takes, as no app needs it), and the Android SDK's `Api.generated.kt` (kotlinx.serialization
  types and the client, each `internal`, so an app that takes the SDK can name none of them). GenerateAPITests, in the
  gate's tests, fails while a generated file differs from what the schema generates. The wire format (JSON names, a
  missing or null key refused unless its field is `T?`, numbers, times) is OneRPC's and is tested in OneRPC on every
  shape it writes: no test here holds it, and no coder of it is written here.
- **The batch.** `batchID` and the launch's `installID` are lowercase UUIDs; `launch` holds `version` and `build`,
  `environment`, `osVersion`, `deviceModel`, `sampled` with the `rate` it was decided at, the `threshold` its logged
  errors were sent at, and `platform`, which is
  `ios`, `android` or `server` (its service's name and its process's `host`) with what that platform alone has, and
  which names the service; a record may carry its own `sampled`, `rate` and `origin`, a server's always do (its
  records differ within one batch, each trace decided on its own), an app's take the launch's; `records` is the
  batch's records, each a `line`, an `operation` or a report (an `androidExit`, a `metricKitDiagnostic` or a
  `loggedError`), and a line sent as a problem's context names that problem's place in `records` (`contextOf`). An install with no settings yet sends `sampled` false at the rate 1 and the threshold `error`.
  Ingest (`Ingest.plan`) refuses with 400 a batch whose ids are no UUIDs, an empty `version` or `build` (no release is
  named ""), a rate outside (0, 1], or a sampled launch's rate its service has not held in the last two days (its
  settings' `replacedRates`: the app key is in every app binary, and a forged rate would be a forged weight; a launch
  outside the sample sends nothing its rate weighs), an exit record's `traceBase64` that is no base64 or a number of its past Android's
  32 bits, a logged error under the batch's own `threshold` or whose JVM site holds no frame, a trace
  or span id that is not the lowercase hex digits of its length, or a line's trace id without its span id or the
  reverse, a line's `contextOf` that names no report or operation of the batch, or one a sampled launch sends (it sends every record of itself), a line or a `launchStart` of a launch outside the sample that is no
  problem's context (it would count where it was never sampled), a count under 1 or a negative duration, a threshold
  or an outcome or a logged error's severity it does not know, each naming its field's path; it skips a line of a
  severity it does not know, counted in the batch's journal line (`unreadable`); an `environment` other than `production` counts nothing; a key
  it does not know is ignored, so a later SDK's new field or list reaches an older server as nothing, never as a
  refusal. A batch without a field the schema does not write `T?`, or of a platform or a record of no known kind, is a
  400 too, OneRPC's, which names the field; a body that is wrong as a whole, or that holds a fraction or a number past
  Int64 in an integer field, whose place Foundation's decoder does not give, has no field to name, and its answer no
  `source`.
- **The answer** to a stored batch, now or before, is 200 with its `batchID` and the settings. An SDK takes nothing
  else for stored: a 200 without the `batchID` is the answer of something in front of vigil (Caddy gives an empty
  one where no route matches), which stored nothing, and the batch waits as after a 5xx. Deleting it would lose every
  report while one line of the Caddyfile is wrong.
- **A sampled launch is a session.** A sampled install's SDK seals a batch at `start` with `launchStart` true, whatever
  else the launch does; later batches of the launch have it false. The server counts a session, of weight `1/rate`,
  when it first stores a production batch with `launchStart`, so a retry (same `batchID`) counts nothing; an install
  not sampled sends no `launchStart`, and its crash is counted for its group and for no session's rate, as crash_rate
  reads the sampled installs alone, whose sessions and crashes are one population.
  A process Android starts on its own is a launch like one the user starts, and a session: Android starts the top
  activity's process again, with the same intent, when the process died in native code before the activity was
  resumed and its death reached the activity manager before debuggerd's report of the crash did (API 34: `Start proc
  … for top-activity` a few milliseconds after `has died`, with no `Force finishing activity` between), so an app
  that crashes there is at times counted two sessions and two crashes for one tap, which is what its user saw.
- **A logged error** is `at`, `severity`, `message`, `count` (its site's times in the launch) and `site`: `swift`
  (`fileID`, `function`, `line`) or `jvm` (`frames`, innermost first, at most 8, each `className`, `method`, `file?`,
  `line?`). Each SDK sends one a launch for each site, the first at or above the threshold logged there, in a batch of
  its own; the line itself is a line as any other. Swift's `log` takes `#fileID`, `#function` and `#line` as default
  arguments, which a logger of the app's own forwards (DESIGN.md); Kotlin's takes `Throwable().stackTrace` at the
  threshold and above alone, past the frames of the SDK's class by its name at run time (R8 may rename it), so a
  logger of the app's own is a frame of the site. The SDK's own lines (the `vigil.*` lines, and the crash handler's
  `fatal` where an exit record or a MetricKit payload reports the crash) send none; on Android before 11, which keeps
  no exit record, the handler's `fatal` is a logged error at the throwable's frames (none for a throwable with none).
- **An operation** is `name`, `traceID`, `spanID`, `parentSpanID?`, `start`, `durationMs`, `outcome`, `reason?`,
  `attributes` and `count`; an app's operation is a root, as no request reaches an app. Its name is the app's own
  words, at most 128 bytes, as is an attribute's key; a value at most 1,024 (both a guess, measured on no app). A
  service has at most `maxOperationNames` (200, a guess, measured on no app) names, an app's and a server's alike: an
  operation of a name past them is stored and counted as `(other)`, its own name kept as an attribute, and `status`
  says so (`tooManyOperationNames`), as a name that holds an id or a raw path would grow the counts with traffic.
- `platform.android.r8MapID` is left out for a build R8 did not process.
- A time is OneRPC's, `Date` in Swift and `Instant` in Kotlin, the milliseconds since the epoch on the wire (`at`).
  A time outside the years OneRPC takes is its 400, which names the field in `source` too, so the SDK drops the batch.
  `Timestamp` (Int64 microseconds) holds every time inside them.
- `payloadJSON` keeps MetricKit's bytes exactly as Apple wrote them; the server decodes only the fields it reads. A
  payload names its own app version and build, which are its release, whichever launch sent it.
- `traceBase64` is the exit record's trace stream as Android wrote it; only the server decodes a tombstone, so
  neither SDK carries a protobuf library. A native crash's tombstone carries more than its crash: debuggerd writes in
  the process's logcat tail (`log_buffers`), its open files' paths (`open_fds`), its command line and the memory beside
  each thread's registers (`memory_dump`) or beside the fault (the signal's `fault_adjacent_metadata`), any of which
  may hold a user's data. Ingest keeps of it only the fields of Android 14's `tombstone.proto` that are none of those
  (Reports' `kept`; Tombstone's `KeptFields`): the signal, the causes, the threads' stacks and registers, the mappings
  and the abort message. A field a later Android writes is left out until it is read and named there, and a signal,
  thread or threads entry that is no message is left out whole, so a tombstone the worker reads is never kept with any
  of them. A native crash's trace that is no tombstone is not stored at all, the record saying why
  (`trace_left_out`), since it may hold the same. An ANR's text dump, every thread's stack, is kept as it came.
- Once the API is frozen (stage 27), a released method takes no field more, a `T?` neither, and none is renamed or
  retyped (`generate` refuses each): a new kind of record is a case of its enum, and any other change a method of
  another name, as a release sends what it was built with for years.

The SDKs differ where the platforms do. Android reads `getHistoricalProcessExitReasons` at `start` on its own thread
and sends each record it has not sent, at once, with the launch's `start` where the install is sampled (and trims past the cap), since an app
crashing at start never reaches the 30 s tick that seals and sends its lines; it plants `vigil\n<version>\n<build>` as the process state summary; it
reads the R8 map id from a frame of its own code; its uncaught-exception handler keeps the `printStackTrace` text,
and the launch that reads the record of that pid puts it in, waiting a day for the record, since Android writes it a
moment after the process dies. Only an Android app's main process records: another of its processes
(a `:remote` service, WorkManager's or LeakCanary's, whose `Application.onCreate` calls `start` too) plants its release
and keeps an uncaught exception's stack in the main process's directory under its pid, which the main process's next
launch joins to Android's record of it, and drops its lines with one line; two processes on one queue would delete
each other's files and count two sessions a launch. Only an iOS app records, for the same reason: in an app extension
(a `.appex`, whose container is not the app's) `start` records nothing, said in one line, and its lines are dropped, said
once. iOS subscribes to MetricKit and sends each diagnostic payload; its environment is `debug` where the app's
build compiles the package with `DEBUG` set (the doc comment of `Vigil` says which builds do), else `production`;
it sends its executable's LC_UUID and the bundle's binaries (`platform.ios.appBinaries`), since a payload names a
frame's binary but not whose it is. Android's debuggable build is `debug`, any other `production`.

What the Android SDK reads from the device or the app is read up to a bound, so no batch it seals passes the cap and
no read holds the app: a line's message, its stack included, is cut at 65,536 characters, and the launch's lines are
sealed once they pass 1 MiB as well as at 500 lines; a record's trace is read up to 2 MiB and left out past it (a cut
tombstone reads as nothing); a kept Java stack is cut at 131,072 characters, a record's description and process name
at 1,024, the launch's version, device model and OS version at 256; a summary past Android's 128 bytes is not planted,
and its records name no release; vigil's error answer is read up to 64 KiB; a record's trace is read only for
a record not already queued, as Android returns its whole history at every launch; a record is known by its pid and
time, not by the newest time queued, which a clock once wrong ahead would leave hiding every later record. A batch past
the cap is never sealed, and a `warn` line counts those that went; one on the disk past it (an older SDK's) is deleted
unsent, its lines counted as a trim's are. A send HttpURLConnection refuses by throwing (a header with a line
break, a permission) is a failed send, said once a streak, and a batch refused with 400 is deleted, said in a
`vigil.send status=refused` line once a launch for each reason (a launch vigil refuses would otherwise send that line,
refused in turn, at every tick), and a URL that is none or not http's or https's fails no
`start`: every send waits; any other runtime exception on the SDK's thread (Android's, across IPC) stops recording for
the launch with one line, as a disk failure does. A sealed batch file the SDK cannot decode is deleted unsent, said in
a `vigil.send status=refused` line, and a settings call refused with 400 in a `vigil.settings status=refused` line
(asked again at the next launch); a launch or line file it cannot decode is read as nothing, counted in the next
launch's line. OneRPC decodes a file as it does a body, so one that lacks a field not written `T?` (an older SDK's) is
such a file.


### 5.2 CI and deploy steps

- `POST /api/v1/symbols?project=` with the symbol file as the body (at most 500 MiB: a length
  declared past it is refused before a byte is read, and a body is cut where it passes it) and a `ci` token. The server
  reads the id from the file (the R8 mapping's `# pg_map_id`, each Mach-O slice's LC_UUID in lower case, an ELF's
  whole GNU build id in lower-case hex, as a tombstone's frame names it), so a release step needs bash and curl and no
  vigil command, and answers the ids it read. A mapping without `pg_map_id` is refused: nothing in the app would
  name it; so is a stripped binary, which names no line. The body is stored once per id, under
  `symbols/<project>/<kind>/<debug id>`, an upload of the same kind and id replacing it.
- `POST /api/v1/releases?project=&service=&version=&build=` (a server's without `build`) with the commits, newest first, as the body, one whole SHA (40 or
  64 hex digits) a line as `git log --format=%H -n 1000` prints them (LF or CRLF), a line of anything else refused: a
  registration. The step needs no previous release's name: a range starts after the previous deploy's newest commit,
  of the same service, which must be among them. An app's
  release step sends it last, so a release whose symbol files were refused is not registered; a server's deploy step
  sends it before the new release starts, so the deploy its first record makes has its range. It never makes a
  deploy, and CI never waits for a verdict. `service=` is `ios` or `android` until stage 25 takes a server's
  registration: any other name is refused, as a typo would register nothing the apps send.
- `project create` prints the curl calls, the apps' SDKs' start call and the server SDK's configuration.

### 5.3 The agents

An agent gets vigil's answers, never its database: no SQL, no free text. Report text is client input, and whatever
an agent can run, a crafted message can ask it to run; so client text in any answer is fenced and marked untrusted.
What an agent needs and the brief lacks goes into the brief.

Every answer is read as tokens by a session that pays for each one, so each is the least that lets the agent act and
says how to get more: a summary first, the detail by a query that names it, every answer bounded by rows and bytes and
saying what it cut. An answer is lines of text, one record a line with its fields in a fixed order, under one line that
names the fields, never a JSON object a record: the keys repeated on every record are most of such an answer's bytes.

One rule holds for a client's or an agent's text on every surface (the brief, a tool's answer): no character a terminal or an editor acts on rather than shows reaches it, each a question mark
in its place, by Unicode category (`isActingCharacter`: a control but tab and line feed, a format character such as a
bidirectional override or a zero-width one, a line or a paragraph separator), since an ingest key is in every app
binary and such a character reorders, hides or erases the words beside it. One function replaces them,
`withoutActingCharacters`, at each surface's one exit rather than field by field, so a new field cannot miss it: the
brief's fence, and the writer of every tool's answer. In a line of an answer a client's or an agent's text is a quoted
string with its quote, backslash and line feed escaped, so it can end no field and begin no line; the line that names
the fields marks which of them are a client's (`untrusted`).

- **One tool table** (the `Tools` target), read by both the CLI (`vigil <tool> --<parameter> <value>`, with
  `VIGIL_URL` and `VIGIL_TOKEN`) and MCP (`POST /mcp`, an agent token), and the one function that answers a
  call serves both. MCP keeps numbers as written (a whole number read as Int64, another through Decimal) and trims
  arguments. The CLI prints the answer's body, and exits 2 for a refusal the call caused (a 4xx), 1 for the server's
  or the network's. Each tool's description is one or two sentences, as every session holds them all.
- **`status`**, the first call of a session: for each project and service, its newest deploy against the one before
  (the verdict, the exposure, the crash rate of an app, the error and failure rates, the three operations whose rate
  or p95 moved most, three being a guess, measured on no app), the open findings by rule, and the server's own status: what no finding holds, so no agent has
  it as work, decided from values by `standingStatus` (the `Findings` target) and each worded once: `reportsWaiting`
  (reports waiting over 10 minutes, `backlogStaleAfter`), `reportsFailed` (reports whose read failed), `unsymbolicated`
  (a service's unsymbolicated errors of the last week, with the files they lacked, 6.5), `noSignal` (nothing ever
  arrived for a service), `staleSignal` (nothing for 24 hours, `signalStaleAfter`), `noDeploy` (a service sends, and no
  release of it became a deploy), `unsettledFix` (a fix no deploy settled, 6.5), `setupGap` (a release step's gaps, by
  the setup item's id),
  `tooManyOperationNames` (a service past `maxOperationNames`, with its newest names counted as `(other)`) and
  `rowsPastBudget` (a service that stored more rows a day than `rowsPerDayBudget`, with the
  rate that would have kept it under, of the origin whose traces made most of its rows: a server's rows from an app's
  traces are lowered by the app's rate, not its own). At most about 2 KiB (`maxStatusBytes`, a guess, measured on no app); a project past it is one line naming
  `status --project`.
- **Work**: `findings [--all] [--cursor <id>]` begins with one line saying how many status lines stand, read with
  `status` and never repeated here, as a session calls both, and lists what an agent can start
  now: open findings, and each project's setup item while it has a gap; one line a finding (id, project, service,
  rule, subject's title, opened, the rate it was opened at). A page holds 50 findings (`maxWorkRows`) by id; its last
  line names the cursor of the next (the findings after that id), and the setup items come on the page that ends the
  findings. `brief --id`, `fix --id --commit` (refused for a commit a deployed
  release registered; the commit is required, a whole SHA, as MCP runs no git and a short one matches no registered
  commit), `note --id --text`, `dismiss --id --reason`, `reopen --id --reason`. An id is a finding's number or
  `setup-<slug>`. A note's text and a verb's reason
  hold at most 16 KiB (`maxVerbTextBytes`, the tool table's, so the CLI and MCP refuse a longer one in the same words):
  a finding's brief shows its log. A verb is a POST whose arguments are its body,
  one JSON object as MCP's tools/call takes (the CLI sends it so; a query's arguments are the URL's query), since the
  HTTP parser answers a URL past its length with no words; it is
  counted in its own transaction; a refused one is counted after it.
- **The setup item** is `setup-<project slug>`. A gap is a production release's (one a production instance sent; a
  batch of another environment names no debug id, as a debug build's binaries are not the release step's): a deploy with no registration, or
  a debug id of the app's own with no symbol file. Its brief lists each gap with the step that fills it, the project's name in the step's URL. A missing
  symbol file has two ways out, and the gap's step says both: the release step uploads the file, or, for a binary
  no symbol file exists for (a vendor's library shipped stripped), a person declares it symbol-less with the admin
  command the step writes out, the project's and the binary's names filled in (`declareCommand`; only for a native
  binary whose name a frame said and `isBinaryName` takes, so a name a client crafted writes no word of the step).
  A declared binary's ids are no gap, in every release, those that named them before the declaration too, as a gap
  is computed when read. An R8 mapping has no such way: the app's own mapping is always the release step's to
  upload. `fix`, `note`, `dismiss` and `reopen` refuse the setup item, saying it leaves the list when
  the missing file is uploaded, its binary declared or the registration arrives. Until then, the errors that need
  the file are unsymbolicated (6.2): they open no finding, and their release's deploy neither passes nor verifies a fix (6.4),
  which `status` says with their count and the files.
- **The brief** is a `Brief` value (the `Brief` decision target) built from values and rendered to Markdown, at most
  8 KiB (`maxBriefBytes`, a guess, measured on no app: the 64 KiB before it was most of a session's reading), the same bytes for the same data (no time relative to now, no locale). Its sections:
  Verdict (the look's or the daily pass's numbers, estimated, with those sampled beside them), Suspect commits (the
  deploy's range), Subject (a group's title, first release and events by release; an operation's count, failure rate
  and p50 and p95 by release, and its most frequent failure reasons), Earlier findings (of its subject), Crashes by
  group (for crash_rate: the deployed release's crash and hang groups, as an app that logs many errors would push its
  crashes out of the list), What its events ran on, Samples (the subject's first read report or operation and its
  newest, each with its trace's operations and its instance's last 15 lines in the 10 minutes before it, by the
  instance's clock, which wrote its lines too, as an error logged offline arrives long after; a platform's report,
  which a later launch sends and only an exit record of which has a time of the client's, by the 10 minutes before it
  arrived), Missing (the release step's gaps of the releases it names, and what was cut), Notes (the log), Next (the
  queries that read further: `trace`, `logs`, `event`, each with the arguments that name this finding's). The brief
  tool answers it as the body (`text/markdown`), which MCP hands the model and the CLI prints; its refusals keep the
  one error shape. Every text a
  client or an agent wrote (titles, messages, frames, versions, devices, debug ids, lines, attributes, notes, reasons) is cut
  by bytes and stands only inside a fence marked `untrusted`, its backticks made apostrophes and every
  acting character a question mark (above), so a quote is no longer than its cut, and it can close no fence and
  write no heading or instruction of the brief's; a list past 5 rows shows 5, the newest (5 is a guess, measured on no app). To fit, the rendering keeps fewer samples,
  frames, lines, notes and gaps in steps down to a floor every list and text of which is cut by count and bytes, and Missing
  says what was cut. `brief --id setup-<slug>` lists the setup item's gaps with their steps (the words `Setup`'s
  `Gap.step` holds for `status` too) and, under a missing symbol file, the ids of the newest 3 reports
  (`maxLackingReports`) with a kept body one of whose frames lacked it, each read with `event --id`: an unsymbolicated
  error is in no group, so no query lists it, and the brief is where whoever fills the gap finds the bodies 6.3 keeps.
  Each rule's golden file is server/testdata/brief/<rule>.md, rewritten by `RECORD_BRIEFS=1` on BriefTests.
- **Five queries** with typed, closed parameters, each needing what it reads (a service, a window, a name), so none
  answers a whole table: `groups` (a service's groups with their `outcome`, events and installs by release; with
  `--group`, its newest event ids and its count by hour), `operations` (a service's operations by name: count, failure
  rate, over-budget rate, p50 and p95 by release; with `--name`, by hour, and its failure reasons), `trace` (one trace
  id's operations as a tree and its lines, across the app and the servers, in time order), `logs` (a service's lines
  in a window of at most 24 hours (`maxLogsWindow`), filtered by a minimum severity, an instance, an attribute's value
  (`--attr key=value`) or a text the message holds, 50 lines a page by default and at most 200 (`maxLogsPage`; the
  window, the page and its bound are each a guess, measured on no app), paging by the time
  of the last and how many at that time were shown), and `event --id` (a report's body beside its resolved frames, cut
  to fit, saying it was cut). A query exists only where the brief cannot know the window. Counts are by whole minutes
  (installs by whole hours), each an estimate with those sampled beside it. Every answer's head line says `no data` for
  empty (zeros read as a quiet hour), where a partial window starts, and what cut it; a window past retention is a
  refusal. A window is `from`/`to`, the last 24 hours when left out, echoed in the head line.
- **One error shape** everywhere, App Store Connect's: `errors[]` of status, `code`, title, detail, `source.parameter`,
  and `meta.retry_after_seconds` in the body (and in `Retry-After`), since MCP hands a model the body alone. `code`
  is an enum, `ErrorCode` in server/Sources/HTTP/Errors.swift, which lists them: `QUERY_TIMEOUT` is never retried
  unchanged, `BUSY` is retried after its time. Its privacy thresholds and noise are not
  taken: they would hide what debugging needs.
- Agent reads run on the pool's read-only connections, each interrupted past `queryTimeLimit` (10 s) and answered
  `QUERY_TIMEOUT` (504; the CLI exits 1, as the call was no mistake); a reader in WAL mode never waits on the writer,
  so a read answers `BUSY` (503, retry after 10 s) only when other reads held every reader for that whole time and it
  never ran (the lever's `crowded`). The interrupt is held on a Store of the test's own, and the answer through the entry
  points by `DATABASE_FAILS_WHILE`'s `late` (5.5), since a read that really runs 10 s is no test.
- **Every tool call is counted**, refused ones too: a journal line (tool, token, duration, outcome, the answer's
  bytes) and a `tool_days` count, in the call's own transaction for a verb that writes, and in one of its own after a
  query, whose read runs on the read-only pool. `vigil-admin tool-calls` prints each tool's calls and bytes over
  the last 30 days, so a query nobody calls is found and removed, its answer moved into the brief if a brief needs it.
- **No page.** The server serves no HTML, signs no one in and keeps no session (`GET /` is a 404 of the one error
  shape); configuration is the CLI and the environment. A `HEAD` of any path is answered as its `GET` without the
  body, so an uptime probe that sends one reads the status a GET would and writes no `api: refused` line.

### 5.4 The servers' SDK

A server takes `VigilServer`, a Swift package of this repository's (sdk/server), at the same tag as the apps' SDKs.
It is a swift-log `LogHandler` and a swift-distributed-tracing `Tracer` and `Instrument`, bootstrapped at the
server's entry beside whatever handler the server already logs to (`MultiplexLogHandler`), so every logger call and
every span Hummingbird's `TracingMiddleware` and other libraries on that API make reach it with no other change to the
server's code. It is configured with the vigil URL, the project's `server` ingest key, its service's name, its
version (the commit) and its environment, and makes an instance id at each start. It takes swift-log,
swift-distributed-tracing, AsyncHTTPClient and VigilWire alone (the gate's dependency check holds the list):
AsyncHTTPClient sends, as URLSession on Linux is FoundationNetworking, a separate implementation over libcurl.

It speaks the apps' wire: `GetSettings` at its start and daily, naming its release, environment, instance and host,
which also answers it the project's app services' rates, each with those it replaced in the last two days (the
carried rates it follows), and
`SendRecords` batches of `platform` `server`, each with a `batchID`, so a batch sent again is stored once. Its settings
(the rate, the threshold, each operation's time budget) are vigil's, set by `service set` as an app's are, so a
server's are changed without a deploy; until it has them it sends its problems alone. Its queue is in memory, sent
every few seconds and at a graceful stop: a process that dies loses the records of its last seconds, as a server's own
crash is not vigil's to see (9). The queue holds at most `serverQueueBytes` (64 MiB, a guess, measured on no
server): past it the oldest records go, and a `warn` line of its own in the queue says what went in the apps' words,
`vigil.queue status=full dropped_lines=N dropped_payloads=M dropped_starts=0`, so one query reads every SDK's
trims. A logger call and a span's end hand their record over and return: neither waits on the queue, the network or a
lock held across a send, and neither throws, as both run on the server's request path. The SDK's own sends make no
record: its AsyncHTTPClient is handed no Logger, and each send runs in a `ServiceContext` the SDK's own `Tracer`
knows as its own, for which it makes no span, so a send can never be traced, sent and traced again. An `app` key is refused for a server batch, and a `server` key for an app's, as
any app binary holds an app key and one forged record would make a service or deploy a release.

- **A line** is each logger call at its handler's level or above: its time, its level read into the four severities
  (`trace`, `debug`, `info` and `notice` info, `warning` warn, `error` error, `critical` fatal; swift-log's `notice`
  is a normal event worth noting, not a warning), its message, its metadata as attributes, and the trace and span the
  call was made in. One at or above the threshold is also a logged error, its site the call's `file`, `function` and
  `line`; a server's event is one occurrence, so `error_rate` reads occurrences over roots.
- **A span** is an operation: its name, its outcome (failed when its status is an error, with its message as the
  reason, or when its `http.response.status_code` is 500 or more, as a handler that returns a 5xx answer sets no
  error status; else ok), its duration, attributes, trace, span and parent. A span with no parent, or whose parent
  came from another process in a request's `traceparent`, is a root, marked so on the wire, and the roots are the
  server's exposure: a request an app's operation made is a root of the server it reached, so exposure does not
  shrink as an app wraps more of its requests, and it is decided where the span is made, as the app's side of the
  trace may come later or never.
- **Sampling** is decided once, where a trace begins, and followed at the rate it was made at by every service the
  trace reaches: nothing samples twice. A trace an app began comes with the app's decision, the `traceparent`'s
  sampled flag and vigil's own `tracestate` entry, `vigil=s:<service>;r:<rate>` (the app's service and its
  rate as a decimal fraction, which an app's SDK writes), so a sampled install's request is sampled on every server it
  reaches, at the app's rate and with the app's service as its origin, and a flag of 0 sends its problems alone
  there too. The entry is followed only when its rate is one that app service held in the last two days, as
  `GetSettings` answered: any caller can send headers, and a forged rate would be a forged weight. A trace with no
  such entry, or one not followed (a flag set by another vendor's tracer, a rate no app service has), is decided by
  the server itself, its trace id kept: by its trace id's first 8 bytes, as a fraction, under the server's rate, the
  same test on every server, so a trace is sampled on all of them or none, with the server as its origin, and its
  outgoing `tracestate` carries the server's entry on. A server's own rate so bounds only the traces that begin there:
  its rows from an app's requests are lowered by the app's rate (`rowsPastBudget` names it). Each record goes with its
  `sampled`, its `rate` and its `origin`, from which ingest sets its weight (6.1).
- **A held trace.** The SDK holds a local root's spans and the lines written in them until that root ends, then
  sends all of them when they hold a problem (a failed span, one past its budget, a line at or above the threshold)
  and else by the sampling, so a problem's request comes whole and a sampled one too; the lines and spans sent only as
  a problem's context have weight 0. A trace outside the sample is sent whole for a problem only while its site's
  logged errors and its operation's failures are under `problemTracesPerMinute` (5 a minute each, a guess, measured on
  no server) whole traces in the minute; past it the SDK sends, at the minute's end, one count record of the site or
  the operation name with how many more came, which ingest adds to the minute's counts (`error_minutes`,
  `group_releases`, `operation_minutes`' `problems`) and stores no row for: a server's loop would otherwise send every
  request whole, and its counts stay whole. A sampled trace is sent whole whatever the cap, as `failure_rate`'s
  population is the sampled traces and a cap on them would bias it. A trace held past `maxHeldTrace` (60 s, or 1,000 records; a guess, measured on no
  app) is decided on what it holds and the rest follows that decision. A line written in no span is sent when it is a
  problem, with the last `contextLines` lines of the process before it (a ring in memory), and else by the rate on its
  own hash.
- A server's deploy step registers its release (5.2) with `service=` and `version=` its commit; no build.

### 5.5 Server admin

`vigil-admin` runs the `vigil` binary with the service's settings and user: `init` (makes the database and
the blob directory, once, at install, and refuses a `DATABASE_PATH` that holds a file; no other command makes either,
so a path written wrong is refused and never served as an empty database), `serve`, `project create|delete
<slug>` (delete takes its rows, files and keys; a project's and a token's name is a lower-case letter, then lower-case
letters, digits and hyphens, 64 at most, `isName`, since it stands bare in a URL's query, in `setup-<slug>` and in the
commands the brief and `project create` print), `key create [--kind app|server]|list|revoke` (`app` unless named; `list` prints how to send with the
newest key of each kind), `token create <name> [--scope ci|agent]|list|revoke` (a token is shown once), `binary declare <project> <name> --reason
<text>|list <project>|undeclare <project> <name>` (a symbol-less binary, 6.2: the name is the binary's file name as
the setup gap shows it, `isBinaryName`: ASCII letters, digits and `._+-`; the reason holds `maxVerbTextBytes`; no
tool and no token declares, as it changes what every later crash of the project is grouped by; the table's row holds
the reason and the time, and `serve`, which sees the table change within a tick, journals `binary: declared` and
`binary: undeclared`, since an admin command is another process whose output no journal keeps; a change made while
serve is stopped is journaled by systemd-run's own line alone), `service list <project>|set <project> <service>
[--rate <fraction>] [--threshold <severity>] [--budget <operation>=<ms>]` (the settings an app's SDK is answered with
and ingest samples by, 6.3: no tool sets them, as they change what every later record of the service is judged on;
`serve` journals `service: set` with the old and the new values), `tool-calls`, `version` (the commit the binary was built from, `-dirty` after it when the checkout had changes; the
manifest hands the build's `VIGIL_VERSION` to the one C target, `CVersion`, as a macro, and any other build says `dev`), `help`.
Built with swift-argument-parser; a mistake is answered in the command's own words with exit 2, and an unknown project
is named. A setting a command cannot work with is refused before it does anything, exit 2, in words that name the
setting, its value and the fix, never a library's error alone: a `DATABASE_PATH` whose directory does not exist or
cannot be written, that is a directory, a file the user cannot write, no database or no file at all (but for
`init`); a `BLOB_DIR` that does not exist (but for `init`, which makes it) or takes no file (every command writes and
deletes one file there, so a batch never meets it first as a 500); a
`LISTEN_ADDR` that is not `<host>:<port>` split at its last colon (an IPv6 host stands in brackets), whose port is
past 65535, where another process listens or whose host is none of the machine's (HTTP hands the entry a
`ListenFailure`, so NIO's errors stay in HTTP); a `PUBLIC_URL` that is no http or https URL with a host. It reads `DATABASE_PATH`, `BLOB_DIR`, `CLOCK_FILE` (the acceptance tests' lever on time, a
path: every vigil process's clock stands at the instant the file holds, in microseconds since the epoch,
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
with) and `NOTIFY_SOCKET` (systemd's: `READY=1` once serve listens,
`WATCHDOG=1` after each tick's passes, which `WatchdogSec` waits for). `/health` answers `ok` with the backlog (reports waiting, and failed reads), and 503 with the reason in the journal when the
database does not answer: it reads the backlog in a write transaction that writes nothing, since a reader's snapshot
answers beside a writer that fails, and ingest needs the writer; so it waits while a long write holds the writer. Each refusal and decision is one JSON journal line (`ingest: refused` with the `project` once its key named one, `ingest: old format refused`, `api: refused` with the `token`'s name once it was read and the `project` the request named,
`verdict`, `untracked`, `sweep`; `serve: caught up` once the start's passes ran), so a run can be explained from the journal. Every line on stdout is JSON with `time`
(UTC to the millisecond, `2026-12-11T07:27:18.123Z`, so the lines of one second keep their order), `level` and `msg`;
a line the journal does not take (a full disk, a reader gone) is dropped, and serve ignores SIGPIPE, so no write of
a line ends the server: the server's own lines are typed events written by `journal(_:)`, each a `JournalEvent` whose type
says its level, so none is written without one: `error` for a failure of the server's or of what it depends on (a
500, a pass the database stopped, a read that failed), `warning` for what a
person should look at (`serve: test levers set` at a start with a test's lever set, a pass running long), `notice` for a
refusal a client or a person caused (a 4xx), `info` for what was stored or decided; a stop cancels
the passes and writes no failure. The libraries'
(Hummingbird's, NIO's) swift-log records go through Journal's LogHandler, bootstrapped at the entry, as JSON lines
with their label and metadata, at `LOG_LEVEL` and above (swift-log's levels, trace to critical; default `notice`,
which keeps request-by-request records out; another word is refused at the entry; the server's own lines are written
at every level;
AsyncHTTPClient logs nothing unless handed a Logger, and is handed none).

## 6. Rules

### 6.1 Ingest

- An app's batch is one write transaction: its `batches` row, its session, its release and installs, its lines and
  operations, its reports with their bodies. What was answered 2xx survives a crash. A batch already stored is
  answered 200 and changes nothing. A server's batch is the same, its records of one process.
- 429 (`BUSY`, retry after 1 s) past 200 requests a second per project, from an actor `serve` owns; the first refusal
  of a second is logged.
- A report's release is the one it names (an exit record's planted release, a diagnostic's own version and build),
  and the launch's when it names none (a version or a build left out or empty).
- A production batch or settings call adds its install to `release_installs`; the third distinct install (`liveInstalls` = 3) makes the
  app's release a deploy at that moment, registered or not, whether those installs are sampled or not: every install
  names each release it runs once, in `GetSettings` (5.1), which writes nothing past a release's third install. Three, because the developer's own device and the first testers
  run a build before it is out; the number is a guess, measured on no app. A server's release is a deploy at its first
  production record or its first production `GetSettings` naming it, whichever comes first, sent with the `server` key
  no app holds: a deploy step replaces the release on every instance within minutes, and no tester runs it first.
- Only `production` counts toward deploys, sessions and rules. A record of any other environment, `debug` or a word
  this server does not know, is stored and judged by nothing.
- A record's weight is set once, at ingest, from what the record says of itself, so no weight is sent that could
  disagree with its rate: `1/rate` for a sampled record that is no problem, at the rate it was sampled at (its
  origin's, 5.4); 1 for a problem, which on an app is every operation an install outside the sample sends, as it
  sends problems alone, judged by the budget it held; 0 for a line, or a server's operation, sent only as a problem's
  context. Each count adds the weight to its `Estimated` and 1 to its `Sampled`, so a later change of rate
  changes no stored count. Beside its weight a record keeps whether its install or trace was sampled (`sampled`), a
  problem's too: an operation's rate rules count the sampled records alone, so the problems that an install or a
  trace outside the sample sent, which have no sampled peers beside them, never raise a failure rate or a p95.
- A tester's launch is `production`: TestFlight and the App Store run the same binary, as Play's testing tracks and
  production do, and no launch says which of them its install came from (a MetricKit crash does, in its payload's
  `isTestFlightApp`, which the server does not read). So more than two testers make a release a deploy before it is in
  the store, and its window starts then. A verdict given before the store has the build is about its testers alone; one
  given after is about its testers and its users together, as are the release's sessions, installs, crashes and rates.
  The same build reaching the store begins no second deploy, so after the verdict no look judges the release again: a
  rate that rises then opens nothing, and a crash its users first meet then is found by the daily pass (`untracked`,
  6.5), within a day of its first report.

### 6.2 Symbolication and grouping

- One worker task drains `reports` whose symbolication is `waiting`, in id order, and is woken by ingest. A restart's
  first pass is its ordinary pass, so nothing is recovered separately and ingest never answers 503 for a full queue.
  A report whose body or symbol file cannot be read is `failed` (`worker: failed`), its body kept, and the pass goes
  on, so one such report holds no other; it is due again a minute later, the wait doubling with each attempt up to a
  day, and the tick wakes the worker each second, so a due one is read without a batch. A body whose file is gone is
  `raw`, and so is one whose reading costs more than its budget (`tooMuchWork`, hazard 10). A failure
  of the database ends the pass (`worker: stopped`), and the report stays due.
- A MetricKit payload's first crash diagnostic is read: no payload holding two, or a hang diagnostic, has been seen.
- A logged error is read as one exception: its type is its severity, its message the instance's, its frames its site,
  a Swift site (an app's or a server's) one frame that needs no symbol file and a JVM site's frames retraced as a
  Java stack's (a missing mapping leaves it unsymbolicated, as a crash's).
- A symbol file is parsed once for a report, with no cache between reports (measured under a second for a real 87 MB
  mapping; a synthesized 75 MB one of long members takes 3.3 s in release). An obfuscated JVM
  stack is retraced by the map id its frames carry as their file name; an address in a Mach-O or ELF symbol file is
  named by DebugInfo; Swift and C++ names are demangled by SwiftDemangle and CxxDemangle; a tombstone is read by the
  Tombstone target's own reader of protobuf's wire format, which reads the fields it uses (the tid, the signal, the
  abort message, the threads, the mappings' build ids and load biases) and steps over the others unread, as a field of
  another wire type than `tombstone.proto` gives it; a string it reads that is no UTF-8 and a group (proto3 has none,
  and debuggerd writes none) are no tombstone. `keptTombstone` copies what it keeps as it came. Innermost frame first everywhere. A Java stack or an ANR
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
  open findings (`new_error` in the release that first has them, `untracked` on the daily pass) and hold no window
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
  by its dump's main thread; a logged error by its site alone: a Swift site, an app's or a server's, by `fileID` and `function` (no
  line, so an edit above it keeps the group), a JVM site by its frames as a crash's are, past the Kotlin SDK's own (a retrace names
  `vigil.sdk` first where R8 inlined the SDK's `log` into its caller). A logged error's message is in its title,
  `<site>: <message's first line>`, never in its fingerprint: it carries ids, addresses and the device's language,
  which would make one bug many groups. A group's `outcome` (crash, hang, loggedError) is its errors'; it is in the
  fingerprint, so a crash and a logged error at one site are two groups. A kill opens no group. A report of a launch
  that does not count (any environment but `production`) is
  symbolicated, and its row says what it was; it joins no group, is counted nowhere, and its body is deleted.
- The worker's transaction for one report sets its symbolication, its group, the counts, the debug ids of the app's
  own its frames named (a gap where no symbol file answers one), and whether its body is kept. The counts' minute and
  hour are the report's arrival, never the worker's clock, as a restart's pass runs late.
- A sampled install's session is crashed in the minute its report arrives, adding 1 to what was sampled and the session's
  weight, not the report's 1, to the estimate, so crashed over sessions is one rate either way (an install not sampled
  sends no session to crash, 5.1), of the release the report names (an exit record's planted
  release, a diagnostic's own version and build; a diagnostic's times name no time zone): on Android an exit record that
  is a crash, an ANR, or a kill for memory or resources of a process the user could see (`importance`); on iOS a crash
  diagnostic. A crash is reported by the next launch, so the crashed count trails the sessions by a launch. A logged
  error crashes no session, and is not in crash_rate.

### 6.3 Sampling and keeping

What is written grows with a service's rate, and what is kept with problems, releases and days, never with users or
requests: a judgement needs enough records, not all of them. What counts a session, a crash or an operation, or
deploys a release, is a count row, never capped, swept with the rest at 30 days; a release keeps its first three
installs.

- **The rate** is a service's, set by `service set` (5.5): 1 for a new service, every install or trace sampled, until
  its rows pass `rowsPerDayBudget` (1,000,000 rows a day, a guess, measured on no app: some hundreds of MB of
  SQLite a day), when `status` says so with the rate that would have kept it under. Nothing lowers it by itself: a rate
  that moves on its own would make the window before and the window after differ in what was sampled, and a test's power with
  it. An app's settings reach an install within a day (5.1), a server's process within a day too (5.4); vigil
  never samples again at ingest, so a record's weight is the one it was sent with.
- **A judgement reads estimates and is tested on what was sampled.** Each rule names the population of its count and of its
  exposure. A group's events are problems, sent by every install and trace, so its count is whole and its exposure
  the estimated sessions or roots (`error_rate`, a logged error's fix): sampling adds the noise of an estimate to the
  exposure alone, and a rate changed between the windows biases neither. `crash_rate` reads the sampled installs'
  sessions and their crashes (an Android crash weighed by the sampling of the launch it ended, but across a change
  of rate; an iOS crash by the launch that sends it, the next one, as a MetricKit payload names no launch it came
  from: so an iOS install's first launch, which has no settings yet and counts no session, and around a change of
  rate an install whose sample changed between the two, counts one crash where its session was not counted, or not
  where it was, a cost stated), and `failure_rate`, `duration` and `volume` the sampled operations (a failure an install or a trace outside
  the sample sent is in its name's `problems`, never in theirs, 6.1), each origin's a population
  of its own: whether an install or a trace is sampled is a hash of its id, which nothing about its outcome moves, so
  within one origin the sampled operations' failure share and durations are the whole's, at any rate and across a
  rate changed between the windows. A server's operations mix origins (its own traces and each app's), whose shares
  of the sample move with their rates, so a rule reads each origin apart and sums: `rose` and `fell` (6.4) take the
  counts sampled against the sum of each origin's expectation, scaled to that origin's sampled count in the window
  after, and `duration` reads its p95 from the histograms by weight. A lower rate makes a test slower to see a
  change, never a false one, and a rate changed between the windows changes the power of the test, never its
  expectation; an app has one origin, itself. The cost, stated: a
  change that leaves no problem (an operation slower but within its budget, a feature used less) shows only in
  sampled records, so at a low rate it is seen later or not at all.
- **A problem is kept with its context.** A problem's report or operation is kept by the rule below, and with it the
  lines that led to it (an app's ring of `contextLines`, 50 lines, a guess, measured on no app; on a server its whole trace); past the
  rule it is counted, and its body, its context and its rows are not stored.
- Every report has a row and is counted. Its body is kept for a group's first 3 reports in each release
  (`keepFirstPerRelease`: new_error and the brief's first sample read them) and 2 an hour, the first ones counted
  among them (the brief's newest samples); past those it is deleted after its transaction. A failed operation, or one
  past its budget, is kept by the same rule counted over its name's problems. A report that is no error keeps no body;
  an unsymbolicated error, which has no group, keeps its by the same rule counted over its release's unsymbolicated
  errors (the first 3 of the days its counts are kept, which are swept with the other minutes, and 2 an hour), for
  whoever fills the gap to read. The keep rule is a pure function of the counts.
- Rules and counts read only the aggregates, never report, line or operation rows, so a sweep cannot make a group look
  resolved: `group_releases` is never swept, or a swept count would read as new and open a false new_error.
- Distinct installs are an exact set of up to `installsPerHour` (10) per group and hour, said as "at least" past it:
  no rule needs more than a small exact count, so no HyperLogLog.
- Reports, bodies, lines, operations, batches and their counts (the count minutes, the installs' hours, `tool_days`)
  are kept 30 days (`keptDays`, which the apps' privacy labels declare); rows from the start of that day, by their
  arrival, so the sweep deletes their rows, then each older day's directory of bodies
  (`<kind>/<project>/YYYY/MM/DD`, walked as the directories that exist), and a month's or a year's directory it
  emptied. The sweep never deletes a minute an
  undecided verification still reads (`earliestMinuteRead`, the window before of a look at its deadline): that bound holds it,
  whether the sweep runs before a look or after it. Symbol files are never swept: an old build stays on phones
  for months.

### 6.4 Deploys and verification

- A deploy's commit range is the registered commits newer than the previous deploy's commit, of the same service; a
  service's first deploy has none (`unknown(.baseline)`). It is unknown when that
  commit is not among them (a shallow checkout) or either release was never registered; a late registration fills it
  in, and a fix declared meanwhile is then brought by that deploy, which judges it at its verdict if it still watches
  (a verdict already given judged no fix, and `status` says it as an `unsettledFix`). A release a later deploy
  replaced adds nothing.
- **A service's first deploy is a baseline.** Its verdict is `inconclusive(reason: .baseline)` and it opens nothing: on an
  empty database every existing error would read as new, with the first release's commits as suspects. Its errors
  are found by the daily pass instead (`untracked`, 6.5), which its watching holds back from no subject. A fix it
  brings is judged at its verdict as at any other deploy's (6.5): judging one reads only the window after the deploy,
  which a baseline has.
- An app's verification first looks an hour after its deploy (at the deploy its release has three installs), then
  hourly, and decides
  when the release has `sessionsToDecide` sampled sessions and every production launch's report of its window after is read (a
  waiting or failed report's crash is not yet counted, and a verdict without it would pass a release that crashed; a
  debug launch's report counts toward no rule, so it holds nothing back), or at
  `adoptionDeadline`
  (14 days), since an app reaches users over days of review and staged rollout. `sessionsToDecide` is the sessions
  in which a doubled crash rate would show 5 crashes, `ceil(5 / (2 × smoothedRate))`, held between `minSessions` (100)
  and 5,000, counted as sampled, not by weight: the test's power is in what was sampled, so a low rate makes a deploy
  decide later; waiting dilutes the early bias, since a crash ends a session at once and a healthy one ends when the
  user leaves. The window before is as long as the window after, over the service's other releases. A halted rollout
  ends inconclusive at the deadline unless a rule found a regression. No data is `inconclusive`, never `pass`.
- A server's verification looks hourly too, and decides at `ServerWindow` (24 hours, a guess, measured on no app: one day's cycle of its
  traffic) after its deploy, when every report of its window is read (a server's report has no launch, so each counts); its exposure is its sampled root operations,
  with `MinRoots` (1,000, a guess, measured on no app) of them on each side for a pass. A server's next deploy ends a window still
  watching, decided on what it holds, but for `volume` (below).
- A look counts whole minutes: the window after runs from the deploy's minute to the look's, or to the deadline's for
  a look a stopped server made late, so no look reads further back than one at the deadline; the window before is as
  many minutes just before the deploy's. At the decision, regressions make it `regressed`; else no exposure of the
  release is `inconclusive(noData)`, enough exposure a `pass` when the window before had its minimum
  (else `inconclusive(tooFewBefore)`: its rates were compared with nothing, and no data is never a pass), and less
  `inconclusive(deadline)`.
- A window with unsymbolicated errors never passes (an error in a declared symbol-less binary is none from its
  declaration on, 6.2): what they are is unknown, so where every other rule would say
  pass the verdict is `inconclusive(unsymbolicated)`. Every verdict's evidence holds their count and the files they
  lacked, as they were when the errors were read, since a file may have arrived by the verdict. The regressions the
  window does show still make it `regressed` and open their findings: a named new error, and a crash_rate rise,
  which counts them as crashed sessions. A verdict inconclusive for another reason (too little exposure, or too
  little before) keeps that reason, and `status` says the window's unsymbolicated errors beside it from the evidence.
- new_error and error_returned hold at a group's first event, so any look that sees one opens its finding at once (a
  quiet release would otherwise wait out its deadline with a known regression), and the release still waits for its
  verdict, which judges the rates and the fixes it brought on the whole window.
- error_returned is a group whose newest finding no look of this deploy opened was verified by an earlier deploy, and
  was not error_rate's: an error_rate fix leaves the group's usual rate, which error_rate judges. So a return is the
  deploy's where it came back: an older deploy still watching, its window holding the group's first crash, opens
  nothing, and the return's own finding does not turn the group into error_rate's at the verdict. The deploy's release
  must also have registered the verified fix's commit: an old build deployed after the fix never held it, and its
  crashes are the error the fix removed, not a return.
- A deploy whose look fails is journaled (`verify: failed`), looked at again an hour later, and the pass goes on to
  the next. A failure of the database ends the pass (`verify: stopped`), and the next second's looks again.
- A deploy's range is computed when it is made, and again when its release or the previous deploy's release is
  registered; a release never deployed has no range.
- `rose(count, expected)`: count ≥ 5, count ≥ 2 × expected, and the Poisson tail P(X ≥ count | expected) < 0.001.
  `fell(count, expected)`: expected ≥ 20, count ≤ expected / 2, and P(X ≤ count | expected) < 0.001 (20 and a half are
  guesses, measured on no app). `count` and `expected` are of one population, the rule's (6.3).
- The rules, each opening a finding at a look, never at ingest: new_error and error_returned at the first look that
  sees them (above), the rates at the verdict (a rate opened on its first event would carry a count of 1, and a fix is
  judged against the window's counts). A group's rules read a logged error's group as a crash's:
  a logged error is new, returns, rises, verifies a fix and is untracked by the same counts; only crash_rate, of
  crashed sessions, never sees it:
  - `new_error`: a group whose first production report is in this release. A group's first report is its first
    grouped one, so the first release after a symbol file arrives reads as new for a crash older than it: the rule
    still opens the finding (a new crash must not be hidden), and the brief says what is known. Where releases
    before the group's first still count unsymbolicated errors that lacked a file of the group's frames
    (`mayHaveHidden`: a file that names them now or one their symbol-less binary was declared without, by its id,
    so the first release after a declaration is not blamed for the vendor's old crash; or any R8 mapping where a
    mapping names them, each build's having an id of its own), Subject lists those releases with their counts and files, and Suspect commits says no commit of
    the deploy is a suspect yet. It is read from `unsymbolicated_minutes` when the brief is, so it goes with those
    minutes' sweep.
  - `error_returned`: a group with a verified finding that has reports in this release, which holds the fix.
  - `error_rate`: a group's count `rose` over what its count in the window before predicts, `(before + 1) /
    exposure_before × exposure_after` (+1 smoothed, so a group absent before is not infinitely surprising).
  - `crash_rate`, an app's alone: crashed sessions `rose` over `(crashed_before + 1) / sessions_before ×
    sessions_after` (+1 smoothed, so a window with no crash still shows a doubling), with at least `minSessions` on
    each side.
  - `failure_rate`: an operation's failures `rose` over the sum, over its origins, of `(failed_before + 1) /
    count_before × count_after`, its sampled operations on each side, so each term is one population (6.3); an
    operation past its budget is a failure of this rule too.
  - `duration`: an operation's p95, from its `durations` histogram, is past 1.5 times its p95 before, with at
    least 200 sampled operations on each side (both a guess, measured on no app): fewer read a percentile from a handful.
  - `volume`: an operation's sampled count `fell` from what the window before predicts: per sampled session for an
    app; for a server, per hour, each origin scaled by its rate in each window (its records' rate; where none was sampled, the
    rate its settings held) and summed, and only over a whole `ServerWindow`, so each
    window holds each hour of a day once: a window the next deploy ended judges no volume, as a server's night and
    its day differ by more than half. A feature that stopped
    being reached is as broken as one that fails, and leaves no problem to send.
- Evidence is a Codable value, with the rate a finding was opened at (its count over its exposure); its sentences are
  rendered when read.

### 6.5 Findings

- `open` → `fixed` → `verified`, plus `dismissed`; `reopen` undoes a dismissal that was wrong. No state is a dead end.
  An agent saying "fixed" moves a finding to `fixed`, no further.
- A fix is verified by a deploy of its subject's service whose build holds the commit, followed by a verification with
  no recurrence; a recurrence in that window reopens it. A project's services register the same commits, and one
  service's sessions say nothing of another's errors. A fixed finding is judged at each decided verification of a
  deploy of its subject's service whose release's own registered commits hold its commit (an old build deployed after a newer one holds none of the newer
  one's commits, whatever the ranges say; an unregistered release judges no fix), on that deploy's window after:
  - A crash or hang group's event at all is a recurrence, and `minSessions` sessions sampled without one verify it,
    a group's fix as a crash rate's: the test's power is in what was sampled, so a low rate verifies later, never falsely.
  - A rate-like subject (a logged error's group, `error_rate`, `crash_rate`, `failure_rate`) is verified when its rate
    falls under a fifth of the rate the finding was opened at, or under the rate before the regression where that is
    the higher (a rise from a level the service always had is fixed when it is back at that level), over enough
    exposure that the opened rate would predict at least 25 events (a guess, measured on no app: a fall to a fifth is then 5 expected); a
    count above that bound over that exposure is a recurrence, as the rate did not fall. `duration` is verified when
    the p95 is no longer past 1.5 times the p95 before the regression, `volume` when the count no longer `fell` from
    it, each on the rule's own minimum.
  - Any of these in a window with unsymbolicated errors verifies no fix: any of those may be the error the fix was
    for, though a recurrence the window shows still reopens one. Too little exposure, or such a window, leaves it fixed
    for the next deploy, and `status` says one no deploy settles as an `unsettledFix`: past `fixStaleAfter` with no
    deploy holding its commit still watching, whether none holds it, one decided on too little exposure or on a
    window with unsymbolicated errors, or one was registered after its verdict, which judged no fix. Its words say
    which: each decided deploy whose release registered the commit is an `UnsettledFix` (the deploy, and
    `unsymbolicated`, `tooLittleExposure` or `decidedBefore`), computed by `unsettledFix` from what `judgeFix` read and
    worded once by `unsettledFixWords`, which `status` and the brief's Next both show, naming the setup item's brief
    where a missing symbol file is the cause; whether the commit was merged and released is asked only where no
    deploy's release holds it.
- A verdict's regression meets the newest finding of its subject (of a group, whatever its rule, so a group has one
  finding to work on at a time: a new_error of one live release and an error_rate of another, or an untracked finding
  and a deploy's rise, are one finding; of an operation the same, whatever its rule): an open or fixed one logs
  `recurred`, a verified one is followed by a finding of its own, a dismissed one is as the dismissal rule says. A
  deploy settles with a finding once: a watching deploy's every look sees its new and returned errors again, and its
  verdict once more, so a finding the deploy opened or whose recurrence it logged is left as it is by its later looks,
  and its fix judged at the verdict logs no second `recurred`.
- A dismissal holds for the same subject: a group's recurrence logs `recurred` on it (a typed entry, not words); a
  group dismissed for its errors (`new_error`, `error_returned`, `untracked`) reopens when a verdict finds its rate
  risen (`error_rate`'s test), as the dismissal accepted the level the group had then and a rise is news, and nearly
  every group has such a finding once the daily pass has run; a dismissed rate (`error_rate`, `failure_rate`) reopens
  only when its count `rose` over the dismissed rate scaled by exposure (the same test as every rate: at least twice
  it and unlikely by chance, not merely above it), a dismissed `duration` or `volume` when it moves past the dismissed
  level by its own rule; a crash rate's opens anew. One pure function, `settlement`, decides what a regression does
  with the newest finding of its subject.
- A dismissed finding a rate reopens stands for the rate it reopened at, a rate finding of its subject from then
  on (its evidence and subject both), which a later dismissal holds and a fix is judged by; its brief shows the
  reopening deploy with that deploy's look. The log's `opened` entry still names the deploy that opened it, whose
  later looks so log no recurrence of it.
- `untracked`: once a day, a group that no finding ever named, with an event in the last week (`untrackedWeek`), and
  an operation that no finding ever named with a failure in it, each with no event in a release whose deploy, no
  baseline, still watches (that verdict judges it, with the deploy's commits as suspects, and would open a second
  finding of the subject; a baseline's verdict opens nothing, so its watching holds nothing back). No age, install or
  event count is waited for: an existing crash is an agent's work as much as a new one, and an agent that finds one
  install's bad day dismisses it. A project has at most 3 open (`untrackedPerProject`), crash and hang groups first,
  then logged errors', then operations' (an app that logs many errors would otherwise hold its crashes back), then the
  most events of the week first: a backlog opens a few, and the next wait until those are fixed or dismissed. Deploy
  rules compare a release with the one before, so a problem older than both, a baseline's, or one a release's users
  first meet after its verdict is invisible to them; this rule is why.
- An unsymbolicated error has no group, so `untracked` never sees it, and no agent can produce a file the release step
  lacks: a service's unsymbolicated errors of the last week are a status line from the first (`unsymbolicated`),
  naming the files they lacked and the setup item's brief. It is computed when read, as the setup gaps are, and leaves
  once the week holds none; it opens no finding.
- `fixStaleAfter` is 7 days: a fix no deploy has settled by then was likely merged under another commit or never
  merged, or its deploy could not judge it.

### 6.6 Periodic work

`serve` runs one TaskGroup: the HTTP server, the symbolication worker (woken by ingest and by the tick), and one tick a
second that runs, in order, the daily pass (untracked, then the sweep; at start and every 24 h, and an hour after one the database or the disk
stopped, `daily: stopped`), the verifications whose
`nextLookAt` passed, wakes the
worker for a failed read come due, and feeds the systemd watchdog, so a stuck pass stops the feeding; a pass still
running after 30 s (`passRunsLongAfter`) is journaled by a task of its own (`serve: pass running long`, its name and
start), so the line before systemd's `Watchdog timeout` names the pass that did not return. The order is
fixed, so every run does the same work in the same order; no pass relies on another having run first in its tick
(the sweep's bound keeps what a look reads either way). What is due is read from the domain rows;
there is no schedule table, so no lost or stale schedule row exists to rebuild, and a tick that finds nothing due
writes nothing. Each pass is idempotent, so running one again at a restart harms nothing.

## 7. Hazards, and what makes each impossible

Each was met in the Go server this one replaces or in the Swift ports, but 16, which the sampling invites; the mechanism and the layer that holds it are part of the design.

1. **Map order.** Rows inserted, lines printed or keys encoded in a dictionary's order differ between runs; Swift's
   `Dictionary` order is seeded per process. An accumulator that is written, printed or encoded is an
   `OrderedDictionary` (swift-collections) or an array sorted by a named key. Every `JSONEncoder` comes from one
   factory that sets `.sortedKeys`, VigilWire's generated `OneRPCWire.encoder`. A `Set`'s order is seeded the same way. Held
   by the gate (a swift-syntax check refuses a `Dictionary` type or an inferred dictionary literal under Sources/, and a
   `Set` type or a `Set(…)` not sorted where it is made (`Set(x).sorted()`, `Array(Set(x)).sorted()`), except a lookup
   marked `// lookup: <reason>` on the line before its declaration, and `JSONEncoder()` outside the generated file) and by a test
   that produces each golden output (brief, answers, row ids) in two processes and compares them.
2. **A write outside a transaction.** Only the `Store` target and its tests import OneSQLite. Its write functions take a `WriteTx`, which
   only `Store.write { tx in … }` makes (one OneSQLite write transaction); reads get a `ReadTx` from `Store.read`. Held by
   the compiler: OneSQLite hands out no connection, and runs no statement outside the body of a `read` or a `write`. The
   gate's import check refuses OneSQLite elsewhere, and its swift-syntax check a `SQL(trusted:)` outside the tests, which
   would take a text built at run time as a statement.
3. **Waiting on the network while holding the writer.** OneSQLite's `write` takes a synchronous closure, so an `await` on
   the network inside `Store.write` does not compile. Held by the compiler, and by a gate test that plants such a call
   and expects the build to fail: the gate typechecks server/testdata/plants/await-in-store-write.swift
   against the built Store as it is and with `-D PLANT`, and expects the compiler to refuse the closure that holds the
   planted await as `Store.write`'s argument. A blocking wait
   does compile (a semaphore's `wait`, `sleep`, `usleep`, `nanosleep`): a swift-syntax check refuses one inside a
   closure passed to a call named `write`, or inside a function handed a `WriteTx` or a member of `WriteTx` (in its
   declaration or an extension), which only run inside one.
4. **A nil read as a value, a zero meaning none.** Optional for what may be absent, enums with associated values for
   what depends on a case (`FindingSubject`, `CommitRange`, `Symbolication`, setup gaps). Held by the compiler, and by
   swift-format's NeverForceUnwrap in the gate.
5. **A decision woven into I/O.** The decision targets (`Ingest`, `Verify`, `Findings`, `Keep`, `Setup`, `Grouping`, `Brief`,
   `Domain`, `VigilWire`, and the readers: `Budget`, `Retrace`, `DebugInfo`, `SwiftDemangle`, `CxxDemangle`,
   `Tombstone`, `Reports`, `Symbolicate`) depend on no OneSQLite, Hummingbird, AsyncHTTPClient, Store, Blobs, Outbound or networking; no target
   but `HTTP` imports Hummingbird, none but `Outbound` AsyncHTTPClient, and none but those two NIO. Held by the gate: its import check (a
   target imports one of the package's targets, or a product server/Package.swift names, only as its own direct
   dependency; OneSQLite only in Store, Hummingbird and HTTPTypes only in HTTP, AsyncHTTPClient only in Outbound, NIO only
   in those two, each also in its target's own tests; no
   `@_exported` import, which would hand a module past the check; `import FoundationNetworking` nowhere), and its
   manifest check, which reads server/Package.swift as `swift package dump-package` gives it and refuses such a
   dependency, direct or not, and `Store` as HTTP's: HTTP reads and writes through `Service` alone, whose `store`
   and `blobs` are internal, and the values it reads back are Domain's. A decision target's sources also run no
   program and call no service by a way no import shows: a swift-syntax check refuses there `Process` and `NSTask`,
   the C library's `posix_spawn`, `system`, `popen`, `fork` and `exec` calls, `URLSession` (Foundation's own on
   macOS) and `socket` and `getaddrinfo`, so symbolication is vigil's own code in its process. SwiftPM's `--explicit-target-dependency-import-check error` cannot hold this: under Swift 6.4's
   default build system it refused nothing (an import of a target no dependency named built with exit 0), and the
   deprecated native one let a dependency's dependencies through.
6. **A clock read inside a decision.** Decisions take `now: Timestamp`; only entry points read the clock. Held by a
   swift-syntax check refusing in decision targets `Date()`, `Date(timeIntervalSinceNow:)`,
   `Date.timeIntervalSinceReferenceDate`, `systemUptime`, a clock type's `.now` and `ContinuousClock` and
   `SuspendingClock` themselves, and the C library's and Core Foundation's clock calls (`cClockCalls` in
   Gate/Sources/GateChecks/SourceChecks.swift). The environment is read at an
   executable's entry alone (`Main.swift`, `main.swift`), which passes the values down: a swift-syntax check refuses
   `ProcessInfo.processInfo.environment` and the C library's environment calls (`environmentCalls`, beside it) in any
   other source file.
7. **Text parsed back as data.** Rows hold Codable facts; words are rendered only at the edge (brief, a tool's answer, CLI). The only stored text is what a person, an agent or a client wrote. Held by a gate test listing every
   TEXT column against an allow-list of such text.
8. **One report counted twice.** `batches`, `reports.dedupe_key` and an operation's trace and span are unique, and counts are written in the
   transaction that inserts what they count, so a conflict means already counted. Held by the schema and acceptance
   tests.
9. **State shared between tasks** (the rate limiter, the old format's refusal count). Each is an `actor`
   owned by `serve`. Held by Swift 6's strict concurrency.
10. **Deep recursion on input from outside.** A Swift stack overflow kills the process. Every recursive reader has a
    length and a depth bound that throws: the demanglers, DebugInfo (`maxResolveFunctionDepth` 32, its trees walked
    without recursion), a tombstone's reader, which descends only into the messages it reads, so its depth is tombstone.proto's. A tree's release is not one `deinit` frame
    per level: CxxDemangle stores its tree in an arena (one array addressed by index), and SwiftDemangle's value nodes
    hand their children to a loop as they go. The readers run on the cooperative pool (8 MiB a thread on Linux, the
    stack limit's default); SwiftDemangle and CxxDemangle are built optimized in every configuration, since an
    unoptimized printer's frame is tens of kilobytes: the stack a test measures is the server's. A MetricKit payload's
    frames nest as JSON, which Foundation's JSONDecoder refuses past 512 levels: a crashed thread deeper than 253
    frames leaves its payload `raw(notAMetricKitPayload)`, and no coder of JSON is written here. A tombstone's
    reader refuses a group, which no tombstone holds, rather than nest with it, held by a group refused at the depth of
    one and of a million. The other readers' bounds are held by tests of the deepest input each accepts and one level
    more, run on the pool. The bounds were measured against Linux's
    8 MiB thread stacks (the deepest accepted names use 384 KiB in SwiftDemangle and 384 KiB in CxxDemangle, which a
    test holds on a thread of that size): before a static musl build or a macOS run is relied on, whose threads' stacks
    are smaller, they are measured again there or the work moves to a thread of a set stack size.
    What a reader allocates or loops over grows with its input's bytes and no faster, so a crafted input is refused
    rather than aborting or stalling the worker or the upload. Every reader entry they call (`SymbolFile`, `makeTable`,
    a table's `locations`, `SymbolFile.slices`, `Mapping(parsing:)`, `MapID(mapping:)`, `readTombstone`, `keptTombstone`, `Reports.read`, `Reports.kept`,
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
    prints at most 64 KiB and parses a name into at most `maxNodes` nodes, one obfuscated frame retraces to at most 1,024 and an exception keeps at most
    `maxFramesPerException` (1,024) frames. Held by a test of each bound, and of each input once crafted to abort or
    hang a reader (`CraftedInputs`, which the readers' tests build), and by the gate: a swift-syntax check refuses a
    `for`, `while` or `repeat` loop in DebugInfo, Retrace, Reports, Symbolicate or the Tombstone reader whose body does
    not open with a plain `try budget.step(…)` (DebugInfo's and the Tombstone reader's `try budget.draw(…)`, of steps),
    so every turn draws, and a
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
    died in 5 runs of 8. Held by the gate: VigilHarness's `spawn` (the C library's posix_spawn, the child closing
    every descriptor from 3 itself and starting with no signal blocked, which the tasks' threads block) is the one way
    a program is run, a test's command through its `run`; a swift-syntax check refuses `Process` and `NSTask` in
    every target, and the C library's spawn, fork and exec calls outside VigilHarness; the gate's own
    package, which the check does not read, runs every program by posix_spawn too (github.com/at-least/OneGate). A child's end says whether
    it exited or a signal ended it (`ChildEnd`), so a signal's number is never read as an exit status.

16. **A sampled count read as the whole, or the whole as sampled.** A rate of weights over a count of records, or a
    test's power read from weights, is wrong by the rate and passes every test at rate 1. Held by the compiler: a
    count is `Sampled`, `Estimated` or `WholeCount` (a problem count, every problem being sent; 3), none convertible
    to another or to `Int` but by a named property, and a rule's `rose` takes a count only with an expectation of its
    own population: `Expected<Sampled>` of what was sampled over the sessions sampled (crash_rate), `Expected<Estimated>`
    of a whole count over the estimated sessions (error_rate); and by tests of each rule at a rate under 1. A problem from outside the sample read as one of it is the same mistake
    once more: the count rows keep the sampled records' counts apart from the problems' (`operation_minutes`'
    `problems`), and the rules' tests run at a rate under 1 with failures from installs not sampled and a rate
    changed between the windows.

## 8. How it is verified

- **Acceptance tests** are the `AcceptanceTests` target, whose only dependencies are `VigilHarness` (starts the
  built `vigil` binary, server/.build/debug/vigil, which `swift test` builds, by posix_spawn (hazard 15), on a free port with a SQLite file and a `BLOB_DIR` of the test's own, and runs systemd's
  notify socket in process, on POSIX sockets, as only HTTP and Outbound take NIO), `VigilWire` (to build batches)
  and, on macOS, `VigilSDK` (an app's client of the same HTTP surface: its queue and sender against the server). They go in through HTTP and the CLI and read back
  through them. Every process of a test's folder reads the test's own clock (`ServerClock`), which stands still until the test moves it, so no test rests on
  how long its steps take; a test that reads back lines a real device stamped, as the iOS app's does, runs its server on the machine's (`withServerOnTheMachinesClock`). At most `testsAtOnce` of them hold a folder, and so run servers, at once (`withFolder`); the rest wait. The gate's import and manifest checks keep them from Store, Blobs, OneSQLite or a decision target. They are written from this file.
- **Each acceptance test is seen failing** on a planted mutation of the code that decides it, before its stage is
  committed.
- **Unit tests** of the decision targets take values and no database. `Store` tests write a SQLite file of their own.
  The readers' tests read the recorded answers of the platforms' tools under server/testdata.
- **The API**: GenerateAPITests holds the generated files to sdk/swift/Schema/v1's schema, and OneRPC's own tests hold
  its wire format on Linux's and Apple's Foundation and in Kotlin; `Ingest.plan`'s unit tests hold what ingest refuses,
  skips and counts; AcceptanceTests on macOS (the SDK is Apple's alone) runs the Swift SDK's real queue and sender
  against a harness server of its own: what it stores, what it refuses, and the recorded iPhone payload passed through
  the subscriber's path, a new error whose brief names the frames of the fixture dSYM.
- **The status**: the `status` tool and the head of `findings` through the CLI and MCP (AcceptanceTests), its lines
  decided from values (FindingsTests). No page is served, so no test opens a browser, and every test of the server is
  Swift.
- **The servers' SDK**: its holding and sampling as unit tests of its package, its batches through ingest's plan
  (unit tests) and the harness server (acceptance tests), and the end-to-end trace of stage 25 on Linux, an app SDK's
  request through a Hummingbird server with the SDK to the harness.
- **Android end to end** on Linux, on an emulator (API 34, e2e/android, started by its emulator.sh), AcceptanceTests'
  `anAndroidAppsCrashesAreBriefedWithTheirFrames`, run when `ANDROID_HOME` is set, one run at a time on a machine
  (VigilHarness's `withMachineLock`, an flock whose file names its holder: checkouts are tested in
  parallel on one machine, and two runs on the one emulator read each other's crashes): it builds the e2e app's release
  with the SDK, runs `release.sh` (mapping, native libraries, registration with the APK's version and build) against a
  harness server, deploys that release by the emulator's install beside two of the test's after a baseline, crashes
  Java and native code, relaunches, which logs an error from a class R8 renamed, and asserts through the CLI, an hour
  later by the clock lever, that each crash's and the logged error's new_error brief names the retraced and
  symbolicated frames, the logged error's past the SDK's own, and that the project has no setup gap. Its three launches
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
  simulator `VIGIL_SIMULATOR` names, launches it, and reads its lines back, the error it logged as a group of its
  `#fileID` and `#function` that crashed no session, and no setup gap. The gate's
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
  deploy-check batch is answered 200 and an old format's 400, `/health` and the status tool (asked with a token made there) answer, SIGTERM ends it
  with 0 and the journal holds no `error` line. `gate release-check` adds the same run alone in a bare `debian:trixie`
  container holding only the run section's packages, as an account without rights; RUNBOOK.md's install
  step runs it before the binary is copied. Neither is part of `gate test`: the release build takes 20 s when nothing
  changed, 1.5 to 2 minutes after a change to a base module and 3 to 4 from nothing, so a break only the release
  configuration shows is found at `gate linux`, not at a commit's gate.
- **The gate** (`gate test` before each commit, the test steps that have not passed for the files they read; `gate test --all` every step; each
  runs `gate`, OneGate's command, which builds the package Gate/ and runs its program, its parts in Gate/Sources/gate,
  after Gate's own tests, which run again only when Gate/ changed; Gate/ and the server are built with SwiftPM's
  native build system (the Swift SDK with the default one, as an app builds it), deprecated but rebuilding an edit in seconds where the default one's planning alone takes about
  10). Before Gate's tests, OneGate's standard: the layout by swift-format, shfmt and, on Linux, ktfmt, the shell scripts by shellcheck, every Swift target's
  settings, and no configuration of the repository's own. Its logic is Swift, which a compiler checks, where a shell
  script would run on past a mistake. A part on Linux alone: ShellCheck over server/testdata's and sdk/testdata's scripts, which the standard leaves out. The server's part: the checks of section 7 (Gate,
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
    sdk/swift/Package.swift name no package and the targets VigilWire and VigilSDK, the second depending on
    the first alone, and sdk/swift/Package.swift also VigilWireServer, depending on VigilWire alone;
    sdk/server/Package.swift takes swift-log, swift-distributed-tracing, AsyncHTTPClient and the
    VigilWire target alone; Gate/Package.swift takes swift-syntax, OneRPC and OneGate alone. The packages server/Package.swift names are
    held by the manifest check against the list of section 10, by URL (its direct ones: what they bring is theirs).
  - The two SDKs offer one surface: every declaration an app can name (Swift read with swift-syntax, Kotlin by its
    declarations' keywords) has the same name on both, letter case apart, and both have the severities info, warn,
    error and fatal; and the Android SDK's cap on a batch is VigilWire's, which the Swift SDK and ingest read.
  - Texts point at what exists: in the root's documents, this file, scripts/, deploy/
    and the whole-line comments of the Swift under server/ and sdk/swift, a path under one of the repository's folders is a
    file or folder git lists and a document named in capitals is one of the root's; a test named in a `Tests:` list
    of section 10 is a Swift `@Test` function or a Kotlin test `fun`. A glob, a path with a placeholder and a build
    product name no one file and are not read; what a stage not built yet will make is listed, and leaves the list
    once it exists.

## 9. Not in this server

- Every record: vigil samples by design, and what no sampled record and no problem shows is not seen (6.3).
- Sampling decided in vigil after the records arrive (holding every trace in its memory until its end to keep the
  failed ones): it would take every record over the network and lose what it held at a restart; a server's SDK
  decides at the source instead (5.4).
- Metrics (OpenTelemetry's, swift-metrics', MetricKit's metric payload, none of which has been seen): an operation's
  count, failures and durations are read from its records.
- OpenTelemetry and OTLP. In the apps it has no report a frame of which vigil can symbolicate (a binary's id and
  an offset), keeps less across launches than the SDKs do, and would bring a dependency the SDKs refuse (5.1). In the
  servers, what makes a problem always sent is a step that holds a trace until its root ends, and swift-otel 1.6.1
  keeps its processors, sampler and exporters internal (`OTelSpanProcessor`, `OTelLogRecordProcessor`, its exporter
  protocols), so no such step can stand before its export; its public `Tracer` reports the server's own sampling,
  not the incoming flag. Without it the servers have one wire with the apps, and their settings from vigil. A
  server in another language would need OTLP ingest or an SDK of its own, added when one exists.
- A server process's own crash: Swift's backtrace goes to its journal, and no record of it reaches vigil; its
  lines before it do, as any problem's.
- Health checks, outages, jobs and check-ins.
- Any page, any message pushed to a person (a chat bot, mail) and a record of who was told, a scheduled agent, a list
  of what waits on a person: an agent in a session the developer opens is the one reader (1).
- The release step as a stored finding with a dismissal per release: setup gaps are computed and cannot be dismissed.
- The schedule table, the in-memory symbolication queue and its 503, `pending` copies of reports: the domain rows say
  what is due, and `reports` is the queue.
- The Go server's data, its batch formats and stored formats: the server starts on an empty database and an old
  build's batches are not received. `POST /v1/batches` is answered 400 before any key is read, its body unused, which
  is not support for the old format: an SDK of the Go server drops a batch on 400 alone and sends it again for good
  on any other answer, so the 400 tells the builds still installed to stop (`ingest: old format refused`, a line a
  second at most with how many were answered since the line before).

## 10. Build order

Stages 1 to 23 are built; 24 to 28 are not. Each stage is gated (`gate test`) and committed alone. A
stage names the tests that hold it; an acceptance test is seen failing on a planted mutation before its commit. The
server's dependencies are these and no other (held by the gate's manifest check, whose list a stage adds a package's
URL to), each added by the stage that first needs it: zstd's own SwiftPM package
(3), swift-syntax (6, in Gate alone), OneRPC (7, in Gate alone, which generates the API's code), OneSQLite (8), swift-collections (where an ordered accumulator is first written),
Hummingbird 2, swift-http-types and swift-nio (named for the types of Hummingbird's and AsyncHTTPClient's answers that
HTTP and Outbound read), swift-argument-parser and swift-crypto (SHA-256 of a
token and a diagnostic; Apple's, already built for AsyncHTTPClient) (9), AsyncHTTPClient (9, in Outbound); zlib
is the system's (3); swift-log, the language's own logging API, through which Hummingbird and NIO log, in Journal, HTTP
and the executable's entry alone.

What the server or an SDK needs is taken in this order:

1. What the language or the platform has built in: Foundation's Codable, the platform's zlib, and an SDK's HTTP
   client (URLSession on Apple platforms, where it is the mature one; HttpURLConnection on Android).
2. Else the package published by the format's or the language's own project: swift-argument-parser,
   swift-collections, swift-syntax, swift-log, kotlinx.serialization, zstd's own SwiftPM package, and outbound HTTP (the CLI's
   calls to the server, the test harness's) by AsyncHTTPClient, the Swift Server Workgroup's client
   on SwiftNIO, the same on Linux and macOS: on Linux URLSession is FoundationNetworking, a separate implementation
   over libcurl. Only the `Outbound` target imports it, as one target each imports Hummingbird and OneSQLite: a request
   (method, URL, headers, body) in, its status, headers and body out, `OutboundError` typed; the CLI and the harness call it.
3. Else the most established package built on the official base, its reason written beside it: Hummingbird 2 on
   SwiftNIO, since Swift has no official HTTP server library (SwiftNIO
   is the low-level base; apple/swift-http-api-proposal with swift-server/swift-http-server is an experimental
   proposal, seen 2026-12-10). The framework is so the dependency most likely to be replaced, and replacing it must
   touch one module: Hummingbird and its types are imported only by the outermost HTTP target, which owns the
   routes and turns a request into a call with the server's own values and a result into a response, as only Store
   imports OneSQLite. NIO's types stay in HTTP and Outbound: an import is internal unless it says `public`, so the compiler
   refuses one in a declaration Outbound exports.
4. A coder or decoder of a standard format (JSON, protobuf, zlib, zstd) is never written by hand, but for one: the
   Tombstone target reads protobuf's wire format itself, for the dozen fields of `tombstone.proto` it reads and the
   messages `keptTombstone` walks, since a package and its generated code for them would be most of the target.
5. The API between the SDKs and the server is the owner's OneRPC (github.com/at-least/OneRPC, at an exact tag, in
   Gate alone): both sides' types and calls are generated from one schema, sdk/swift/Schema/v1, so neither side's
   code can drift from the other's, and what it generates is plain Codable and kotlinx.serialization, which rules 1 and
   2 take.
6. SQLite is the owner's OneSQLite (github.com/at-least/OneSQLite, at an exact tag): SQLite's own interface is C, and OneSQLite holds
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
   dependencies (the decision and acceptance targets', OneSQLite in Store alone, Hummingbird in HTTP alone, NIO in HTTP and
   Outbound, AsyncHTTPClient in Outbound alone), written so they hold once those targets exist.
   Depends on 1. Tests: a planted case of each check is refused.
7. **The API.** sdk/swift/Schema/v1's OneRPC schema and Gate's GenerateAPI (OneRPC at an exact tag, in the gate's
   package alone), writing VigilWire's `API.generated.swift`, VigilWireServer's `API.server.generated.swift` and
   the Android SDK's `Api.generated.kt`; `Domain` (Timestamp, the ids, `FindingSubject`, `FindingState`, `Verdict`,
   `Refusal`, `Line`) in server/. Tests: `theGeneratedFilesAreWhatTheSchemaGenerates`; the stored JSON
   of a finding's subject and state.
8. **Storage.** OneSQLite, the schema of section 4, `Store` (the only target importing OneSQLite, `WriteTx` and `ReadTx`),
   `Blobs` (temporary file and rename, dated keys). Depends on 6, 7. Tests: Store tests on SQLite files of their own;
   the TEXT-column allow-list; the planted `await` inside `Store.write` fails to build;
   `aWriteThatFailsLeavesNoTemporaryFile`, `theTemporaryFilesAKilledUploadLeftAreDeleted`,
   `theSweepLeavesNoEmptyMonthOrYear`.
9. **Ingest and admin.** Hummingbird 2 in the HTTP target alone (held by the gate's import and manifest checks),
   `Outbound` (AsyncHTTPClient), the `Ingest` decision target (a batch's plan, the rate window), `Service` (the calls
   the surfaces make), the `vigil` executable (`init`, `serve`, `project`, `key`, `token`, `version`),
   the apps' batch route through OneRPC's `oneRPCAnswer` (auth, rate limit, body limit, gzip, one transaction a batch, sessions, release installs, deploys
   by `liveInstalls`, lines, reports waiting), `/health`, the tool table with MCP and the CLI, the tool-call count and
   `tool-calls`, and the first tools `projects` and `logs`. Also `VigilHarness` and `AcceptanceTests`. Depends on 8.
   Tests: `aBatchSentAgainIsStoredOnce` (its lines, read with `logs`), `aLineOfAnUnknownSeverityIsLeftOut`,
   `aBurstPastTheRateLimitIsAnswered429`, `anOldSDKsBatchIsAnswered400SoItsBuildDropsIt`,
   `aBatchPastTheBodyLimitIsRefused`, `cliMistakesAreAnsweredInTheirWords`, `aToolsCallThatIsRedirectedIsFollowedNowhere`,
   `aSettingServeCannotStartOnIsRefusedNamingItAndItsFix`, `aPathWrittenWrongIsRefusedAndNeverMadeAnEmptyDatabase`,
   `projectCreateNeedsAPublicURLAppsCanReach`,
   `whatVigilCreatesOnlyItsUserAndGroupRead`, `serveDeletesWhatAKilledUploadLeftAtItsStart`,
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
11. **Reports read and symbolicated.** `Tombstone` (its own reader of protobuf's wire format for the dozen fields
    of `tombstone.proto` it reads, at one AOSP tag: a package and its generated code for them would be most of the
    target), `Reports` (an exit record's crash, hang or kill; the ANR dump's main thread;
    a MetricKit diagnostic's crashed thread), `Symbolicate` (pure, given the symbol files' bytes), the worker, which
    logs how many frames had a symbol file and still got no name (so a reader's gap shows in production) and names
    each file that was there and did not parse (`unreadable_files`, an upload to make again), and the
    `event` tool. Depends on 2, 3, 10. Tests: recorded tombstones, ANR dumps and the iPhone payload; a tombstone
    holding a group; `aReportLeftWaitingByAStopIsSymbolicatedAtStart`, `aLateSymbolFileLeavesStoredReportsAlone`,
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
    `unsymbolicatedCrashesKeepTheirFirstThreeBodiesInARelease`; with the server's status lines (19),
    `anErrorNoSymbolFileNamesIsAStatusLineForAWeek`; with the verdicts and the admin commands
    (13-15), `aDeclaredSymbollessBinarysCrashIsAGroupAndItsDeployVerifiesAFix`,
    `aCrashInADeclaredSymbollessBinaryIsAnUntrackedFinding`,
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
    `aRisingGroupWithAnUntrackedFindingHasOneFinding`, `aDeployWithAnUnsymbolicatedCrashInItsWindowCannotPass`,
    `aVerdictInconclusiveForTooFewSessionsStillNamesItsUnsymbolicatedErrors`,
    `anUnsymbolicatedCrashBesideANamedNewErrorStillOpensItsFinding`,
    `aCrashRateRiseOfUnsymbolicatedCrashesIsStillCrashRate`.
14. **Findings and setup.** `Findings` (`next`, dismissal outcomes, fix matching), `Setup` (gaps from facts), the
    work verbs and the setup item. Depends on 13. Tests: `theWorkListIsWhatAnAgentCanStart`,
    `aFixIsVerifiedOnlyByADeployThatHoldsIt`, `aRecurrenceInTheFixsWindowReopensIt`,
    `aVerifiedErrorThatComesBackIsErrorReturned`, `aDismissedRateReopensOnlyAboveItsRate`,
    `aDismissedUntrackedGroupReopensWhenItsRateRises`, `anInstallIsKeptAsADigestThatNamesNoInstall`,
    `aFixOfADeployedCommitIsRefused`, `aMissingSymbolFileIsAGapFromTheFirstBatch`, `theSetupItemRefusesEveryVerb`,
    `aVerbsTextPastItsLimitIsRefusedInWordsByTheCLIAndMCP`,
    `aSymbolFileArrivingLateSplitsNoGroupAndItsWindowVerifiesNoFix`,
    `aNewErrorWhoseFileArrivedLateSaysItMayBeOlderThanItsRelease`,
    `aFixWaitsForALaterDeployWhenItsWindowHoldsAnUnsymbolicatedCrash`.
15. **The daily run.** Untracked, the stale fix, the sweep, the watchdog. Depends on 14. Tests:
    `aGroupNoFindingNamedOpensOneOnTheDailyPass`, `untrackedKeepsThreeOpenPerProject`,
    `aBaselinesGroupsOpenUntrackedFindingsWithoutWaitingForItsVerdict`,
    `anUntrackedGroupWaitsWhileANonBaselineDeployWatchesIt`, `aStaleFixSaysWhichDeploysHeldItAndWhyNoneSettledIt`,
    `theSweepDeletesAReportPastRetention`, `theSweepKeepsWhatAVerificationReads`,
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
18. **The Swift SDK** (macOS). The SDK compiles `VigilWire` and calls its generated client, `launchStart` and
    plain JSON; the iOS e2e app (e2e/ios) and its release step are made. Depends on 7, 16. Tests: `swift test` in
    sdk/swift, the real sender to a harness server, the iOS e2e of section 8.
19. **The server's status lines and no page.** What no finding holds, decided by `standingStatus` from values, and no
    page. Depends on 15. Tests: `aProjectThatNeverSentAndOneWithNoDeployAreStatusLines`, `noPageIsServed`,
    `aHeadIsAnsweredAsItsGetWithoutTheBody`, `reportsNobodyReadAreStatusLines`,
    `reportsWaitingLessThanTenMinutesAreNoBacklog`, `aSignalIsStaleFromADayOld`,
    `oneUnsymbolicatedErrorOfTheWeekIsAStatusLine`,
    `theStatusLinesStandInOneOrderTheServersFirstThenEachProjects`.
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
21. **Logged errors.** An error the app logs is a report with its site, grouped and judged as a crash is (5.1, 6.2),
    before the API is frozen, as a field added after it is refused. `Report.loggedError` in the schema; ingest's
    `loggedError` reports; a group's `outcome`; the Swift SDK's `log` with `#fileID`, `#function` and `#line`, the
    Kotlin SDK's with the caller's stack past its own; each sends a site once a launch. Depends on 17, 18, 20. Tests:
    `anErrorTheAppLogsIsAGroupAndOpensNewError`, `aLoggedErrorsSampleShowsItsInstallsLinesBeforeItWasLogged`,
    `aCrashRateBriefListsCrashesAlone`,
    `theDailyRuleOpensCrashesBeforeLoggedErrors`, `aLoggedErrorIsGroupedByItsSiteAloneAndEndsNoSession`,
    `aLoggedErrorsJVMSiteIsGroupedByItsRetracedFramesAndLacksItsMapping`, `aLoggedErrorsSiteIsPastTheKotlinSDKsFrames`,
    `aLoggedErrorIsAReportOfTheLaunchsReleaseWithItsSite`, `aLoggedErrorUnderItsLaunchsThresholdOrWithNoFrameIsRefused`,
    `aLoggedErrorIsOneExceptionOfItsSeverityWhoseFramesAreItsSite`, `aSiteLoggedManyTimesInOneLaunchIsOneEvent` (both
    SDKs), `anErrorsSiteIsTheCallersStackPastTheSDK`; the two end-to-end tests of section 8.
22. **The person's parts removed.** The `attention` tool, `escalate`, `waiting` and `AgentWait`, the dismissed list,
    `PersonReason` and the findings' `escalation` column go, with the tests that held them, and those of a stale fix
    asked of a person become its status line's; `standingNotices` becomes
    `standingStatus`, whose lines, with `unsettledFix` and the setup gaps, answer a first `status` tool (the server's own
    status; each service's comparison comes with stage 26), which the first line of `findings` names. README.md, DESIGN.md and
    RUNBOOK.md lose the daily agent run. Depends on 21. Tests: `findingsNameTheStatusAndRepeatNoneOfIt`,
    `theStatusToolAnswersTheServersStatusToAnAgentToken`, `aFixNoDeploySettledIsAStatusLineSayingWhy`,
    `noToolAsksForAPerson`.
23. **The apps' new wire.** The schema anew: `SendRecords` and `GetSettings`, the launch's `sampled`, `rate` and
    `threshold`, `platform` `ios` and `android`, `records` (lines with their attributes, trace and span; operations;
    reports; a problem's context by `contextOf`), the settings in every answer, a settings call counting its install
    toward the deploy rule; the
    `services` table and `service set|list`; ingest keys of kind `app` and `server`, each taken for its own platforms; ingest's weights and `Sampled` beside `Estimated` in every count sampling makes an estimate of; lines
    as rows, the line bodies gone. Both SDKs: sampling by install, the settings kept and asked for, the device's
    ring of lines sent with a problem, `Vigil.operation` with its `traceparent`, its `tracestate`'s
    `vigil=s:<service>;r:<rate>` and `end`, a site's logged error
    and an operation's problem (a failure or a run past its budget) sent once a launch a name with its count; operations as rows; a problem's context lines
    deleted with its body; and ingest's refusal of a rate its service has not held in two days. Depends on 22. Tests:
    `aSampledInstallSendsItsLaunchLinesAndOperations`, `anInstallNotSampledSendsItsProblemsWithTheirContextAlone`,
    `anOperationsProblemOutsideTheSampleIsSentOnceALaunchWithItsCount`, `aRateIsWrittenInPlainDigitsInTheTracestate`,
    `anOperationWithNoSettingsCarriesNoRate`,
    `anInstallWithNoSettingsYetSendsItsProblemsAlone`, `theSettingsReachAnInstallInEveryAnswer`,
    `aSessionCountsByItsInstallsRate`, `aContextLineCountsNothing`, `anOperationsLinesAreInItsTrace`,
    `anOperationNotEndedIsAFailureAtTheNextStart`, `aBatchWhoseRateIsNoFractionIsRefused`,
    `theTwoSDKsSampleTheSameInstalls`, `aServiceIsMadeByItsFirstRecordAndSetByTheAdminAlone`,
    `anAppsBatchWithAServerKeyIsRefused`, `aServicesDeploysAreItsOwn`, `aServicesWindowsAndFixesAreItsOwn`,
    `aServicesKindIsToldByItsName`, `theCrashRateReadsTheSessionsAndCrashesSampled`,
    `anErrorRateReadsTheEstimatedSessions`, `aReleaseWaitsForSessionsSampled`, `aFixIsJudgedByItsRulesPopulation`,
    `sessionsAreCountedByTheMinuteSampledAndByWeight`, `anExposureIsStoredAsThisJSON`,
    `anExpectationRescaledByAWholeRatioStaysWhole`, `aCrashExpectationOverAWholeRatioStaysWhole`,
    `everyRateReplacedInTheLastTwoDaysIsStillTaken`, `aSampledBatchAtARateItsServiceNeverHeldIsRefused`,
    `aSettingsCallAnswersTheSettingsAndCountsItsInstall`, `aSettingsCallNamesItsInstallAndRelease`,
    `aProblemsContextIsKeptWithItsBodyAlone`, `aContextIsAProblemOfTheBatchSentByALaunchOutsideTheSample`,
    `aTraceOrSpanIDOfTheWrongShapeIsRefused`, `anOperationIsPlannedAsItEnded`, `anOperationsWeightIsSetByWhatItIs`;
    the two end-to-end tests of section 8, each also sending an operation.
24. **Operations judged.** `operation_minutes` and `durationBuckets`, `fell`, the rules `failure_rate`, `duration` and
    `volume`, the operation subject, `untracked` operations, and a rate-like subject's fix verified under a fifth of its
    opened rate. Depends on 23. Tests: `aRisenFailureRateOpensFailureRate`, `aSlowerP95OpensDuration`,
    `anOperationReachedLessOpensVolume`, `aRateFindingIsVerifiedUnderAFifthOfItsOpenedRate`,
    `aRiseIsVerifiedBackAtItsRateBefore`, `aRateThatDidNotFallIsARecurrence`, `aCrashGroupsAnyEventIsARecurrence`,
    `anOperationThatFailsAndNoFindingNamesIsUntracked`, `aLowerRateDecidesLaterAndOpensNothingFalse` (with failures from installs not sampled, and a rate changed between
    the windows), `aProblemFromOutsideTheSampleCountsInNoRate`, `operationNamesPastTheCapAreCountedAsOther`,
    `aPercentileIsReadFromTheHistogram`.
25. **The servers' SDK.** `VigilServer` in sdk/server, its own package, which takes swift-log,
    swift-distributed-tracing, AsyncHTTPClient and VigilWire alone (the gate's dependency check holding that
    list, and its gate part on Linux): its `LogHandler`, `Tracer` and `Instrument`, the held trace, sampling at the
    local root by a followed `vigil=` entry or the trace id, the per-minute cap on problem traces and its count
    records, the bounded in-memory queue and ring, and sends that make no record of their own. The schema's
    `platform` `server` and a record's own `sampled`, `rate` and `origin`. Ingest of
    server batches: services of kind `server`, their instances' hosts, a release a deploy at its first production
    record or settings call, the registration's
    `service=`, root operations as exposure, `ServerWindow`, a server's logged errors. An end-to-end test on Linux: a
    harness server, a Hummingbird server with the SDK, and a request made inside an app SDK's operation (the Kotlin
    SDK's, on the JVM), read back as one trace. Depends on 24. Tests:
    `aServersLogAtTheThresholdIsALoggedErrorAtItsSite`, `aSpanIsAnOperationAndARootIsExposure`,
    `aServersReleaseIsADeployAtItsFirstRecord`, `aServerBatchWithoutAVersionIsRefused`,
    `aServerBatchWithAnAppsKeyIsRefused`, `aSpanAnAppsOperationMadeIsStillAServersRoot`,
    `aServersVolumeIsJudgedOnAWholeWindowAlone`,
    `aTraceSampledOnOneServerIsSampledOnEvery`, `aProblemsTraceIsSentWholeWhateverTheRate`,
    `aTraceIsSampledAlikeOnEveryServer`, `anAppsFailedRequestAndTheServersLinesAreOneTrace`,
    `aServerDeployDecidesAtTheEndOfItsWindow`, `aServerSendsAFewProblemTracesAMinuteAndCountsTheRest`,
    `aSampledTraceIsSentWholePastTheProblemCap`, `aCarriedRateNoAppHasIsDecidedByTheServer`,
    `aFlagWithoutVigilsEntryIsDecidedByTheServer`, `aServersOperationsAreJudgedByOriginAndSummed`,
    `theServerQueueDropsItsOldestPastItsBound`, `theSDKsOwnSendsMakeNoSpanOrLine`.
26. **The agents' surface compacted.** Every answer as lines under a fields line; `status` whole (each service's
    newest deploy against the one before); `findings` as lines; the brief at 8 KiB with its Subject and Next; the five
    queries, `logs` with its filters, `operations` and `trace` new; `projects`, `timeline`, `events` and `deploys` go,
    what they answered moved into `status`, `groups --group` and the brief; a call's answer bytes counted. Depends on
    25. Tests: `anAnswerIsOneLineARecordUnderItsFieldsLine`, `clientTextInALineEndsNoFieldAndBeginsNoLine`,
    `theStatusFitsItsBound`, `aBriefFitsItsBound`, `logsNeedsAServiceAndAWindowOfADayAtMost`,
    `logsFiltersByAnAttributesValue`, `aTraceIsItsOperationsAsATreeAcrossServices`,
    `everyToolCallCountsItsAnswersBytes`.
27. **The switch.** The first production server of this code, in place of the Go server. Depends on 1-26. The Go
    server runs on the box under this project's former name, crashcart (its unit, its user, /var/lib/crashcart and
    its domain): vigil's names differ, so the switch stops and disables the Go server's unit and moves none of its
    files, and going back is starting it again; vigil takes over its domain and port, as the two never run at once.
    - Before it: what told the Go server by a check-in that a scheduled job had run, a database's dump first, is told
      by something else, since a backup that silently stops is the one loss nobody would notice once check-ins go.
    - The server starts on an empty database, by RUNBOOK.md's steps, on the developer's word to deploy; the two never
      run side by side. CI and agents take new keys and tokens, apps send only `SendRecords` from their next build,
      their release steps send `service=`, `version=` and `build=`, and the project's servers take `VigilServer`
      and register each deploy.
    - Before the first app build that sends `SendRecords` goes to review, the API is frozen, since that build stays
      installed for years: `GenerateAPI release` is a step that tagging the SDK runs, and the
      API.released.txt it writes into sdk/swift/Schema/v1 is committed; and
      `aBatchOfTheKeysInstalledAppsSendIsStillTaken` goes, as `generate` then refuses every field added to a released
      method, a `T?` too. From then on a new kind of record is a case more of its enum, its server deployed before the
      SDK that sends it (an older server answers the case 400, and the SDK deletes the batch), and any other change is a
      method of another name or a `v2` beside `v1`. Until then the schema changes freely, as no installed app sends
      it.
    - Tests: `theRunbooksQueriesRunOnADatabaseTheServerMade` (every `sql` block of RUNBOOK.md, run with the sqlite3
      CLI on a database made through the entry points; it fails where the CLI is not installed).
    - A week after it: Android's sampled sessions (launches) are compared per release against the exit records of its
      sampled installs, which every process death leaves. Their difference should be the processes still alive or not
      yet reported; a larger one is told to the developer before an Android crash_rate finding is acted on.
28. **Thirty days after the switch.** Depends on 27. `tool-calls` is read; a tool no agent called is removed, its
    answer moved into the brief where a brief needs it, and the answers with the most bytes are cut first.
