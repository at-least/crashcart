/// A release is a deploy once this many production installs have sent a batch of it: one on the developer's own
/// device and one other is none yet. How many will run it later is a later round's to judge (`Round`).
public let liveInstalls = 3

/// A release's distinct installs are counted exactly to here, past which no round of its deploy begins.
public let maxCountedInstalls = 10_000

/// A decided deploy begins another round once its release has this many times the installs of its last verdict: nine
/// of ten are then installs that verdict did not know.
public let roundGrowth = 10
/// And at least this many: installs fewer than the `minSessions` a rate needs would be long in bringing them.
public let roundMinInstalls = minSessions

/// A round decides this long after it began at the latest: an app reaches its users over days of review and staged
/// rollout. A later round's window before is as long.
public let adoptionDeadline: Int64 = 14 * 86_400_000_000

/// Batches (`POST /v1/SendBatch`) a project may send in one second.
public let batchesPerProjectPerSecond = 200

public enum ReportKind: String, Sendable, Codable, CaseIterable {
  case androidExit, metricKitDiagnostic
}

/// What a symbol file is, told by the id inside it.
public enum SymbolFileKind: String, Sendable, Codable, CaseIterable {
  /// R8's mapping.txt, by its `# pg_map_id`.
  case r8Mapping
  /// A dSYM's DWARF file, by LC_UUID.
  case machO
  /// An unstripped ELF library, by its GNU build id.
  case elf

  /// The kind as prose says it, with its article.
  public var words: String {
    switch self {
    case .r8Mapping: "an R8 mapping"
    case .machO: "a dSYM's DWARF file"
    case .elf: "an unstripped ELF library"
    }
  }
}

/// A debug id of the app's own that a release named, with the kind of file that answers it.
public struct DebugID: Hashable, Sendable, Codable, Comparable {
  public var kind: SymbolFileKind
  public var id: String

  public init(kind: SymbolFileKind, id: String) {
    self.kind = kind
    self.id = id
  }

  public static func < (a: DebugID, b: DebugID) -> Bool {
    (a.kind.rawValue, a.id) < (b.kind.rawValue, b.id)
  }
}

/// A debug id a release named, with the file name of the binary a report's frame said it is of: nil for an R8
/// mapping's and for an id only a launch named.
public struct NamedDebugID: Hashable, Sendable, Codable, Comparable {
  public var kind: SymbolFileKind
  public var id: String
  public var binary: String?

  public init(_ debugID: DebugID, binary: String?) {
    kind = debugID.kind
    id = debugID.id
    self.binary = binary
  }

  public var debugID: DebugID { DebugID(kind: kind, id: id) }

  public static func < (a: NamedDebugID, b: NamedDebugID) -> Bool {
    (a.debugID, a.binary ?? "") < (b.debugID, b.binary ?? "")
  }
}

/// A binary's file name, as a declaration of a symbol-less binary and a setup gap say it: the last part of the
/// path a frame names it by, past the `!` of a library Android maps from inside the APK (`base.apk!libshop.so`).
public func binaryName(_ path: String) -> String {
  path.split(whereSeparator: { $0 == "/" || $0 == "!" }).last.map(String.init) ?? path
}

/// A binary of a project declared to have no symbol file and never get one (a vendor's library): its frames are
/// read as a platform's are.
public struct SymbollessBinary: Equatable, Sendable {
  public var name: String
  public var reason: String
  public var declaredAt: Timestamp

  public init(name: String, reason: String, declaredAt: Timestamp) {
    self.name = name
    self.reason = reason
    self.declaredAt = declaredAt
  }
}

/// The longest file name a declaration takes: a file system's limit.
public let maxBinaryNameBytes = 255

/// Whether `name` is a binary's file name a declaration takes and a gap's step writes into its command: ASCII
/// letters, digits, `.`, `_`, `+` and `-` alone, so a name a client crafted writes no word of the step.
public func isBinaryName(_ name: String) -> Bool {
  !name.isEmpty && name.utf8.count <= maxBinaryNameBytes && name != "." && name != ".."
    && name.utf8.allSatisfy { byte in
      (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
        || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
        || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || "._+-".utf8.contains(byte)
    }
}

/// A deploy's commits: those newer than the previous deploy's commit, or why they are unknown.
public enum CommitRange: Equatable, Sendable, Codable {
  case known(commits: [CommitSHA])
  case unknown(reason: UnknownRange)
}

public enum UnknownRange: String, Sendable, Codable, CaseIterable {
  /// A project's first deploy: there is no earlier one to start from.
  case baseline
  /// This release or the previous deploy's was never registered.
  case notRegistered
  /// The previous deploy's commit is not among the registered ones (a shallow checkout).
  case previousCommitMissing
}

/// One window of a deploy's verification: the first from the deploy, a later one from when the release's installs had
/// grown many times since the verdict before.
public struct Round: Equatable, Sendable, Codable {
  /// From 1.
  public var number: Int
  public var from: Timestamp
  /// The release's distinct production installs at the look that said this, counted to `maxCountedInstalls`.
  public var installs: Int

  public init(number: Int, from: Timestamp, installs: Int) {
    self.number = number
    self.from = from
    self.installs = installs
  }
}

/// The verdict a round of a deploy ended in, kept once a later round began.
public struct EarlierVerdict: Equatable, Sendable, Codable {
  public var verdict: Verdict
  public var evidence: Evidence

  public init(verdict: Verdict, evidence: Evidence) {
    self.verdict = verdict
    self.evidence = evidence
  }
}

/// A deploy's newest round: watched until it decides, then its verdict on what the window held.
public enum Verification: Equatable, Sendable, Codable {
  case watching(nextLookAt: Timestamp)
  case decided(verdict: Verdict, evidence: Evidence)
}

/// What a verdict compared: the counts of both windows and what rose. Its sentences are rendered when read.
public struct Evidence: Equatable, Sendable, Codable {
  /// The round it is of, with the installs the release had at the look.
  public var round: Round
  /// The look that decided: the window after runs from the round's beginning to it.
  public var lookedAt: Timestamp
  /// The project's other releases in the window before the round.
  public var before: Exposure
  /// The deployed release in the window after it.
  public var after: Exposure
  /// The sessions a doubled crash rate would show 5 crashes in.
  public var sessionsToDecide: Int
  public var regressions: [Regression]
  /// The deployed release's errors since the verdict of the round before (of a first round, in the window after) that
  /// made no group.
  public var unsymbolicated: Unsymbolicated

  public init(
    round: Round, lookedAt: Timestamp, before: Exposure, after: Exposure, sessionsToDecide: Int,
    regressions: [Regression], unsymbolicated: Unsymbolicated
  ) {
    self.round = round
    self.lookedAt = lookedAt
    self.before = before
    self.after = after
    self.sessionsToDecide = sessionsToDecide
    self.regressions = regressions
    self.unsymbolicated = unsymbolicated
  }
}

/// A release's unsymbolicated errors in a window: each is a crash or a hang whose own frames a symbol file of the
/// release would name, read while that file was missing or unreadable, so it made no group: a window that holds one
/// shows neither that the release is clean nor that a fix worked.
public struct Unsymbolicated: Equatable, Sendable, Codable {
  public var errors: Int
  /// The symbol files they lacked when they were read, sorted.
  public var missing: [DebugID]

  public init(errors: Int, missing: [DebugID]) {
    self.errors = errors
    self.missing = missing
  }

  public static let none = Unsymbolicated(errors: 0, missing: [])
}

/// Sessions and the crashed among them.
public struct Exposure: Equatable, Sendable, Codable {
  public var sessions: Int
  public var crashed: Int

  public init(sessions: Int, crashed: Int) {
    self.sessions = sessions
    self.crashed = crashed
  }
}

/// What a rule found: the subject a finding opens on, and the counts it compared.
public struct Regression: Equatable, Sendable, Codable {
  public var subject: FindingSubject
  /// The group's events, or the crashed sessions, in the window before.
  public var before: Int
  /// The same in the window after; of a new or returned error, since the verdict of the round before.
  public var after: Int
  /// What the window before predicts for the window after, scaled by sessions, or, with `returnOf`, what the rate before
  /// that finding's regression does; 0 for a new or returned error.
  public var expected: Double
  /// The finding of the same rate whose fix an earlier round of the deploy verified, and which is back.
  public var returnOf: FindingID?

  public init(
    subject: FindingSubject, before: Int, after: Int, expected: Double, returnOf: FindingID? = nil
  ) {
    self.subject = subject
    self.before = before
    self.after = after
    self.expected = expected
    self.returnOf = returnOf
  }
}

/// Distinct installs are an exact set of up to this many per group and hour, said as "at least" past it: no threshold
/// needs more.
public let installsPerHour = 10
