import Budget
public import Domain

/// An error the app logged, as the server keeps it: ingest writes this JSON as the report's body, from the batch's
/// `LoggedError`.
public struct LoggedError: Equatable, Sendable, Codable {
  /// The client's time of the line.
  public var atMilliseconds: Int64
  /// At or above the threshold its launch sent it at.
  public var severity: Severity
  public var message: String
  /// How many times its site logged at or above the threshold in the launch: shown, counted in nothing.
  public var count: Int
  public var site: Site

  public init(atMilliseconds: Int64, severity: Severity, message: String, count: Int, site: Site) {
    self.atMilliseconds = atMilliseconds
    self.severity = severity
    self.message = message
    self.count = count
    self.site = site
  }

  /// Where the app's code logged it.
  public enum Site: Equatable, Sendable, Codable {
    case swift(SourceFrame)
    /// The stack of the call, innermost first, as Java gives it.
    case jvm([JVMFrame])
  }

  /// A `StackTraceElement` as the SDK sent it.
  public struct JVMFrame: Equatable, Sendable, Codable {
    public var className: String
    public var method: String
    public var file: String?
    public var line: Int?

    public init(className: String, method: String, file: String?, line: Int?) {
      self.className = className
      self.method = method
      self.file = file
      self.line = line
    }
  }

  private enum CodingKeys: String, CodingKey {
    case atMilliseconds = "at_ms"
    case severity, message, count, site
  }
}

/// The most frames of a logged error's JVM site read: the SDK sends 8.
let maxSiteFrames = 8

/// A logged error as one exception of its severity, whose frames are its site.
func read(_ logged: LoggedError, budget: inout WorkBudget) throws(TooMuchWork) -> SentReport {
  try budget.step(logged.message.utf8.count)
  let frames: [SentFrame]
  switch logged.site {
  case .swift(let source):
    frames = [.source(source)]
  case .jvm(let stack):
    frames = stack.prefix(maxSiteFrames).map {
      .java(SentJavaFrame(className: $0.className, method: $0.method, file: $0.file, line: $0.line))
    }
  }
  return SentReport(
    outcome: .loggedError, unreadTrace: nil,
    exceptions: [
      SentException(type: logged.severity.rawValue, message: logged.message, frames: frames)
    ])
}
