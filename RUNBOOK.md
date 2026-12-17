# Runbook

For agents operating a vigil server. The server is server/'s, built from server/SPEC.md. What is checked from here
is in deploy/, scripts/ and Gate; what lives on the box alone is marked *unchecked from here* and must be verified there
before relying on it.

## The deployment

- **The box** is the one machine vigil runs on: Debian 13, systemd, Caddy in front, SQLite and the bodies' files in
  /var/lib/vigil. No Docker: vigil is one binary; its unit is deploy/vigil.service.
- The names here are examples: the box is vigil.example.com, the service's user `vigil`, the binary
  /opt/vigil/bin/vigil and the settings file /etc/vigil/vigil.env. A box with others puts its own in
  their place in every command here, and tells the unit of them in a drop-in (Install step 3).

```
Caddy :443 ─► vigil 127.0.0.1:9003 ─┬─► SQLite /var/lib/vigil/vigil.db
   (vigil.service)                  └─► files /var/lib/vigil/blobs/
```

- vigil serves no page and tells no one by itself: an agent in a Claude Code session the developer opens pulls
  from it, `vigil status` first.

## Install

### 1. What the box needs

From the checkout the binary is built in:

```
ssh root@vigil.example.com apt install $(debian/section.sh run server)
```

debian/packages.txt says why each package is there: the run section is what the binary loads or reads (the release
check holds the binary to it), the server section what this runbook's commands use. Swift's runtime is inside the
binary.

On the box, as root, once: the service's user, and the folders of the binary and the settings.

```
useradd --system --user-group --home-dir /var/lib/vigil --no-create-home --shell /usr/sbin/nologin vigil
install -d /opt/vigil/bin
install -d -m 0700 /etc/vigil
```

### 2. The binary (built in a checkout on a Debian 13 machine)

The builder is Debian 13 as the box is: the binary takes the builder's glibc, so it is built on no other system.

```
gate test --all
gate release-check            # builds bin/vigil-linux-amd64, starts it once here and once alone in bare Debian 13
scp bin/vigil-linux-amd64 root@vigil.example.com:/opt/vigil/bin/vigil.new
ssh root@vigil.example.com 'chown vigil:vigil /opt/vigil/bin/vigil.new && mv /opt/vigil/bin/vigil.new /opt/vigil/bin/vigil'
```

- `gate release-check` is required before the copy: `gate test` builds the debug configuration alone. It refuses a
  binary that loads a library of a package step 1 does not install, needs a glibc newer than Debian 13's, or whose
  `vigil version` is not the checkout's commit.
- Copy to `.new` and move it into place: Linux refuses to write a running executable, and scp fails with
  `dest open …: Failure`.
- bin/vigil-linux-amd64.unstripped is the same build with its symbols: keep it on the builder, to name
  the addresses of a crash of that version.

### 3. The unit

```
scp deploy/vigil.service root@vigil.example.com:/etc/systemd/system/
scp deploy/vigil-admin root@vigil.example.com:/usr/local/sbin/
ssh root@vigil.example.com systemctl daemon-reload
```

Copy both again with any upgrade that changes them, then `systemctl daemon-reload`.

A box whose user, settings file or binary is another, or that wants more of systemd, says so in a drop-in, never in a
changed copy of the unit: an upgrade's copy would take the change away. It is
/etc/systemd/system/vigil.service.d/<any name>.conf, there before the unit is copied, and the lines that are empty
take the unit's own value away (without them systemd reads both settings files, and refuses a second `ExecStart=`):

```
[Unit]
OnFailure=<a unit of the box's own that tells someone; without one a failure reaches only the journal>

[Service]
User=<user>
Group=<group>
EnvironmentFile=
EnvironmentFile=<settings file>
ExecStart=
ExecStart=<binary> serve
```

`vigil-admin` takes the user and group, the settings file, the binary and the state directory with its mode from the
unit as systemd has it, so they are written in the drop-in alone. `systemctl cat vigil` prints the unit with its drop-ins.

### 4. Settings: /etc/vigil/vigil.env (root, 0600)

```
DATABASE_PATH=/var/lib/vigil/vigil.db
PUBLIC_URL=https://vigil.example.com
```

- *Unchecked from here*: the box's Caddyfile forwards vigil.example.com to 127.0.0.1:9003.
- Optional: `BLOB_DIR` (default blobs/ beside the database; elsewhere it needs `ReadWritePaths=` in the unit),
  `LISTEN_ADDR` (default 127.0.0.1:9003), `LOG_LEVEL` (the libraries' records: trace, debug, info, notice, warning,
  error or critical; default notice).
- Never `CLOCK_FILE`, `WORKER_OFF` or `DATABASE_FAILS_WHILE`: they are the tests' levers,
  and serve writes `serve: test levers set` (warning) when one is set.
- A setting vigil cannot work with stops the start with one line on stderr, exit 2:
  `journalctl -u vigil | grep 'vigil: '` names the setting, its value and the fix.

### 5. Start

```
vigil-admin init                               # once: the database and blobs/
systemctl enable --now vigil
curl -fsS http://127.0.0.1:9003/health            # ok, 0 reports waiting
journalctl -u vigil -o cat | tail
```

vigil-admin's run makes /var/lib/vigil (0750), as the unit does; `init` makes the SQLite file there (0640),
its schema, and blobs/. No other command makes them: every command that opens the database refuses a
`DATABASE_PATH` where no database is, or a `BLOB_DIR` that does not exist, so a path written wrong in vigil.env
never starts an empty database. The journal of a first start, each line one JSON object:

```
{"batches":0,"days":0,"level":"info","lines":0,"minutes":0,"msg":"sweep","operations":0,"reports":0,"time":"2026-12-11T10:18:29.172Z"}
{"level":"info","msg":"serve: caught up","time":"2026-12-11T10:18:29.173Z"}
{"host":"127.0.0.1","level":"info","msg":"serve: listening","port":9003,"time":"2026-12-11T10:18:29.220Z","version":"03fc2c40"}
```

`version` is the commit the binary was built from, as `vigil version` prints it.

### 6. Seed

`vigil-admin <command>` (as root) runs the CLI with the service's settings and user; `vigil-admin help`
lists the commands. A project's and a token's name is a lower-case letter, then lower-case letters, digits and
hyphens, 64 at most.

```
vigil-admin project create shop                   # prints its app key, the SDK's start call and CI's two curl calls
vigil-admin token create shop-ci --scope ci       # the apps' release steps, each registering with service=ios or android
vigil-admin token create claude                   # agents: VIGIL_TOKEN, and MCP
```

A project is one codebase: its iOS and Android apps are its services `ios` and `android`, made by the first batch or
registration of each, and `vigil-admin service list shop` shows them with their settings. Each token is shown once: keep
it where the CI and the agents read theirs. Revoking a shipped app's ingest key stops every installed
build that carries it.

A binary the app ships that has no symbol file and never will (a vendor's library shipped stripped) is declared
symbol-less, by the file name the project's setup gap shows (`vigil brief --id setup-<project>` writes the
command out; ASCII letters, digits and `._+-`). Until then each of its crashes is an unsymbolicated error, which
keeps its release's deploy from passing and from verifying a fix; from then on its crashes are groups, told by the
binary's name and offset. Errors already read stay as they were read, so a deploy watching at the declaration
stays inconclusive and the next one is clean.

```
vigil-admin binary declare android libvendor.so --reason 'the vendor ships it stripped'
vigil-admin binary list android
vigil-admin binary undeclare android libvendor.so   # errors read from now on need its file again
```

A key put back by hand (a database rebuilt with no copy, while builds holding the key are installed), as the
service's user, while serve runs; ingest answers the key at once and `vigil-admin key list android` then names
it as the newest:

```sql
INSERT INTO ingest_keys (key, project_id, kind, created_at)
SELECT '<key>', id, 'app', CAST(strftime('%s','now') AS INTEGER) * 1000000 FROM projects WHERE slug = 'android';
```

(`sudo -u vigil sqlite3 -cmd '.timeout 30000' /var/lib/vigil/vigil.db`.)

### 7. The deploy check

After an install or upgrade, one batch through the public URL proves the route, the key, the store and the worker.
Its environment keeps it out of every count.

```
curl -X POST https://vigil.example.com/v1/SendRecords \
  -H 'Content-Type: application/json' -H 'Authorization: Bearer <the app ingest key>' \
  -d '{"batchID":"<a lowercase UUID>","launch":{"installID":"dec0de00-0000-4000-8000-000000000001","version":"deploy-check","build":"<vigil version>","environment":"deploy-check","osVersion":"0","deviceModel":"curl","platform":{"android":{}},"sampled":false,"rate":1,"threshold":"error"},
       "launchStart":false,
       "records":[{"androidExit":{"reason":10,"status":0,"importance":100,"pssKB":0,"rssKB":0,"at":<now in ms>,"processName":"deploy-check","pid":1}}]}'
```

It answers 200 and `{"batchID":"<the batch's>","settings":{…}}`; a 200 without it is Caddy's, not vigil's: its route to
127.0.0.1:9003 is missing (step 4). `at` or `pid` must differ from an earlier check's (a report is stored once), as must
`batchID`. The body is sdk/swift/Schema/v1's `SendRecords` input: a key left out is answered 400, unless its field is
written `T?` there. Then:

```sql
SELECT id, kind, symbolication, launch FROM reports WHERE instance = 'dec0de00-0000-4000-8000-000000000001';
```

```
1|androidExit|{"done":{"_0":{"exceptions":[],"outcome":"other"}}}|{"appBinaries":[],"counts":false,"deviceModel":"curl","osVersion":"0"}
```

and the journal has `ingest: stored` with `"reports":1,"session":false`, then `worker: symbolicated`. Each check
leaves a `releases` row `deploy-check` of its build, which nothing sweeps.

## Upgrade

On the box, as root, before installing:

```
v=$(/opt/vigil/bin/vigil version | cut -d' ' -f2)
sqlite3 -cmd '.timeout 30000' /var/lib/vigil/vigil.db "VACUUM INTO '/root/vigil-predeploy-$v.db'"
cp /opt/vigil/bin/vigil /root/vigil-$v.bin
```

- `vigil version` prints the commit the running binary was built from, so both files are named by the version
  being left.
- `VACUUM INTO` copies one consistent snapshot of the live WAL database in a single read transaction while vigil
  keeps writing; the CLI's `.backup` starts over each time another connection writes, which ingest does all the time.
- Going back needs no copy of blobs/: a body is written under a new key and never changed, so a file the restored
  database does not name is swept with its day.
- The schema is version 1 (`PRAGMA user_version`), edited in place until the switch (server/SPEC.md section 10, stage 27): until then an
  upgrade that changes it starts on a new database: the old file moved away, then `vigil-admin init`. After the
  switch the first schema change brings version 2 and the step that upgrades a database to it, not written yet. A
  binary refuses a database of a version it does not know, so going back needs both the database copy and the old
  binary.

Then `systemctl stop vigil`, Install's step 2 (and 3 when the unit changed), `systemctl start vigil`, and
the deploy check.

## Restore (going back)

What arrived after the copy is lost. As root:

```
systemctl stop vigil
rm -f /var/lib/vigil/vigil.db-wal /var/lib/vigil/vigil.db-shm
install -o vigil -g vigil -m 0640 /root/vigil-predeploy-<version>.db /var/lib/vigil/vigil.db
install -o vigil -g vigil -m 0755 /root/vigil-<version>.bin /opt/vigil/bin/vigil
systemctl start vigil
curl -fsS http://127.0.0.1:9003/health
```

*Written from the procedure, not run on the box.*

## Backup

The database first, then blobs/: a row is written after its file and deleted before it, so every file a row of the
copy names is in the archive. As root:

```
sqlite3 -cmd '.timeout 30000' /var/lib/vigil/vigil.db "VACUUM INTO '/root/vigil-backup.db'"
tar -C /var/lib/vigil -czf /root/vigil-blobs.tar.gz blobs
```

Restore onto a stopped vigil: the copy as vigil.db (0640, no -wal or -shm beside it), blobs/ unpacked beside
it, both owned by vigil. *Written from the procedure, not run on the box.*

## What a stop and a kill lose

- `systemctl stop` (SIGTERM): nothing. serve exits 0 within a second, or once the write under way has ended
  (the daily sweep's is the longest); reports still waiting are read at the next
  start.
- A kill -9, a power loss, a watchdog kill: nothing that was answered 2xx. A batch, its session, its counts and its
  reports are one transaction, and a waiting report is read at the next start. What can stay behind is a body file
  whose transaction never committed, which its day's sweep deletes, and the temporary file of a symbol file upload
  cut midway, which the next start deletes (`serve: interrupted uploads deleted`).
- A full disk: ingest answers 500 (the SDK keeps its batch and sends it again), reads go on, and with
  space back it goes on without a restart.

## Diagnosis: the journal

`journalctl -u vigil -o cat` prints each line as the JSON alone: `time` (UTC, milliseconds), `level`, `msg`,
then the line's own fields. Start with what went wrong:

```
journalctl -u vigil -o cat | grep -E '"level":"(error|warning)"'
```

The few lines that are not JSON are a start's refusal (`vigil: …`, stderr) and systemd's own.

**error**: the server or what it depends on failed.
- `api: unexpected` (`method`, `path`, `error`, `token` once read, `project` when the key or the request named one):
  a request answered 500, with no `api: refused` line beside it. With `error` beginning `not counted`, a tool call
  whose count could not be written, whatever it was answered: while the database's writer fails and its readers
  answer, a tool call answered 200 or refused (a read tool's, or a verb's refused before its write) writes this line
  alone, and a call answered 500 writes it second.
  With path `/health` it is the 503: the database's writer does not answer.
- `worker: failed` (`report`, `file`, `attempts`, `next_try_at_ms`, `error`): a report's body or symbol file could
  not be read; it is tried again by itself. `worker: stopped`: the database failed under the worker; the report stays
  due.
- `verify: failed` (`deploy`, `error`): one deploy's look failed and is made again an hour later. `verify: stopped`,
  `daily: stopped` (`error`): the database or the disk failed under that pass; the next tick runs
  it again (the daily pass an hour later).
- `systemd: notify failed`: serve could not reach systemd's socket; the watchdog will restart it.
- `api: refused` or `ingest: refused` with a `status` of 500 or more.

**warning**
- `serve: pass running long` (`pass`: daily or verify; `started_at_ms`): a pass of the tick has run 30 s.
  When systemd then writes `Watchdog timeout` (after 180 s without a tick) and kills serve, this line names the pass
  that did not return.
- `serve: test levers set` (`levers`): vigil.env holds a setting only tests give; remove it.

**notice**: a client or a person was refused.
- `ingest: refused` (`method`, `path`, `status`, `code`, `detail`, and `project` once the key named one): a batch or a
  settings call refused. A 400 is a batch the SDK then drops for good. A 429 is a line of its own (`project`, `limit`,
  `detail`): a second's first is written, the rest of that second are not.
- `ingest: old format refused` (`answered`, at most one line a second): installed builds of an SDK from
  before `SendRecords` are sending to `/v1/batches`; each is answered 400 so the build drops the batch and stops.
  Expected for months after an app moved to `SendRecords`, and nothing to fix on the box.
- `api: refused` (`method`, `path`, `status`, `code`, `detail`, `token` once read, `project` when the request named
  one): an agent's or CI's call refused. A release step's missing part that was sent and refused is one of these
  lines, or an `api: unexpected` one where the server failed; with neither, it was never sent.

**info**: what was stored and decided.
- `ingest: stored` (`project`, `batch`, `lines`, `operations`, `reports`, `duplicate_reports`, `unreadable`,
  `session`, `deploy` when the batch made one), `ingest: already stored`, `settings: answered` (`project`, `service`, `version`, `build`,
  `counts`, whether a production call counted its install, and `deploy` when that install made one), `symbols: stored`, `releases: registered`.
- `worker: symbolicated` (`report`, `outcome`, `named`, `unnamed`, `unreadable`, `no_symbol_file`, `unread_trace`
  when a native crash's exit record gave no frames (why, a case of `UnreadTrace` in server/Sources/Domain/Report.swift), and
  `unreadable_files`, each a kind and debug id of an uploaded file that could not be parsed), `worker: not read`
  (`reason`), `worker: deleted meanwhile`.
- `verify: found` (a look opened findings before its verdict), `verdict` (`deploy`, `verdict`, `before_sessions_sampled`,
  `after_sessions_sampled`, the sessions sampled, which decide; `regressions`, `unsymbolicated`, `findings`), `verify: pass` (`looked`), `untracked` (`project`,
  `finding`, `group`: one per finding the daily pass opened), `sweep` (`reports`, `operations`, `lines`, `batches`, `minutes`,
  `days` deleted; once a day).
- `tool` (`tool`, `token`, `duration_ms`, `outcome`: ok or the error code): every tool call of an agent.
- `binary: declared` (`project`, `binary`, `reason`), `binary: undeclared`, `service: set` (`project`, `service`,
  `old`, `new`): serve saw `vigil-admin binary` or `vigil-admin service set` change the declarations or a service's
  settings (within a second; one made while serve is stopped has systemd-run's line alone).
- `serve: listening`, `serve: caught up`, `serve: interrupted uploads deleted`.

An admin command leaves no line of vigil's: `journalctl -g 'Started \[systemd-run\] /opt/vigil/bin/vigil '`
names each run, outside `-u vigil`, for as long as the journal is kept.

`/health` answers `ok, N reports waiting` (and `, M failed` when reads failed): near 0 is healthy.
`vigil status` says so (`reportsWaiting`) once reports wait over 10 minutes.

## Diagnosis: the database

`sqlite3 -readonly /var/lib/vigil/vigil.db`. A time is unix microseconds
(`datetime(col/1000000,'unixepoch')`), a count's `minute` is minutes (`datetime(minute*60,'unixepoch')`),
`tool_days.day` is days. A `?` is the project's id, or its service's where the query says so (query 1). Every query below is run against a database a test
makes through the server's entry points (AcceptanceTests' `theRunbooksQueriesRunOnADatabaseTheServerMade`), so each
names tables and columns as they are; *unchecked on the box*.

1. A project shows nothing, and the ids; its services with what they are sampled and judged by (`vigil-admin
   service list <project>` says the same):

```sql
SELECT p.id, p.slug, datetime(max(b.received_at)/1000000,'unixepoch') AS last_batch
FROM projects p LEFT JOIN batches b ON b.project_id = p.id GROUP BY p.id;
SELECT s.id, p.slug, s.name, s.kind, s.settings FROM services s JOIN projects p ON p.id = s.project_id;
```

2. Keys and tokens:

```sql
SELECT p.slug, k.key, k.kind, datetime(k.created_at/1000000,'unixepoch') FROM ingest_keys k
JOIN projects p ON p.id = k.project_id ORDER BY k.created_at;
SELECT name, scope, datetime(created_at/1000000,'unixepoch') FROM api_tokens;
```

3. What was counted, by release of one service (`?` the service's id):

```sql
SELECT r.version, r.build, sum(s.sessions_estimated), sum(s.sessions_sampled), sum(s.crashed_estimated),
  sum(s.crashed_sampled), datetime(min(s.minute)*60,'unixepoch'),
  datetime(max(s.minute)*60,'unixepoch')
FROM session_minutes s JOIN releases r ON r.id = s.release_id WHERE s.service_id = ? GROUP BY r.id;
```

4. Why a release is no deploy yet (it needs three production installs; `?` the service's id):

```sql
SELECT r.version, r.build, count(*) FROM release_installs i JOIN releases r ON r.id = i.release_id
WHERE r.service_id = ? GROUP BY r.id;
```

5. Why a deploy got its verdict, or when its next look is, and its commit range (`verification` holds
   `decided.verdict` and `decided.evidence`: before, after, regressions, sessionsToDecide, unsymbolicated); the
   journal's `verdict` line says the same:

```sql
SELECT d.id, r.version, r.build, datetime(d.at/1000000,'unixepoch'), d.previous_id, d.range,
  datetime(json_extract(d.verification,'$.watching.nextLookAt')/1000000,'unixepoch') AS next_look, d.verification
FROM deploys d JOIN releases r ON r.id = d.release_id
WHERE r.service_id IN (SELECT id FROM services WHERE project_id = ?) ORDER BY d.id;
```

6. What CI registered:

```sql
SELECT service_id, version, build, datetime(registered_at/1000000,'unixepoch'), json_array_length(commits),
  json_extract(commits,'$[0]') AS newest, debug_ids
FROM releases WHERE service_id IN (SELECT id FROM services WHERE project_id = ?);
```

7. Who moved a finding, with which words (`author` is a token's name, or `vigil`):

```sql
SELECT id, project_id, subject, state, datetime(opened_at/1000000,'unixepoch') FROM findings;
SELECT finding_id, datetime(at/1000000,'unixepoch'), author, entry FROM finding_log ORDER BY id;
```

8. Reports waiting or failed:

```sql
SELECT id, service_id, kind, datetime(received_at/1000000,'unixepoch'), datetime(next_try_at/1000000,'unixepoch'),
  substr(symbolication,1,120)
FROM reports WHERE symbolication = '{"waiting":{}}' OR next_try_at IS NOT NULL;
```

9. Unsymbolicated errors with the files they lacked, the binaries declared symbol-less, and reports not read:

```sql
SELECT p.slug, b.name, b.reason, datetime(b.declared_at/1000000,'unixepoch')
FROM symbolless_binaries b JOIN projects p ON p.id = b.project_id;
SELECT r.version, r.build, datetime(u.minute*60,'unixepoch'), u.count, u.missing
FROM unsymbolicated_minutes u JOIN releases r ON r.id = u.release_id;
SELECT id, kind, substr(symbolication,1,100) FROM reports
WHERE json_type(symbolication,'$.raw') IS NOT NULL OR json_type(symbolication,'$.failed') IS NOT NULL;
```

10. What was uploaded (its size: `ls -l /var/lib/vigil/blobs/<blob_key>`):

```sql
SELECT kind, debug_id, datetime(uploaded_at/1000000,'unixepoch'), blob_key FROM symbol_files WHERE project_id = ?;
```

11. Events counted against bodies kept:

```sql
SELECT g.id, substr(g.title,1,50), r.version, gr.events,
  (SELECT count(*) FROM reports e
   WHERE e.group_id = gr.group_id AND e.release_id = gr.release_id AND e.blob_key IS NOT NULL)
FROM group_releases gr JOIN groups g ON g.id = gr.group_id JOIN releases r ON r.id = gr.release_id
WHERE g.service_id IN (SELECT id FROM services WHERE project_id = ?);
```

12. Tool calls (also `vigil-admin tool-calls`):

```sql
SELECT date(day*86400,'unixepoch'), tool, token, calls FROM tool_days ORDER BY day, tool;
```

13. Reports by kind and outcome:

```sql
SELECT kind, json_extract(symbolication,'$.done._0.outcome'), count(*), sum(blob_key IS NOT NULL),
  sum(group_id IS NOT NULL)
FROM reports GROUP BY 1, 2;
```

14. Size:

```sql
SELECT (SELECT count(*) FROM batches), (SELECT count(*) FROM reports), (SELECT count(*) FROM lines),
  (SELECT page_count*page_size FROM pragma_page_count, pragma_page_size);
```

Not answerable from the box: why a group opened no untracked finding (the `untracked` line is written only for one
that opened; server/SPEC.md section 6.5 says which groups wait: a deploy still watching judges them, or the project
holds three open).

## Agents

vigil runs no agent and keeps no schedule: the developer opens a Claude Code session, and its agent pulls
`vigil status` (what only the server knows: reports stuck, a project silent or never deployed, a fix no deploy
settled, a release step's gaps), then `vigil findings`, each finding's brief, and the verbs. A finding no agent took
waits in the work list until one does.
