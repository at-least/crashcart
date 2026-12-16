# Runbook

For agents operating a crashcart server. The server is server/'s, built from server/SPEC.md. What is checked from here
is in deploy/, scripts/ and Gate; what lives on the box alone is marked *unchecked from here* and must be verified there
before relying on it.

## The deployment

- **The box** is the one machine crashcart runs on: Debian 13, systemd, Caddy in front, SQLite and the bodies' files in
  /var/lib/crashcart. No Docker: crashcart is one binary; its unit is deploy/crashcart.service.
- The names here are examples: the box is crashcart.example.com, the service's user `crashcart`, the binary
  /opt/crashcart/bin/crashcart and the settings file /etc/crashcart/crashcart.env. A box with others puts its own in
  their place in every command here, and tells the unit of them in a drop-in (Install step 3).

```
Caddy :443 ─► crashcart 127.0.0.1:9003 ─┬─► SQLite /var/lib/crashcart/crashcart.db
   (crashcart.service)                  └─► files /var/lib/crashcart/blobs/
```

- crashcart serves no page. A person is told over Telegram (TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_IDS in
  crashcart.env; with neither nobody is told), and asks an agent the rest: `crashcart attention`.

## Install

### 1. What the box needs

From the checkout the binary is built in:

```
ssh root@crashcart.example.com apt install $(debian/section.sh run server)
```

debian/packages.txt says why each package is there: the run section is what the binary loads or reads (the release
check holds the binary to it), the server section what this runbook's commands use. Swift's runtime is inside the
binary.

On the box, as root, once: the service's user, and the folders of the binary and the settings.

```
useradd --system --user-group --home-dir /var/lib/crashcart --no-create-home --shell /usr/sbin/nologin crashcart
install -d /opt/crashcart/bin
install -d -m 0700 /etc/crashcart
```

### 2. The binary (built in a checkout on a Debian 13 machine)

The builder is Debian 13 as the box is: the binary takes the builder's glibc, so it is built on no other system.

```
gate test --all
gate release-check            # builds bin/crashcart-linux-amd64, starts it once here and once alone in bare Debian 13
scp bin/crashcart-linux-amd64 root@crashcart.example.com:/opt/crashcart/bin/crashcart.new
ssh root@crashcart.example.com 'chown crashcart:crashcart /opt/crashcart/bin/crashcart.new && mv /opt/crashcart/bin/crashcart.new /opt/crashcart/bin/crashcart'
```

- `gate release-check` is required before the copy: `gate test` builds the debug configuration alone. It refuses a
  binary that loads a library of a package step 1 does not install, needs a glibc newer than Debian 13's, or whose
  `crashcart version` is not the checkout's commit.
- Copy to `.new` and move it into place: Linux refuses to write a running executable, and scp fails with
  `dest open …: Failure`.
- bin/crashcart-linux-amd64.unstripped is the same build with its symbols: keep it on the builder, to name
  the addresses of a crash of that version.

### 3. The unit

```
scp deploy/crashcart.service root@crashcart.example.com:/etc/systemd/system/
scp deploy/crashcart-admin root@crashcart.example.com:/usr/local/sbin/
ssh root@crashcart.example.com systemctl daemon-reload
```

Copy both again with any upgrade that changes them, then `systemctl daemon-reload`.

A box whose user, settings file or binary is another, or that wants more of systemd, says so in a drop-in, never in a
changed copy of the unit: an upgrade's copy would take the change away. It is
/etc/systemd/system/crashcart.service.d/<any name>.conf, there before the unit is copied, and the lines that are empty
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

`crashcart-admin` takes the user, the settings file and the binary from the unit as systemd has it, so they are written
in the drop-in alone. `systemctl cat crashcart` prints the unit with its drop-ins.

### 4. Settings: /etc/crashcart/crashcart.env (root, 0600)

```
DATABASE_PATH=/var/lib/crashcart/crashcart.db
PUBLIC_URL=https://crashcart.example.com
TELEGRAM_BOT_TOKEN=<the token BotFather printed>
TELEGRAM_CHAT_IDS=<the chats to tell, apart by commas>
```

- `TELEGRAM_BOT_TOKEN` and `TELEGRAM_CHAT_IDS` are how a person is told of a finding no agent can act on: serve does
  not start with one alone, and stops at a token Telegram refuses. A chat's id is a whole number, a group's negative;
  the bot must have been opened in each chat, or Telegram refuses the chat (`crashcart attention` then names it).
- Both left out or empty, serve runs without Telegram: it writes `telegram: off` (warning) at start, and `crashcart attention`
  has the notice `telegramOff` until they are given. What needs a person is in `crashcart attention`'s `needs` as
  always, and someone has to ask for it. Once they are given and serve is restarted, one message to each chat says how many
  findings came to need a person while it was off, or waited unsent when it went off, and still do; `needs` has them.
  What begins to need a person from then is told each in a message of its own.
  A chat that refused that first message (`telegram: sent` with `refused`: its id is wrong, or the bot was not opened in
  it), or that is added later, is not sent it again: read `needs` then.
- A chat taken out of `TELEGRAM_CHAT_IDS` is sent nothing from the restart on: what still waited for it is dropped. Findings
  that no chat took, and that wait for no other chat, are then told to the chats now set in one message that counts them.
- *Unchecked from here*: the box's Caddyfile forwards crashcart.example.com to 127.0.0.1:9003.
- Optional: `BLOB_DIR` (default blobs/ beside the database; elsewhere it needs `ReadWritePaths=` in the unit),
  `LISTEN_ADDR` (default 127.0.0.1:9003), `LOG_LEVEL` (the libraries' records: trace, debug, info, notice, warning,
  error or critical; default notice).
- Never `CLOCK_OFFSET_SECONDS`, `CLOCK_FROZEN`, `WORKER_OFF` or `DATABASE_FAILS_WHILE`: they are the tests' levers,
  and serve writes `serve: test levers set` (warning) when one is set.
- A setting crashcart cannot work with stops the start with one line on stderr, exit 2:
  `journalctl -u crashcart | grep 'crashcart: '` names the setting, its value and the fix.

### 5. Start

```
crashcart-admin init                               # once: the database and blobs/
systemctl enable --now crashcart
curl -fsS http://127.0.0.1:9003/health            # ok, 0 reports waiting
journalctl -u crashcart -o cat | tail
```

crashcart-admin's run makes /var/lib/crashcart (0750), as the unit does; `init` makes the SQLite file there (0640),
its schema, and blobs/. No other command makes them: every command that opens the database refuses a
`DATABASE_PATH` where no database is, or a `BLOB_DIR` that does not exist, so a path written wrong in crashcart.env
never starts an empty database. The journal of a first start, each line one JSON object:

```
{"batches":0,"days":0,"level":"info","lines":0,"minutes":0,"msg":"sweep","reports":0,"time":"2026-12-11T10:18:29.172Z"}
{"level":"info","msg":"serve: caught up","time":"2026-12-11T10:18:29.173Z"}
{"host":"127.0.0.1","level":"info","msg":"serve: listening","port":9003,"time":"2026-12-11T10:18:29.220Z","version":"03fc2c40"}
```

`version` is the commit the binary was built from, as `crashcart version` prints it.

### 6. Seed

`crashcart-admin <command>` (as root) runs the CLI with the service's settings and user; `crashcart-admin help`
lists the commands. A project's and a token's name is a lower-case letter, then lower-case letters, digits and
hyphens, 64 at most.

```
crashcart-admin project create ios                    # each prints its ingest key, the SDK's start call and CI's two curl calls
crashcart-admin project create android
crashcart-admin token create ios-ci --scope ci        # the iOS release step
crashcart-admin token create android-ci --scope ci    # the Android release step
crashcart-admin token create claude                   # agents: CRASHCART_TOKEN, and MCP
```

Each token is shown once: keep it where the CI and the agents read theirs. Revoking a shipped app's ingest key stops every installed
build that carries it.

A binary the app ships that has no symbol file and never will (a vendor's library shipped stripped) is declared
symbol-less, by the file name the project's setup gap shows (`crashcart brief --id setup-<project>` writes the
command out; ASCII letters, digits and `._+-`). Until then each of its crashes is an unsymbolicated error, which
keeps its release's deploy from passing and from verifying a fix; from then on its crashes are groups, told by the
binary's name and offset. Errors already read stay as they were read, so a deploy watching at the declaration
stays inconclusive and the next one is clean.

```
crashcart-admin binary declare android libvendor.so --reason 'the vendor ships it stripped'
crashcart-admin binary list android
crashcart-admin binary undeclare android libvendor.so   # errors read from now on need its file again
```

A key put back by hand (a database rebuilt with no copy, while builds holding the key are installed), as the
service's user, while serve runs; ingest answers the key at once and `crashcart-admin key list android` then names
it as the newest:

```sql
INSERT INTO ingest_keys (key, project_id, created_at)
SELECT '<key>', id, CAST(strftime('%s','now') AS INTEGER) * 1000000 FROM projects WHERE slug = 'android';
```

(`sudo -u crashcart sqlite3 -cmd '.timeout 30000' /var/lib/crashcart/crashcart.db`.)

### 7. The deploy check

After an install or upgrade, one batch through the public URL proves the route, the key, the store and the worker.
Its environment keeps it out of every count.

```
curl -X POST https://crashcart.example.com/v1/SendBatch \
  -H 'Content-Type: application/json' -H 'Authorization: Bearer <the android ingest key>' \
  -d '{"batchID":"<a lowercase UUID>","launch":{"installID":"dec0de00-0000-4000-8000-000000000001","version":"deploy-check","build":"<crashcart version>","environment":"deploy-check","osVersion":"0","deviceModel":"curl","platform":{"android":{}}},
       "launchStart":false,"logs":[],
       "reports":[{"androidExit":{"reason":10,"status":0,"importance":100,"pssKB":0,"rssKB":0,"at":<now in ms>,"processName":"deploy-check","pid":1}}]}'
```

It answers 200 and `{"batchID":"<the batch's>"}`; a 200 without it is Caddy's, not crashcart's: its route to
127.0.0.1:9003 is missing (step 4). `at` or `pid` must differ from an earlier check's (a report is stored once), as must
`batchID`. The body is sdk/swift/Schema/v1's `SendBatch` input: a key left out is answered 400, unless its field is
written `T?` there. Then:

```sql
SELECT id, kind, symbolication, launch FROM reports WHERE install_id = 'dec0de00-0000-4000-8000-000000000001';
```

```
1|androidExit|{"done":{"_0":{"exceptions":[],"outcome":"other"}}}|{"appBinaries":[],"counts":false,"deviceModel":"curl","osVersion":"0"}
```

and the journal has `ingest: stored` with `"reports":1,"session":false`, then `worker: symbolicated`. Each check
leaves a `releases` row `deploy-check` of its build, which nothing sweeps.

## Upgrade

On the box, as root, before installing:

```
v=$(/opt/crashcart/bin/crashcart version | cut -d' ' -f2)
sqlite3 -cmd '.timeout 30000' /var/lib/crashcart/crashcart.db "VACUUM INTO '/root/crashcart-predeploy-$v.db'"
cp /opt/crashcart/bin/crashcart /root/crashcart-$v.bin
```

- `crashcart version` prints the commit the running binary was built from, so both files are named by the version
  being left.
- `VACUUM INTO` copies one consistent snapshot of the live WAL database in a single read transaction while crashcart
  keeps writing; the CLI's `.backup` starts over each time another connection writes, which ingest does all the time.
- Going back needs no copy of blobs/: a body is written under a new key and never changed, so a file the restored
  database does not name is swept with its day.
- The schema is version 1 (`PRAGMA user_version`), edited in place until the switch (server/SPEC.md section 10, stage 21): until then an
  upgrade that changes it starts on a new database: the old file moved away, then `crashcart-admin init`. After the
  switch the first schema change brings version 2 and the step that upgrades a database to it, not written yet. A
  binary refuses a database of a version it does not know, so going back needs both the database copy and the old
  binary.

Then `systemctl stop crashcart`, Install's step 2 (and 3 when the unit changed), `systemctl start crashcart`, and
the deploy check.

## Restore (going back)

What arrived after the copy is lost. As root:

```
systemctl stop crashcart
rm -f /var/lib/crashcart/crashcart.db-wal /var/lib/crashcart/crashcart.db-shm
install -o crashcart -g crashcart -m 0640 /root/crashcart-predeploy-<version>.db /var/lib/crashcart/crashcart.db
install -o crashcart -g crashcart -m 0755 /root/crashcart-<version>.bin /opt/crashcart/bin/crashcart
systemctl start crashcart
curl -fsS http://127.0.0.1:9003/health
```

*Written from the procedure, not run on the box.*

## Backup

The database first, then blobs/: a row is written after its file and deleted before it, so every file a row of the
copy names is in the archive. As root:

```
sqlite3 -cmd '.timeout 30000' /var/lib/crashcart/crashcart.db "VACUUM INTO '/root/crashcart-backup.db'"
tar -C /var/lib/crashcart -czf /root/crashcart-blobs.tar.gz blobs
```

Restore onto a stopped crashcart: the copy as crashcart.db (0640, no -wal or -shm beside it), blobs/ unpacked beside
it, both owned by crashcart. *Written from the procedure, not run on the box.*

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

`journalctl -u crashcart -o cat` prints each line as the JSON alone: `time` (UTC, milliseconds), `level`, `msg`,
then the line's own fields. Start with what went wrong:

```
journalctl -u crashcart -o cat | grep -E '"level":"(error|warning)"'
```

The few lines that are not JSON are a start's refusal (`crashcart: …`, stderr) and systemd's own.

**error**: the server or what it depends on failed.
- `api: unexpected` (`method`, `path`, `error`): a request answered 500. With path `/health` it is the 503: the
  database's writer does not answer.
- `worker: failed` (`report`, `file`, `attempts`, `next_try_at_ms`, `error`): a report's body or symbol file could
  not be read; it is tried again by itself. `worker: stopped`: the database failed under the worker; the report stays
  due.
- `verify: failed` (`deploy`, `error`): one deploy's look failed and is made again an hour later. `verify: stopped`,
  `person: stopped`, `daily: stopped` (`error`): the database or the disk failed under that pass; the next tick runs
  it again (the daily pass an hour later).
- `telegram: getMe failed`: Telegram did not answer at start; nobody is told through it until it does.
  `telegram: sent` with `"delivery":"failed"`: a send that is tried again.
- `systemd: notify failed`: serve could not reach systemd's socket; the watchdog will restart it.
- `api: refused` or `ingest: refused` with a `status` of 500 or more.

**warning**
- `serve: pass running long` (`pass`: daily, verify or person; `started_at_ms`): a pass of the tick has run 30 s.
  When systemd then writes `Watchdog timeout` (after 180 s without a tick) and kills serve, this line names the pass
  that did not return.
- `telegram: sent` with `"delivery":"refused"` (`chat`, `error`): the chat blocked or removed the bot;
  `crashcart attention` names the chat until a later message to it is delivered. Add the bot back or take the chat out of
  TELEGRAM_CHAT_IDS.
- `telegram: off` (`detail`): serve started with neither of Telegram's settings (Install step 4), so nobody is told
  through it.
- `serve: test levers set` (`levers`): crashcart.env holds a setting only tests give; remove it.

**notice**: a client or a person was refused.
- `ingest: refused` (`path`, `status`, `code`, `detail`, and `project` once the key named one): a batch refused. A
  400 is a batch the SDK then drops for good; a 429's first of a second is written, the rest of that second are not.
- `ingest: old format refused` (`answered`, at most one line a second): installed builds of an SDK from
  before `SendBatch` are sending to `/v1/batches`; each is answered 400 so the build drops the batch and stops. Expected
  for months after an app moved to `SendBatch`, and nothing to fix on the box.
- `api: refused` (`method`, `path`, `status`, `code`, `detail`, `token` once read, `project` when the request named
  one): an agent's or CI's call refused. A release step's missing part that was sent and refused is one of these
  lines; with none, it was never sent.

**info**: what was stored and decided.
- `ingest: stored` (`project`, `batch`, `lines`, `reports`, `duplicate_reports`, `unreadable`, `session`, `deploy`
  when the batch made one, `round_of` the deploy whose next round it began), `ingest: already stored`, `symbols: stored`, `releases: registered`.
- `worker: symbolicated` (`report`, `outcome`, `named`, `unnamed`, `unreadable`, `no_symbol_file`, and
  `unreadable_files`, each a kind and debug id of an uploaded file that could not be parsed), `worker: not read`
  (`reason`), `worker: deleted meanwhile`.
- `verify: found` (a look opened findings before its verdict), `verdict` (`deploy`, `round`, `installs`, `verdict`, `before_sessions`,
  `after_sessions`, `regressions`, `unsymbolicated`, `findings`), `verify: pass` (`looked`), `ongoing` (`project`,
  `finding`, `group`: one per finding the daily pass opened), `sweep` (`reports`, `lines`, `batches`, `minutes`,
  `days` deleted; once a day).
- `told` (`finding`, `project`, `reason`), `told together` (`findings`: those left untold before, told in one
  message that counts them), `untold` (the same, of a reason no chat was told of as Telegram is off, or
  as no chat took the message before those it still waited for were taken out of the settings),
  `telegram: on`, `telegram: sent` delivered, `telegram: passed` (a
  notification deleted unsent, its reason having passed), `telegram: dropped` (one deleted unsent as Telegram is off),
  `telegram: dropped for chats taken out` (`count`, `chats`: those deleted unsent as TELEGRAM_CHAT_IDS no longer names
  their chats; a reason no chat took and that waits for no chat still set is then `untold`, and told together to the
  chats now set).
- `tool` (`tool`, `token`, `duration_ms`, `outcome`: ok or the error code): every tool call of an agent.
- `binary: declared` (`project`, `binary`, `reason`), `binary: undeclared`: serve saw `crashcart-admin binary`
  change the declarations (within a second; one made while serve is stopped has systemd-run's line alone).
- `serve: listening`, `serve: caught up`, `serve: interrupted uploads deleted`.

An admin command leaves no line of crashcart's: `journalctl -g 'Started \[systemd-run\] /opt/crashcart/bin/crashcart '`
names each run, outside `-u crashcart`, for as long as the journal is kept.

`/health` answers `ok, N reports waiting` (and `, M failed` when reads failed): near 0 is healthy.
`crashcart attention` says so once reports wait over 10 minutes.

## Diagnosis: the database

`sqlite3 -readonly /var/lib/crashcart/crashcart.db`. A time is unix microseconds
(`datetime(col/1000000,'unixepoch')`), a count's `minute` is minutes (`datetime(minute*60,'unixepoch')`),
`tool_days.day` is days. A `?` is the project's id (query 1). Every query below is run against a database a test
makes through the server's entry points (AcceptanceTests' `theRunbooksQueriesRunOnADatabaseTheServerMade`), so each
names tables and columns as they are; *unchecked on the box*.

1. A project shows nothing, and the ids:

```sql
SELECT p.id, p.slug, datetime(max(b.received_at)/1000000,'unixepoch') AS last_batch
FROM projects p LEFT JOIN batches b ON b.project_id = p.id GROUP BY p.id;
```

2. Keys and tokens:

```sql
SELECT p.slug, k.key, datetime(k.created_at/1000000,'unixepoch') FROM ingest_keys k
JOIN projects p ON p.id = k.project_id ORDER BY k.created_at;
SELECT name, scope, datetime(created_at/1000000,'unixepoch') FROM api_tokens;
```

3. What was counted, by release:

```sql
SELECT r.version, r.build, sum(s.sessions), sum(s.crashed), datetime(min(s.minute)*60,'unixepoch'),
  datetime(max(s.minute)*60,'unixepoch')
FROM session_minutes s JOIN releases r ON r.id = s.release_id WHERE s.project_id = ? GROUP BY r.id;
```

4. Why a release is no deploy yet (it needs three production installs), or has no later round (server/SPEC.md section
   6.4 says the installs one begins at, from those of the last verdict):

```sql
SELECT r.version, r.build, r.installs,
  json_extract(d.verification,'$.decided.evidence.round.installs') AS installs_at_the_last_verdict
FROM releases r LEFT JOIN deploys d ON d.release_id = r.id;
```

5. Why a deploy got its verdict, or when its next look is, and its commit range (`verification` holds
   `decided.verdict` and `decided.evidence`: round, before, after, regressions, sessionsToDecide, unsymbolicated, and
   `earlier_verdicts` those of the rounds before); the
   journal's `verdict` line says the same:

```sql
SELECT d.id, r.version, r.build, datetime(d.at/1000000,'unixepoch'), d.previous_id, d.range,
  datetime(json_extract(d.verification,'$.watching.nextLookAt')/1000000,'unixepoch') AS next_look,
  datetime(d.round_from/1000000,'unixepoch') AS round_from, d.verification, d.earlier_verdicts
FROM deploys d JOIN releases r ON r.id = d.release_id WHERE r.project_id = ? ORDER BY d.id;
```

6. What CI registered:

```sql
SELECT version, build, datetime(registered_at/1000000,'unixepoch'), json_array_length(commits),
  json_extract(commits,'$[0]') AS newest, debug_ids
FROM releases WHERE project_id = ?;
```

7. Who moved a finding, with which words (`author` is a token's name, or `crashcart`):

```sql
SELECT id, project_id, subject, state, escalation, datetime(opened_at/1000000,'unixepoch') FROM findings;
SELECT finding_id, datetime(at/1000000,'unixepoch'), author, entry FROM finding_log ORDER BY id;
```

8. Whether a person was told (an `untold` entry of query 7's log says that no chat took it, as Telegram was off or the
   chats it waited for were taken out of the settings, and a `told` one after it that the message counting such findings
   told it; `sent_at` is set for a chat's refusal too; `telegram: sent` says which):

```sql
SELECT finding_id, reason, chat, datetime(due_at/1000000,'unixepoch'), datetime(sent_at/1000000,'unixepoch')
FROM notifications;
SELECT chat, datetime(last_delivered_at/1000000,'unixepoch'), datetime(last_refused_at/1000000,'unixepoch')
FROM chats;
```

9. Reports waiting or failed:

```sql
SELECT id, project_id, kind, datetime(received_at/1000000,'unixepoch'), datetime(next_try_at/1000000,'unixepoch'),
  substr(symbolication,1,120)
FROM reports WHERE symbolication = '{"waiting":{}}' OR next_try_at IS NOT NULL;
```

10. Unsymbolicated errors with the files they lacked, the binaries declared symbol-less, and reports not read:

```sql
SELECT p.slug, b.name, b.reason, datetime(b.declared_at/1000000,'unixepoch')
FROM symbolless_binaries b JOIN projects p ON p.id = b.project_id;
SELECT r.version, r.build, datetime(u.minute*60,'unixepoch'), u.count, u.missing
FROM unsymbolicated_minutes u JOIN releases r ON r.id = u.release_id;
SELECT id, kind, substr(symbolication,1,100) FROM reports
WHERE json_type(symbolication,'$.raw') IS NOT NULL OR json_type(symbolication,'$.failed') IS NOT NULL;
```

11. What was uploaded (its size: `ls -l /var/lib/crashcart/blobs/<blob_key>`):

```sql
SELECT kind, debug_id, datetime(uploaded_at/1000000,'unixepoch'), blob_key FROM symbol_files WHERE project_id = ?;
```

12. Events counted against bodies kept:

```sql
SELECT g.id, substr(g.title,1,50), r.version, gr.events,
  (SELECT count(*) FROM reports e
   WHERE e.group_id = gr.group_id AND e.release_id = gr.release_id AND e.blob_key IS NOT NULL)
FROM group_releases gr JOIN groups g ON g.id = gr.group_id JOIN releases r ON r.id = gr.release_id
WHERE g.project_id = ?;
```

13. Tool calls (also `crashcart-admin tool-calls`):

```sql
SELECT date(day*86400,'unixepoch'), tool, token, calls FROM tool_days ORDER BY day, tool;
```

14. Reports by kind and outcome:

```sql
SELECT kind, json_extract(symbolication,'$.done._0.outcome'), count(*), sum(blob_key IS NOT NULL),
  sum(group_id IS NOT NULL)
FROM reports GROUP BY 1, 2;
```

15. Size:

```sql
SELECT (SELECT count(*) FROM batches), (SELECT count(*) FROM reports), (SELECT count(*) FROM lines),
  (SELECT page_count*page_size FROM pragma_page_count, pragma_page_size);
```

Not answerable from the box: why a recurring group opened no ongoing finding (the `ongoing` line is written only for
one that opened; the rule's thresholds are server/SPEC.md section 6.5, and query 12 with `group_installs` gives its
counts).

## Agents' schedule

None runs: no machine starts an agent on crashcart's findings by itself, so a finding is read when a person asks an
agent to, and one nobody took is told on Telegram, where it is set, 25 hours after it opened (`waiting`).
