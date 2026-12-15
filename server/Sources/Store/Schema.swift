import OneDB

/// `Symbolication.waiting` as `storedJSON` writes it, a literal in each statement: the queue's partial index serves no
/// query that binds the value.
let waitingLiteral: SQL = "'{\"waiting\":{}}'"

/// A failed read's attempts, as `storedJSON` writes `Symbolication.failed`.
let failedAttempts: SQL = "json_extract(symbolication, '$.failed._0.attempts')"

/// What `PRAGMA user_version` says of a database this code made.
public let schemaVersion = 1

/// The tables of server/SPEC.md section 4, version 1. A column holding a Codable value's JSON is declared JSONTEXT: TEXT
/// affinity, told apart from client text by its declared type.
let schema: [SQL] = [
  """
  CREATE TABLE "projects" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "slug" TEXT NOT NULL UNIQUE
  )
  """,
  """
  CREATE TABLE "ingest_keys" (
    "key" TEXT PRIMARY KEY NOT NULL,
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "created_at" INTEGER NOT NULL
  )
  """,
  """
  CREATE TABLE "api_tokens" (
    "name" TEXT PRIMARY KEY NOT NULL,
    "hash" BLOB NOT NULL UNIQUE,
    "scope" TEXT NOT NULL,
    "created_at" INTEGER NOT NULL
  )
  """,
  """
  CREATE TABLE "releases" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "version" TEXT NOT NULL,
    "build" TEXT NOT NULL,
    "registered_at" INTEGER,
    "commits" JSONTEXT,
    "debug_ids" JSONTEXT NOT NULL,
    "app_binaries" JSONTEXT,
    "installs" INTEGER NOT NULL,
    UNIQUE ("project_id", "version", "build")
  )
  """,
  """
  CREATE TABLE "release_installs" (
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "install" INTEGER NOT NULL,
    PRIMARY KEY ("release_id", "install")
  ) WITHOUT ROWID
  """,
  """
  CREATE TABLE "deploys" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "release_id" INTEGER NOT NULL UNIQUE REFERENCES "releases"("id") ON DELETE CASCADE,
    "at" INTEGER NOT NULL,
    "previous_id" INTEGER REFERENCES "deploys"("id") ON DELETE SET NULL,
    "range" JSONTEXT NOT NULL,
    "round_from" INTEGER NOT NULL,
    "verification" JSONTEXT NOT NULL,
    "earlier_verdicts" JSONTEXT NOT NULL
  )
  """,
  """
  CREATE TABLE "batches" (
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "batch_id" TEXT NOT NULL,
    "received_at" INTEGER NOT NULL,
    PRIMARY KEY ("project_id", "batch_id")
  )
  """,
  """
  CREATE TABLE "groups" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "fingerprint" TEXT NOT NULL,
    "title" TEXT NOT NULL,
    "first_release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    UNIQUE ("project_id", "fingerprint")
  )
  """,
  """
  CREATE TABLE "reports" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "install_id" TEXT NOT NULL,
    "received_at" INTEGER NOT NULL,
    "kind" TEXT NOT NULL,
    "dedupe_key" TEXT NOT NULL UNIQUE,
    "blob_key" TEXT,
    "symbolication" JSONTEXT NOT NULL,
    "next_try_at" INTEGER,
    "launch" JSONTEXT NOT NULL,
    "group_id" INTEGER REFERENCES "groups"("id") ON DELETE SET NULL
  )
  """,
  // the queue's partial index: SQLite uses it for a query that names the same literal
  """
  CREATE INDEX "reports_waiting" ON "reports"("id") WHERE symbolication = \(sql: waitingLiteral)
  """,
  // a failed read's next try is a column of its own, written with the symbolication by `setSymbolication`, so the
  // queue's query reads this index and parses no report's JSON
  """
  CREATE INDEX "reports_failed" ON "reports"("id") WHERE "next_try_at" IS NOT NULL
  """,
  // the worker counts a group's kept bodies an hour for each report it settles
  """
  CREATE INDEX "reports_by_group" ON "reports"("group_id", "received_at")
  """,
  """
  CREATE TABLE "session_minutes" (
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "minute" INTEGER NOT NULL,
    "sessions" INTEGER NOT NULL,
    "crashed" INTEGER NOT NULL,
    PRIMARY KEY ("project_id", "release_id", "minute")
  )
  """,
  """
  CREATE TABLE "error_minutes" (
    "group_id" INTEGER NOT NULL REFERENCES "groups"("id") ON DELETE CASCADE,
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "minute" INTEGER NOT NULL,
    "count" INTEGER NOT NULL,
    PRIMARY KEY ("group_id", "release_id", "minute")
  )
  """,
  """
  CREATE TABLE "unsymbolicated_minutes" (
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "minute" INTEGER NOT NULL,
    "missing" JSONTEXT NOT NULL,
    "count" INTEGER NOT NULL,
    PRIMARY KEY ("release_id", "minute", "missing")
  )
  """,
  """
  CREATE TABLE "group_releases" (
    "group_id" INTEGER NOT NULL REFERENCES "groups"("id") ON DELETE CASCADE,
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "events" INTEGER NOT NULL,
    PRIMARY KEY ("group_id", "release_id")
  )
  """,
  """
  CREATE TABLE "group_installs" (
    "group_id" INTEGER NOT NULL REFERENCES "groups"("id") ON DELETE CASCADE,
    "hour" INTEGER NOT NULL,
    "install_id" TEXT NOT NULL,
    PRIMARY KEY ("group_id", "hour", "install_id")
  )
  """,
  """
  CREATE TABLE "group_shares" (
    "group_id" INTEGER NOT NULL REFERENCES "groups"("id") ON DELETE CASCADE,
    "dimension" TEXT NOT NULL,
    "value" TEXT NOT NULL,
    "count" INTEGER NOT NULL,
    PRIMARY KEY ("group_id", "dimension", "value")
  )
  """,
  """
  CREATE TABLE "lines" (
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "release_id" INTEGER NOT NULL REFERENCES "releases"("id") ON DELETE CASCADE,
    "install_id" TEXT NOT NULL,
    "from" INTEGER NOT NULL,
    "to" INTEGER NOT NULL,
    "received_at" INTEGER NOT NULL,
    "blob_key" TEXT NOT NULL UNIQUE
  )
  """,
  """
  CREATE INDEX "lines_by_time" ON "lines"("project_id", "to")
  """,
  """
  CREATE TABLE "findings" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "subject" JSONTEXT NOT NULL,
    "state" JSONTEXT NOT NULL,
    "escalation" JSONTEXT,
    "opened_at" INTEGER NOT NULL,
    "evidence" JSONTEXT NOT NULL
  )
  """,
  """
  CREATE TABLE "finding_log" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "finding_id" INTEGER NOT NULL REFERENCES "findings"("id") ON DELETE CASCADE,
    "at" INTEGER NOT NULL,
    "author" TEXT NOT NULL,
    "entry" JSONTEXT NOT NULL
  )
  """,
  """
  CREATE TABLE "symbol_files" (
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "debug_id" TEXT NOT NULL,
    "kind" TEXT NOT NULL,
    "blob_key" TEXT NOT NULL,
    "uploaded_at" INTEGER NOT NULL,
    PRIMARY KEY ("project_id", "kind", "debug_id")
  )
  """,
  """
  CREATE TABLE "notifications" (
    "id" INTEGER PRIMARY KEY AUTOINCREMENT,
    "finding_id" INTEGER NOT NULL REFERENCES "findings"("id") ON DELETE CASCADE,
    "reason" TEXT NOT NULL,
    "chat" INTEGER NOT NULL,
    "due_at" INTEGER NOT NULL,
    "sent_at" INTEGER
  )
  """,
  """
  CREATE TABLE "chats" (
    "chat" INTEGER PRIMARY KEY,
    "last_delivered_at" INTEGER,
    "last_refused_at" INTEGER
  )
  """,
  """
  CREATE TABLE "tool_days" (
    "day" INTEGER NOT NULL,
    "tool" TEXT NOT NULL,
    "token" TEXT NOT NULL,
    "calls" INTEGER NOT NULL,
    PRIMARY KEY ("day", "tool", "token")
  )
  """,
  """
  CREATE TABLE "kept_installs" (
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "day" INTEGER NOT NULL,
    "install_id" TEXT NOT NULL,
    PRIMARY KEY ("project_id", "day", "install_id")
  )
  """,
  """
  CREATE TABLE "symbolless_binaries" (
    "project_id" INTEGER NOT NULL REFERENCES "projects"("id") ON DELETE CASCADE,
    "name" TEXT NOT NULL,
    "reason" TEXT NOT NULL,
    "declared_at" INTEGER NOT NULL,
    PRIMARY KEY ("project_id", "name")
  )
  """,
]
