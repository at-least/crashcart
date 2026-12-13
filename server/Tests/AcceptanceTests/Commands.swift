import CrashcartHarness
import Foundation

/// The repository's checkout: the e2e app's sources, its release step, and the commits it registers.
let checkout = URL(filePath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()

/// Runs `arguments` in `folder` and answers its output, throwing with it when the command fails.
@discardableResult
func command(
  _ arguments: [String], in folder: URL = checkout, environment: [String: String] = [:]
) throws
  -> String
{
  let ran = try outcome(arguments, in: folder, environment: environment)
  guard ran.end == .exited(0) else {
    throw HarnessError(
      description: "\(arguments.joined(separator: " ")): \(ran.end)\n\(ran.text)")
  }
  return ran.text
}

/// Runs `arguments` in `folder` and answers how it ended and its output, its standard error with it.
func outcome(
  _ arguments: [String], in folder: URL = checkout, environment: [String: String] = [:]
) throws -> (end: ChildEnd, text: String) {
  try run(
    "/usr/bin/env", arguments,
    environment: ProcessInfo.processInfo.environment.merging(environment) { $1 }.map {
      "\($0.key)=\($0.value)"
    }, in: folder)
}
