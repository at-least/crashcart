import Foundation
import Testing

@testable import SwiftDemangle

/// A corpus outside the repository (compare/compare.sh), run when SWIFTDEMANGLE_CORPUS names its directory.
private let corpusDirectory = ProcessInfo.processInfo.environment["SWIFTDEMANGLE_CORPUS"].map {
  URL(filePath: $0)
}

private func lines(_ file: URL) throws -> [Substring] {
  let text = try String(contentsOf: file, encoding: .utf8)
  let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
  return Array(text.hasSuffix("\n") ? lines.dropLast() : lines[...])
}

private func answers(_ names: [String], _ options: DemangleOptions) async -> [String] {
  let chunk = 4096
  return await withTaskGroup(of: (Int, [String]).self) { group in
    for start in stride(from: 0, to: names.count, by: chunk) {
      let part = names[start..<min(start + chunk, names.count)]
      group.addTask {
        (start, part.map { name in (try? demangle(name, options: options)) ?? name })
      }
    }
    var answered = [String](repeating: "", count: names.count)
    for await (start, part) in group {
      answered.replaceSubrange(start..<(start + part.count), with: part)
    }
    return answered
  }
}

/// Writes the module's answers to <corpus>/swiftdemangle/<mode>.txt in record.sh's format, and lists the first names
/// that differ from swift-demangle's but as knownDifference allows; a name swift-demangle gave no answer for is not
/// compared.
@Test(.enabled(if: corpusDirectory != nil), arguments: [("simplified", true), ("no-sugar", false)])
func corpusAnswersAsSwiftDemangle(mode: String, simplified: Bool) async throws {
  let corpus = try #require(corpusDirectory)
  let names = try lines(corpus.appending(path: "names.txt")).filter {
    !$0.isEmpty && !$0.hasPrefix("#")
  }
  .map(String.init)
  try #require(
    !names.isEmpty, "\(corpus.path)/names.txt holds no name: run compare/collect.sh first")
  let recorded = Array(try lines(corpus.appending(path: "\(mode).txt")).dropFirst())
  try #require(
    recorded.count == names.count,
    "\(mode).txt holds \(recorded.count) answers for \(names.count) names")
  let answered = await answers(names, simplified ? .simplifiedUI : DemangleOptions())
  var written = ""
  var known = 0
  var unanswered = 0
  var differing: [String] = []
  for (index, name) in names.enumerated() {
    written += "\(name) ---> \(answered[index])\n"
    let prefix = "\(name) ---> "
    guard recorded[index].hasPrefix(prefix) else {
      differing.append("\(mode).txt line \(index + 2) is not the answer for \(name)")
      continue
    }
    let want = String(recorded[index].dropFirst(prefix.count))
    if want == "<no answer>" {
      unanswered += 1
    } else if knownDifference(name, recorded: want) {
      known += 1
    } else if want != answered[index] {
      differing.append("\(name)\n  got: \(answered[index])\n want: \(want)")
    }
  }
  let out = corpus.appending(path: "swiftdemangle")
  try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
  try written.write(to: out.appending(path: "\(mode).txt"), atomically: true, encoding: .utf8)
  print(
    "\(mode): \(names.count) names, \(differing.count) differ, \(known) known differences, \(unanswered) unanswered by swift-demangle"
  )
  #expect(Array(differing.prefix(20)) == [], "\(differing.count) of \(names.count) names differ")
  #expect(
    unanswered < names.count,
    "swift-demangle answered none of the \(names.count) names of \(mode).txt: run compare/record.sh again"
  )
}
