import Budget
import Foundation
import Testing

@testable import Retrace

let testdata = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata/retrace")

func read(_ path: String) throws -> Data {
  try Data(contentsOf: testdata.appending(path: path))
}

func text(_ path: String) throws -> String {
  String(decoding: try read(path), as: UTF8.self)
}

/// A mapping parsed within the budget of its size, as the worker parses one.
func parse(_ data: some Collection<UInt8>) throws(TooMuchWork) -> Mapping {
  var budget = WorkBudget(reading: data.count)
  return try Mapping(parsing: data, budget: &budget)
}

/// Every frame through one `Remapper`, within a small report's budget.
func remapAll(_ frames: [ObfuscatedFrame], thrown: String?, using mappings: [Mapping])
  throws(TooMuchWork) -> [Remapped]
{
  var budget = WorkBudget(reading: 0)
  var remapper = try Remapper(thrown: thrown, using: mappings, budget: &budget)
  var remapped: [Remapped] = []
  for frame in frames {
    remapped.append(try remapper.remap(frame, budget: &budget))
  }
  return remapped
}

/// `originalClass` within a small report's budget.
func original(of className: String, in mappings: [Mapping]) throws(TooMuchWork) -> String? {
  var budget = WorkBudget(reading: 0)
  return try originalClass(of: className, in: mappings, budget: &budget)
}

func cut(_ line: String) -> (String, String) {
  guard let range = line.unicodeScalars.firstRange(of: ": ".unicodeScalars) else {
    return (line, "")
  }
  return (String(line[..<range.lowerBound]), String(line[range.upperBound...]))
}

func retraceText(_ mappings: [Mapping], _ data: Data) throws -> String {
  // by scalars, and '.' takes "\r": only "\n" ends a line
  let traceLine = /\tat (.+)\.([^.(]+)\((.*?)(?::([0-9]+))?\)/.matchingSemantics(.unicodeScalar)
    .dotMatchesNewlines()
  var out: [String] = []
  var frames: [(frame: ObfuscatedFrame, file: String)] = []
  var thrown: String?
  func flush() throws {
    for (frame, remapped) in zip(
      frames, try remapAll(frames.map(\.frame), thrown: thrown, using: mappings))
    {
      let answered: [OriginalFrame]
      switch remapped {
      case .unknown:
        answered = [
          OriginalFrame(
            className: frame.frame.className, method: frame.frame.method, file: frame.file,
            line: frame.frame.line.flatMap { $0 > 0 ? $0 : nil })
        ]
      case .known(let known):
        answered = known
      }
      for f in answered {
        out.append("\tat \(f.className).\(f.method)(\(f.file)\(f.line.map { ":\($0)" } ?? ""))")
      }
    }
    frames = []
  }
  var bytes = Array(data)
  if bytes.last == UInt8(ascii: "\n") {
    bytes.removeLast()
  }
  for lineBytes in bytes.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
    let line = String(decoding: lineBytes, as: UTF8.self)
    guard let m = line.wholeMatch(of: traceLine) else {
      try flush()
      var (prefix, rest) = cut(line)
      var caused = ""
      if prefix == "Caused by" {
        caused = "Caused by: "
        (prefix, rest) = cut(rest)
      }
      thrown = prefix.isEmpty ? nil : prefix
      out.append(caused + (try original(of: prefix, in: mappings) ?? prefix) + ": " + rest)
      continue
    }
    let number = try m.output.4.map { try #require(Int($0)) }
    frames.append(
      (
        ObfuscatedFrame(className: String(m.output.1), method: String(m.output.2), line: number),
        String(m.output.3)
      ))
  }
  try flush()
  return out.joined(separator: "\n") + "\n"
}

/// Where remap answers otherwise than retrace 9.4.14; none gives a frame a wrong method.
let knownDifferences: [String: String] = {
  let order = "a frame that may be either of two methods: the same methods, in another order"
  let file =
    "a class the mapping names no source file for: its file is guessed from the calling class's, .kt beside a Kotlin caller, where retrace always guesses .java"
  let cause =
    "a \"Caused by\" exception: retrace neither gives its class back nor applies a rewrite rule for it, and remap is told each exception with its own stack"
  return [
    "rp-r8-ambiguous-ambiguous-stacktrace": order,
    "rp-r8-ambiguous-ambiguous-missing-line-stacktrace": order,
    "rp-r8-ambiguous-ambiguous-multiple-inline-stacktrace": order,
    "rp-r8-method-overloading-retrace-mapping-with-overloads-api-has-2-candidates": order,
    "rp-r8-source-file-edge-cases-composable-singletons-inlined-lambda-stacktrace": file,
    "rp-r8-ambiguous-distinct-ranges-no-line-number-stacktrace": file,
    "rp-r8-inline-inline-source-file-context": file,
    "rp-r8-inline-inline-file-name-with-inner-classes": file,
    "rp-r8-inline-inline-file-name": file,
    "rp-r8-rewrite-frame-complex-stacktrace": cause,
    "rp-r8-exception-handling-obfuscated-exception-class-stacktrace": cause,
    "rp-r8-ambiguous-ambiguous-inline-frames-stacktrace":
      "one obfuscated line standing for three original lines: remap answers the first, retrace all three",
  ]
}()

func answeredCases() throws -> [String] {
  let names = try FileManager.default.contentsOfDirectory(
    atPath: testdata.appending(path: "cases").path)
  let answered = names.filter {
    FileManager.default.fileExists(
      atPath: testdata.appending(path: "cases/\($0)/retraced.txt").path)
  }
  guard !answered.isEmpty else {
    throw CocoaError(
      .fileNoSuchFile,
      userInfo: [
        NSLocalizedDescriptionKey:
          "server/testdata/retrace/cases holds no retraced.txt: run server/testdata/retrace/record-retrace.sh"
      ])
  }
  return answered.sorted()
}

@Test(arguments: try answeredCases())
func stacksRetraceAsR8RetraceDoes(name: String) throws {
  let dir = "cases/\(name)"
  let got = try retraceText(
    [try parse(read("\(dir)/mapping.txt"))], read("\(dir)/stack.txt"))
  // retrace marks the second and later of the methods a frame may be; remap lists them
  let want = try text("\(dir)/retraced.txt").replacingOccurrences(of: "\t<OR> at ", with: "\tat ")
  guard let why = knownDifferences[name] else {
    #expect(got == want, "\(dir)")
    return
  }
  #expect(
    got != want,
    "\(dir) is listed as differing from retrace (\(why)) and remap answers as retrace does")
  #expect(try got == text("\(dir)/differs.txt"), "\(dir) (\(why))")
}

@Test func aFrameIsRemappedByTheFirstMappingThatKnowsIt() throws {
  let mappings = [
    try parse(try read("two-mappings/first.txt")),
    try parse(try read("two-mappings/second.txt")),
  ]
  let got = try retraceText(mappings, read("two-mappings/stack.txt"))
  let want =
    "Root: message\n" + "\tat com.example.Shop.checkout(Shop.kt:20)\n"
    + "\tat com.example.Shop$Cart.count(Shop.java:50)\n" + "\tat Root.run(Root.java:7)\n"
    + "\tat com.example.Second.second(Second.java:11)\n"
    + "\tat java.lang.Thread.run(Thread.java:1012)\n"
  #expect(got == want)
}

@Test func remapTellsAFrameNoMappingKnowsFromOneToLeaveOut() throws {
  let mapping = try parse(try read("cases/synthesized/mapping.txt"))
  let got = try remapAll(
    [
      ObfuscatedFrame(className: "a", method: "c", line: nil),
      ObfuscatedFrame(className: "java.lang.Thread", method: "run", line: 1012),
    ], thrown: nil, using: [mapping])
  #expect(
    got == [.known([]), .unknown],
    "the synthesized a.c known with no frames, java.lang.Thread.run not known")
}

@Test func aLineBelowOneIsNoLine() throws {
  let mapping = try parse(Array("com.example.Main -> a:\n    1:3:void main():7:9 -> a\n".utf8))
  let main = Remapped.known([
    OriginalFrame(className: "com.example.Main", method: "main", file: "Main.java", line: nil)
  ])
  for line in [0, -1, nil] {
    let got = try remapAll(
      [ObfuscatedFrame(className: "a", method: "a", line: line)], thrown: nil, using: [mapping])
    #expect(got == [main], "line \(String(describing: line))")
  }
}

@Test func rewriteCountsPastIntMaxRemoveEveryFrame() throws {
  let header =
    #"# {"id":"com.android.tools.r8.rewriteFrame","conditions":["throws(Ljava/lang/NullPointerException;)"],"#
    + #""actions":["removeInnerFrames(9223372036854775807)","removeInnerFrames(9223372036854775807)"]}"#
  let mapping = try parse(
    Array("com.example.Main -> a:\n    1:1:void main():7:7 -> a\n\(header)\n".utf8))
  let frames = [ObfuscatedFrame(className: "a", method: "a", line: 1)]
  #expect(
    try remapAll(frames, thrown: "java.lang.NullPointerException", using: [mapping]) == [.known([])]
  )
  #expect(
    try remapAll(frames, thrown: nil, using: [mapping])
      == [
        .known([
          OriginalFrame(className: "com.example.Main", method: "main", file: "Main.java", line: 7)
        ])
      ])
}

@Test func aNameWrittenTwoUnicodeWaysIsTwoNames() throws {
  let mapping = try parse(
    Array("com.example.Main -> \u{E9}:\n    1:1:void main():7:7 -> \u{E9}\n".utf8))
  #expect(try original(of: "\u{E9}", in: [mapping]) == "com.example.Main")
  #expect(try original(of: "e\u{301}", in: [mapping]) == nil)
  let frames = [
    ObfuscatedFrame(className: "\u{E9}", method: "\u{E9}", line: 1),
    ObfuscatedFrame(className: "\u{E9}", method: "e\u{301}", line: 1),
    ObfuscatedFrame(className: "e\u{301}", method: "\u{E9}", line: 1),
  ]
  let want: [Remapped] = [
    .known([
      OriginalFrame(className: "com.example.Main", method: "main", file: "Main.java", line: 7)
    ]),
    .known([
      OriginalFrame(className: "com.example.Main", method: "e\u{301}", file: "Main.java", line: 1)
    ]),
    .unknown,
  ]
  #expect(try remapAll(frames, thrown: nil, using: [mapping]) == want)
}

@Test func aFrameBecomesAtMostItsBoundOfFrames() throws {
  let members = String(repeating: "    void m():1:65535 -> m\n", count: 3)
  let mapping = try parse(Array(("a.A -> a:\n" + members).utf8))
  let got = try remapAll(
    [ObfuscatedFrame(className: "a", method: "m", line: 5)], thrown: nil, using: [mapping])
  guard case .known(let frames)? = got.first else {
    Issue.record("a.m is not known: \(got)")
    return
  }
  #expect(frames.count == maxFramesPerFrame)
}
