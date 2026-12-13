/// A part of the gate, the server's or an SDK's. Its checks (format, build, rules) come first in `work`, and one that
/// throws ends the whole gate; its test steps come after them and every one runs, so one run shows every failure.
public struct Part: Sendable {
  let name: String
  /// What its last line says was clean.
  let holds: String
  let work: @Sendable (TestSteps) throws -> Void

  public init(_ name: String, holds: String, work: @escaping @Sendable (TestSteps) throws -> Void) {
    self.name = name
    self.holds = holds
    self.work = work
  }
}

/// A line the gate says: what passed goes to standard output, what did not to standard error.
public enum Line: Equatable {
  case passed(String)
  case failed(String)
}

/// The test steps of a part: one that throws is noted, and the next ones run.
public final class TestSteps {
  private let part: String
  private let say: (Line) -> Void
  fileprivate private(set) var failed: [String] = []

  fileprivate init(of part: String, say: @escaping (Line) -> Void) {
    self.part = part
    self.say = say
  }

  public func step(_ name: String, _ work: () throws -> Void) {
    do {
      try work()
    } catch {
      exitIfInterrupted()
      say(.failed("\(part): \(name) failed: \(error)"))
      failed.append("\(part)/\(name)")
    }
  }
}

/// Runs each part, and answers this process's exit status: 0 when all of them passed. A part whose test steps failed
/// lets the next ones run; one that stopped at a check ends the gate. The last line said names every step that failed.
public func runGate(_ parts: [Part], say: @escaping (Line) -> Void) -> Int32 {
  var failed: [String] = []
  var ends: [String] = []
  for part in parts {
    let steps = TestSteps(of: part.name, say: say)
    do {
      try part.work(steps)
    } catch {
      exitIfInterrupted()
      say(.failed("\(part.name): \(error)"))
      failed += steps.failed
      ends.append("stopped at a check of \(part.name)")
      break
    }
    failed += steps.failed
    if steps.failed.isEmpty {
      say(.passed("\(part.name): \(part.holds) clean"))
    }
  }
  if !failed.isEmpty {
    ends.append("failed at \(failed.joined(separator: " "))")
  }
  guard ends.isEmpty else {
    say(.failed("gate: \(ends.joined(separator: "; "))"))
    return 1
  }
  say(.passed("gate: every part passed: \(parts.map(\.name).joined(separator: " "))"))
  return 0
}
