import Budget
import DebugInfo
import Foundation
import ToolAnswers

struct Tally: Sendable {
  private(set) var entries: [(name: String, count: Int)] = []

  var total: Int { entries.reduce(0) { $0 + $1.count } }

  mutating func add(_ name: String, _ count: Int = 1) {
    if let i = entries.firstIndex(where: { $0.name == name }) {
      entries[i].count += count
    } else {
      entries.append((name, count))
    }
  }
}

struct Counts: Sendable {
  var files = 0
  var addresses = 0
  var same = 0
  var known = Tally()
  var differs = Tally()
  var failures: [String] = []

  mutating func add(_ other: Counts) {
    files += other.files
    addresses += other.addresses
    same += other.same
    for (name, count) in other.known.entries {
      known.add(name, count)
    }
    for (name, count) in other.differs.entries {
      differs.add(name, count)
    }
    failures += other.failures
  }

  var summary: String {
    var lines = [
      "\(files) files, \(addresses) addresses: \(same) the same, \(known.total) known differences, "
        + "\(differs.total) disagreements"
    ]
    for (reason, count) in known.entries.sorted(by: { $0.name < $1.name }) {
      lines.append("  known: \(reason): \(count)")
    }
    for (kind, count) in differs.entries.sorted(by: { $0.name < $1.name }) {
      lines.append("  differs: \(kind): \(count)")
    }
    lines += failures.map { "  failed: \($0)" }
    return lines.joined(separator: "\n")
  }
}

let tools = [".llvm-symbolizer.txt", ".atos.txt", ".atos-all.txt"]

func compare(_ answersPath: String, tool: String) -> Counts {
  var counts = Counts()
  counts.files = 1
  let base = String(answersPath.dropLast(".txt".count))
  let symbolPath = String(answersPath.dropLast(tool.count))
  do {
    let bytes = Array(try Data(contentsOf: URL(filePath: symbolPath)))
    var budget = WorkBudget(reading: bytes.count)
    let file = try SymbolFile(bytes, debugID: "", budget: &budget)
    let table = try file.makeTable(budget: &budget)
    let answers = try parseAnswers(
      String(decoding: try Data(contentsOf: URL(filePath: answersPath)), as: UTF8.self))
    guard !answers.isEmpty else {
      throw AnswersError(description: "no answer recorded")
    }
    var report: [String] = []
    for answer in answers {
      counts.addresses += 1
      let offset = answer.address - file.loadAddress
      let raw = try table.mangledLocations(at: offset, budget: &budget)
      let demangled = try table.locations(at: offset, budget: &budget)
      let judgement =
        tool == ".llvm-symbolizer.txt"
        ? judgeAgainstLLVMSymbolizer(raw, want: answer.functions, at: offset, in: file)
        : try judgeAgainstAtos(demangled, want: answer.functions)
      let got =
        tool == ".llvm-symbolizer.txt"
        ? llvmSymbolizerFrames(raw) : llvmSymbolizerFrames(demangled)
      switch judgement {
      case .same:
        counts.same += 1
      case .known(let reason):
        counts.known.add(reason)
      case .differs(let kind):
        counts.differs.add(kind)
        report.append(
          "0x\(String(answer.address, radix: 16)): \(kind)\n got:\n\(got.joined(separator: "\n"))\n want:\n\(answer.functions.joined(separator: "\n"))"
        )
      }
    }
    let reportPath = base + ".disagreements.txt"
    if report.isEmpty {
      try? FileManager.default.removeItem(atPath: reportPath)
    } else {
      try Data((report.joined(separator: "\n") + "\n").utf8).write(to: URL(filePath: reportPath))
    }
  } catch {
    counts.failures.append("\(answersPath): \(error)")
  }
  return counts
}

guard CommandLine.arguments.count == 2 else {
  print("usage: DebugInfoCompare <corpus dir>")
  exit(2)
}
let corpus = CommandLine.arguments[1]
var recordings: [(path: String, tool: String)] = []
for case let relative as String in FileManager.default.enumerator(atPath: corpus)?.allObjects ?? []
{
  if let tool = tools.first(where: { relative.hasSuffix($0) }) {
    recordings.append((corpus + "/" + relative, tool))
  }
}
recordings.sort { $0.path < $1.path }
let total = await withTaskGroup(of: (String, Counts).self, returning: Counts.self) { group in
  var next = recordings.makeIterator()
  for _ in 0..<ProcessInfo.processInfo.activeProcessorCount {
    if let recording = next.next() {
      group.addTask { (recording.path, compare(recording.path, tool: recording.tool)) }
    }
  }
  var total = Counts()
  while let (path, counts) = await group.next() {
    print("\(path.dropFirst(corpus.count + 1)): \(counts.summary)")
    total.add(counts)
    if let recording = next.next() {
      group.addTask { (recording.path, compare(recording.path, tool: recording.tool)) }
    }
  }
  return total
}
print("all: \(total.summary)")
exit(total.differs.total == 0 && total.failures.isEmpty ? 0 : 1)
