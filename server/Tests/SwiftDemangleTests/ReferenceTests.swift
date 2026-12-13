import Foundation
import Testing

@testable import SwiftDemangle

/// Where the module answers otherwise than swift-demangle; differs.txt holds what it answers.
func knownDifference(_ name: String, recorded: String) -> Bool {
  // a specialization as Swift before 6.3 mangled it, which swift-demangle prints unchanged
  if recorded == name && name.contains(/T[gB]mq?[0-9]/) {
    return true
  }
  // past 768 nested generic contexts the name is too deep here, and swift-demangle prints it
  return name.components(separatedBy: "1AV").count - 1 > 768
}

private func corpus(_ file: String) throws -> [String] {
  let text = try String(contentsOf: testdata.appending(path: file), encoding: .utf8)
  return text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
}

/// names.txt is the names of Swift's own test inputs and of malformed names; toolchain/names.txt samples the Swift
/// symbols of Swift 6.4.3's own libraries and programs (compare/sample.sh).
private let answerModes: [(names: String, answers: String, options: DemangleOptions)] = [
  ("names.txt", "swift-demangle/simplified.txt", .simplifiedUI),
  ("names.txt", "swift-demangle/no-sugar.txt", DemangleOptions()),
  ("toolchain/names.txt", "toolchain/simplified.txt", .simplifiedUI),
  ("toolchain/names.txt", "toolchain/no-sugar.txt", DemangleOptions()),
]

private func answer(_ name: String, _ options: DemangleOptions) async -> String? {
  switch await demangleWithin(name, options) {
  case .success(let s): s
  case .failure: name
  case nil: nil
  }
}

// A name swift-demangle crashed on or never answered only has to get an answer here.
@Test(arguments: answerModes.indices)
func swiftDemangleAnswersTheSame(mode: Int) async throws {
  let (namesFile, file, options) = answerModes[mode]
  let answers = try readManglings(file)
  let names = try corpus(namesFile)
  try #require(
    answers.count == names.count,
    "\(file) holds \(answers.count) answers for the \(names.count) names of testdata/swiftdemangle/\(namesFile): record them again"
  )
  for a in answers {
    let got = await answer(a.input, options)
    if a.expected == "<no answer>" || knownDifference(a.input, recorded: a.expected) {
      #expect(got != nil, "\(file):\(a.lineNo) \(a.input.prefix(200)): no answer within a second")
      continue
    }
    #expect(got == a.expected, "\(file):\(a.lineNo) \(a.input.prefix(200))")
  }
}

private func differs() throws -> [String: String] {
  var answers: [String: String] = [:]
  for line in try String(contentsOf: testdata.appending(path: "differs.txt"), encoding: .utf8)
    .split(separator: "\n") where !line.hasPrefix("#")
  {
    let arrow = try #require(line.range(of: " ---> "), "differs.txt: \(line.prefix(200))")
    answers[String(line[..<arrow.lowerBound])] = String(line[arrow.upperBound...])
  }
  return answers
}

@Test(arguments: answerModes.indices)
func knownDifferencesAnswerAsDiffersTxtSays(mode: Int) async throws {
  let (_, file, options) = answerModes[mode]
  let recorded = try differs()
  var differing = 0
  for a in try readManglings(file)
  where knownDifference(a.input, recorded: a.expected) && a.expected != "<no answer>" {
    differing += 1
    let got = await answer(a.input, options)
    #expect(got != a.expected, "\(file): \(a.input.prefix(200)) answers as swift-demangle does")
    #expect(got == recorded["\(file): \(a.input)"], "\(file): \(a.input.prefix(200))")
  }
  #expect(
    differing == recorded.keys.count { $0.hasPrefix("\(file): ") },
    "differs.txt holds a name of \(file) that knownDifference does not")
  #expect(differing > 0, "\(file) holds no name of knownDifference")
}
