/// Where a report is in the symbolication queue.
public enum Symbolication: Equatable, Sendable, Codable {
  case waiting
  /// The worker read the report; each frame says what its symbol file named.
  case done(Resolved)
  /// The worker could not read the report at all.
  case raw(Unresolved)
  /// A file the report needs could not be read: the queue skips it until `nextTryAt`.
  case failed(FailedRead)
}

public struct FailedRead: Equatable, Sendable, Codable {
  public var file: ReportFile
  /// The reads that failed so far, this one counted.
  public var attempts: Int
  public var nextTryAt: Timestamp

  /// The failure after `attempts` earlier ones at `now`: the wait doubles from a minute up to a day, so a file a person
  /// fixes is read within a day and a lasting failure costs a read a day.
  public init(file: ReportFile, earlierAttempts attempts: Int, now: Timestamp) {
    self.file = file
    self.attempts = attempts + 1
    let minute: Int64 = 60_000_000
    let day = 1_440 * minute
    let wait = attempts >= 11 ? day : min(day, minute << Int64(attempts))
    nextTryAt = now.adding(wait)
  }
}

public enum Unresolved: String, Error, Equatable, Sendable, Codable, CaseIterable {
  /// The body is not the JSON of a MetricKit payload, or nests its frames past what JSONDecoder reads.
  case notAMetricKitPayload
  /// The body is not an android_exit item this build reads.
  case notAnExitRecord
  /// The body is not a logged error this build reads.
  case notALoggedError
  /// The body's file is gone: nothing can read the report again.
  case bodyMissing
  /// Reading the body, or naming its frames with its symbol files, took more work than a report of its size needs.
  case tooMuchWork
}

/// A file a report's reading needs.
public enum ReportFile: Equatable, Sendable, Codable {
  case body
  case symbolFile(DebugID)
}

/// The most frames read or symbolicated of one exception: the JVM's MaxJavaStackTraceDepth, so what a report holds grows
/// with its bytes and no faster.
public let maxFramesPerException = 1_024

/// Why a native crash's exit record gave no frames.
public enum UnreadTrace: String, Equatable, Sendable, Codable, CaseIterable {
  /// The record holds no trace: Android's buffer of tombstones was overwritten.
  case noTombstone
  /// The trace is not a tombstone's protobuf, or holds a group, which no tombstone has.
  case notATombstone
  /// The tombstone names no signal, or no thread with its tid.
  case noCrashingThread
}

/// What a report says happened, read from the platform's own words.
public enum Outcome: String, Equatable, Sendable, Codable, CaseIterable {
  case crash, hang
  /// Killed for memory or resources while the user could see it: a crashed session, and no error.
  case visibleKill
  /// A death that failed nobody: the app left, the user stopped it, Android reclaimed a process nobody saw; or a
  /// diagnostic that is no crash.
  case other
  /// An error the app logged at or above its launch's threshold: an error, grouped by where it was logged, that ends
  /// no session.
  case loggedError
}

extension Outcome {
  /// A crash, a hang or a kill the user saw ends its session crashed.
  public var crashesItsSession: Bool {
    switch self {
    case .crash, .hang, .visibleKill: true
    case .other, .loggedError: false
    }
  }

  /// A crash, a hang or a logged error is an error: it joins a group.
  public var isError: Bool {
    switch self {
    case .crash, .hang, .loggedError: true
    case .visibleKill, .other: false
    }
  }
}

public struct Resolved: Equatable, Sendable, Codable {
  public var outcome: Outcome
  /// Why an exit record's trace gave no frames, when it did not: the tombstone's decoding error.
  public var unreadTrace: UnreadTrace?
  /// An error's exception, then each cause, nearest first; one for an ANR, a tombstone or a diagnostic; none for a
  /// report that is no error.
  public var exceptions: [Thrown]

  public init(outcome: Outcome, unreadTrace: UnreadTrace?, exceptions: [Thrown]) {
    self.outcome = outcome
    self.unreadTrace = unreadTrace
    self.exceptions = exceptions
  }
}

public struct Thrown: Equatable, Sendable, Codable {
  /// A Java class ("java.lang.IllegalStateException"), "ANR", a signal ("SIGSEGV"), a Mach exception
  /// ("EXC_BAD_ACCESS"), or an exit reason's name when the report holds no stack.
  public var type: String
  /// What the client or the platform wrote beside it.
  public var message: String?
  /// Innermost first.
  public var frames: [Frame]

  public init(type: String, message: String?, frames: [Frame]) {
    self.type = type
    self.message = message
    self.frames = frames
  }
}

/// A frame as its platform names it, after its symbol file: an inlined call is a frame of its own.
public enum Frame: Equatable, Sendable, Codable {
  case java(JavaFrame)
  case native(NativeFrame)
  /// Where Swift code of the app's logged an error: its names are the source's, and no symbol file is needed.
  case source(SourceFrame)

  public var naming: Naming {
    switch self {
    case .java(let java): java.naming
    case .native(let native): native.naming
    case .source: .asSent
    }
  }
}

/// `#fileID`, `#function` and `#line` where the app's Swift code called `Vigil.log`.
public struct SourceFrame: Equatable, Sendable, Codable {
  /// The module and the file: `Shop/Checkout.swift`.
  public var fileID: String
  /// The function as Swift names it, without its type: `pay(for:)`.
  public var function: String
  public var line: Int

  public init(fileID: String, function: String, line: Int) {
    self.fileID = fileID
    self.function = function
    self.line = line
  }
}

public struct JavaFrame: Equatable, Sendable, Codable {
  public var className: String
  public var method: String
  public var file: String?
  public var line: Int?
  public var naming: Naming

  public init(className: String, method: String, file: String?, line: Int?, naming: Naming) {
    self.className = className
    self.method = method
    self.file = file
    self.line = line
    self.naming = naming
  }
}

public struct NativeFrame: Equatable, Sendable, Codable {
  /// The binary's name (MetricKit's) or path (a tombstone's).
  public var binary: String
  /// From the binary's start, as its symbol file counts.
  public var offset: UInt64
  /// The symbol file's name, else the unwinder's.
  public var function: String?
  public var file: String?
  public var line: UInt32?
  public var naming: Naming

  public init(
    binary: String, offset: UInt64, function: String?, file: String?, line: UInt32?,
    naming: Naming
  ) {
    self.binary = binary
    self.offset = offset
    self.function = function
    self.file = file
    self.line = line
    self.naming = naming
  }
}

/// What the frame's symbol file did for it.
public enum Naming: Equatable, Sendable, Codable {
  /// The frame needs no symbol file: its names are the source's.
  case asSent
  case named(by: DebugID)
  /// The symbol file was there and named nothing at the frame: a reader's gap, or the wrong file.
  case unnamed(DebugID)
  /// The symbol file was there and does not parse.
  case unreadable(DebugID)
  case noSymbolFile(DebugID)
}
/// What a report's launch said of where it ran: what grouping and the counts read beside the body.
public struct ReportLaunch: Equatable, Sendable, Codable {
  /// Only a production launch's reports count toward sessions, groups and rules.
  public var counts: Bool
  public var osVersion: String
  public var deviceModel: String
  /// iOS: the bundle's binaries, since a MetricKit frame names its binary but not whose it is.
  public var appBinaries: [String]
  /// The rate the install was sampled at; nil when it was not in the sample, so a crash it sends ends no session
  /// counted: crash_rate reads the sampled installs alone.
  public var sampledAt: SamplingRate?

  public init(
    counts: Bool, osVersion: String, deviceModel: String, appBinaries: [String],
    sampledAt: SamplingRate?
  ) {
    self.counts = counts
    self.osVersion = osVersion
    self.deviceModel = deviceModel
    self.appBinaries = appBinaries
    self.sampledAt = sampledAt
  }
}
