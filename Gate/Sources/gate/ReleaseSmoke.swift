import Foundation
import OneGate
import ReleaseCheck

/// Runs bin/crashcart-linux-amd64, the binary the box will run (scripts/release-build.sh makes it), before it is copied
/// there, on Debian 13, the box's release. It refuses a binary that loads a library of a package outside the run section
/// of debian/packages.txt (what the box installs, RUNBOOK.md Install step 1), needs a glibc symbol newer than Debian
/// 13's, or says another version than scripts/release-version.sh; then makes its database with `init` on an empty directory and starts it there as the
/// unit does (umask 027, the settings of crashcart.env), creates a project, sends RUNBOOK.md's deploy-check batch and
/// one to /v1/batches, reads /health, asks the attention tool, and stops it with SIGTERM. Telegram's API is an address
/// where nothing listens: the run tells no one, and its one getMe that gets no answer is the journal's one error line
/// let stand. serve starts without Telegram's settings too, but that getMe is the one request this binary sends in the
/// run (curl sends the others): without it the release build's HTTP client would run nowhere before the box, and nothing
/// would show that this binary serves when Telegram does not answer. With `inDebian` the binary runs alone in a bare
/// debian:trixie container holding only the run section's packages, as an account without rights; that needs Docker and
/// Debian's mirror.
func releaseSmoke(inDebian: Bool) throws {
  let binary = URL(fileURLWithPath: "bin/crashcart-linux-amd64").path
  let version = try answer(["scripts/release-version.sh"])
  let release = try String(contentsOfFile: "/etc/os-release", encoding: .utf8)
  guard release.contains("VERSION_ID=\"13\"\n"), release.contains("\nID=debian\n") else {
    throw Refused("release-smoke runs on Debian 13, the box's release, whose packages it reads")
  }
  let packages = try answer(["debian/section.sh", "run"]).split(whereSeparator: \.isWhitespace)
    .map(String.init)
  try checkLibraries(of: binary, packages: packages)

  try inFolder { folder in
    let journal = Journal(path: "\(folder)/journal")
    let box =
      inDebian ? try Box(container: binary, packages: packages) : Box(here: binary, data: folder)
    defer { box.remove() }
    try smoke(box, version: version, journal: journal, errors: "\(folder)/stderr")
  }
  say(
    .passed(
      "release-smoke: \(binary) (\(version)) made its database with init, started"
        + (inDebian ? " in bare debian:trixie" : "")
        + ", stored a batch, answered /health and the attention tool, and stopped clean"))
}

private func checkLibraries(of binary: String, packages: [String]) throws {
  for library in try libraries(inLdd: answer(["env", "-i", "ldd", binary])) {
    let real = URL(fileURLWithPath: library).resolvingSymlinksInPath().path
    let holder = try answer(["dpkg", "-S", real]).prefix { $0 != ":" }
    guard packages.contains(String(holder)) else {
      throw Refused(
        "\(binary) loads \(library) of the package \(holder), which the run section of debian/packages.txt does not "
          + "name: build with gate linux (--static-swift-stdlib), or add \(holder) there")
    }
  }
  try refuseNewerGlibc(inObjdump: answer(["objdump", "-T", binary]))
  let runpath =
    try answer(["readelf", "-d", binary]).firstMatch(of: /\(RUNPATH\).*\[(.*)\]/)?.1 ?? ""
  guard !runpath.contains("/home/"), !runpath.contains("/Users/") else {
    throw Refused(
      "\(binary) looks for libraries in a home directory (\(runpath)): build with gate linux")
  }
}

/// Where the binary runs: this machine, or a container.
private struct Box {
  /// The binary's path and its data folder's, as a shell in the box names them.
  let program: String
  let data: String
  let listen: String
  private let shell: [String]
  private let container: String?

  init(here binary: String, data: String) {
    program = binary
    self.data = data
    listen = "127.0.0.1:0"
    shell = ["sh", "-c"]
    container = nil
  }

  init(container binary: String, packages: [String]) throws {
    let name = "crashcart-release-smoke-\(getpid())"
    program = "/crashcart"
    data = "/data"
    listen = "0.0.0.0:9003"
    shell = ["docker", "exec", "-u", "65534:65534", name, "sh", "-c"]
    container = name
    _ = try answer([
      "docker", "run", "-d", "--rm", "--name", name, "-p", "127.0.0.1::9003", "-v",
      "\(binary):/crashcart:ro", "debian:trixie", "sleep", "600",
    ])
    do {
      let made = try attempt([
        "docker", "exec", name, "sh", "-c",
        "apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "
          + packages.joined(separator: " ") + " && mkdir /data && chown 65534:65534 /data",
      ])
      guard made.end == .exited(0) else {
        throw Refused("the run section's packages did not install in debian:trixie:\n\(made.text)")
      }
    } catch {
      remove()
      throw error
    }
  }

  func remove() {
    guard let container else { return }
    do {
      _ = try answer(["docker", "rm", "-f", container])
    } catch {
      say(.failed("release-smoke: the container \(container) is left: \(error)"))
    }
  }

  /// `script` as the command a shell in the box runs.
  func words(_ script: String) -> [String] { shell + [script] }

  /// The port of this machine the server answers at, whose journal says it listens at `port`.
  func port(_ port: Int) throws -> Int {
    guard let container else { return port }
    let mapping = try answer(["docker", "port", container, "9003"])
    guard let mapped = mapping.split(separator: ":").last.flatMap({ Int($0) }) else {
      throw Refused("docker port says \(mapping)")
    }
    return mapped
  }
}

/// The file the server's standard output goes to.
private struct Journal {
  let path: String

  var text: String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

  /// The first line `isWanted` takes, waited for up to `seconds`, or nil. A container's output comes through docker,
  /// some time after the server wrote it.
  func line(upTo seconds: Double, where isWanted: (JournalLine) -> Bool) throws -> JournalLine? {
    let limit = ContinuousClock.now + .seconds(seconds)
    while true {
      if let line = try journalLines(text).first(where: isWanted) { return line }
      if ContinuousClock.now > limit { return nil }
      try refuseIfInterrupted()
      usleep(100_000)
    }
  }
}

private func smoke(_ box: Box, version: String, journal: Journal, errors: String) throws {
  let settings =
    "DATABASE_PATH=\(box.data)/crashcart.db PUBLIC_URL=https://crashcart.example LISTEN_ADDR=\(box.listen) "
    + "TELEGRAM_BOT_TOKEN=1:release-smoke TELEGRAM_CHAT_IDS=1 TELEGRAM_API_URL=http://127.0.0.1:9"
  let said = try answer(box.words("\(box.program) version"))
  guard said == "crashcart \(version)" else {
    throw Refused("`crashcart version` says '\(said)', not 'crashcart \(version)'")
  }
  let made = try attempt(box.words("\(settings) \(box.program) init"))
  guard made.end == .exited(0) else {
    throw Refused("init did not make the database: \(made.text)")
  }

  let server = try Running(
    box.words("umask 027; echo $$ >\(box.data)/pid; \(settings) exec \(box.program) serve"),
    output: journal.path, errors: errors)
  // by the pid serve's shell wrote: in a container the program run here is docker exec, which passes no signal on
  let kill = { (signal: String) in
    _ = try attempt(box.words("kill -\(signal) $(cat \(box.data)/pid)"))
  }
  do {
    try askEverything(box, settings: settings, version: version, journal: journal, errors: errors)
  } catch {
    // the server, given up unwaited as this throws, is waited for
    try kill("KILL")
    throw error
  }
  try kill("TERM")
  switch try server.wait(upTo: 10) {
  case .ended(let end):
    guard end == .exited(0) else {
      throw Refused("serve ended with \(end) after SIGTERM, not 0: \(tail(errors))")
    }
  case .running:
    try kill("KILL")
    throw Refused("serve did not end within 10 s of SIGTERM")
  }
  try refuseErrors(inJournal: journal.text)
}

/// The last lines of the file at `path`.
private func tail(_ path: String) -> String {
  ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
    .split(separator: "\n").suffix(5).joined(separator: "\n")
}

private func askEverything(
  _ box: Box, settings: String, version: String, journal: Journal, errors: String
) throws {
  // serve waits about 10 s for the answer to its getMe, which no one gives here, before it listens
  guard let listening = try journal.line(upTo: 20, where: { $0.msg == "serve: listening" }),
    let port = listening.port
  else {
    throw Refused("serve did not listen within 20 s: \(tail(errors))\n\(tail(journal.path))")
  }
  guard listening.version == version else {
    throw Refused("serve: listening says version \(listening.version ?? "none"), not \(version)")
  }
  let url = "http://127.0.0.1:\(try box.port(port))"
  let mode = try answer(box.words("stat -c %a \(box.data)/crashcart.db"))
  guard mode == "640" else { throw Refused("the database is mode \(mode), not 640") }

  let created = try answer(box.words("\(settings) \(box.program) project create android"))
  guard let key = created.firstMatch(of: /created android, ingest key (\S+)/)?.1 else {
    throw Refused("project create printed no ingest key")
  }
  let batch = deployCheckBatch(version: version)
  try expect(
    200, "the deploy-check batch", of: url + "/v1/SendBatch", key: String(key), body: batch)
  try expect(
    400, "a batch sent as an SDK before SendBatch sends it", of: url + "/v1/batches", key: nil,
    body: "{}")
  let health = try answer(["curl", "-fsS", "\(url)/health"])
  guard health.hasPrefix("ok,") else { throw Refused("/health says '\(health)'") }
  let token = try answer(box.words("\(settings) \(box.program) token create release-smoke"))
  guard let secret = token.firstMatch(of: /token release-smoke \(agent\): (\S+)/)?.1 else {
    throw Refused("token create printed no token")
  }
  try expect(
    200, "the attention tool", of: url + "/api/v1/attention", key: String(secret), body: nil)
  let stored = try journal.line(upTo: 5) { $0.msg == "ingest: stored" && $0.reports == 1 }
  guard stored != nil else {
    throw Refused("the journal has no ingest: stored line with the batch's report")
  }
}

/// RUNBOOK.md's deploy check: an Android launch whose environment keeps it out of every count, and one exit record.
private func deployCheckBatch(version: String) -> String {
  """
  {"batchID":"\(UUID().uuidString.lowercased())","launch":{"installID":"dec0de00-0000-4000-8000-000000000001",\
  "version":"deploy-check","build":"\(version)","environment":"deploy-check","osVersion":"0","deviceModel":"curl",\
  "platform":{"android":{}}},"launchStart":false,"logs":[],\
  "reports":[{"androidExit":{"reason":10,"status":0,"importance":100,"pssKB":0,"rssKB":0,\
  "at":\(Int64(Date().timeIntervalSince1970 * 1000)),"processName":"deploy-check","pid":1}}]}
  """
}

/// Asks `url`, POSTing `body` when there is one, and refuses any status but `status`.
private func expect(_ status: Int, _ what: String, of url: String, key: String?, body: String?)
  throws
{
  var words = ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", url]
  if let key { words += ["-H", "Authorization: Bearer \(key)"] }
  if let body { words += ["-H", "Content-Type: application/json", "-d", body] }
  let got = try attempt(words).text
  guard got == String(status) else { throw Refused("\(what) was answered \(got), not \(status)") }
}
