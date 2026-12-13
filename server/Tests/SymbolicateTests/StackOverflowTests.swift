import Domain
import Foundation
import Reports
import Testing

@testable import Symbolicate

/// MetricKit cuts a deep crashed thread to its 7 innermost and 20 outermost frames with no marker: the iPhone's
/// payload of a stack overflow (`ios/stack-overflow-diagnostic.json`, about 9,200 frames of `recurse` on the stack)
/// is read whole as those 27, and its innermost frames are named `recurse` by the probe's dSYM.
@Test func aStackOverflowsCutThreadIsReadWholeAndNamedByItsDSYM() throws {
  let probe = DebugID(kind: .machO, id: "7ab9048e-d877-3582-a900-935f1de55b61")
  let report = try readReport(
    .metricKitDiagnostic, body: Data(read("ios/stack-overflow-diagnostic.json")))
  let crash = try #require(report.exceptions.first)
  #expect(crash.type == "EXC_BAD_ACCESS")
  #expect(crash.frames.count == 27)
  let resolved = try resolve(report, files: [probe: try read("ios/MXProbe-stack-overflow.dwarf")])
  let functions = nativeFrames(resolved).filter { $0.binary == "MXProbe" }.map(\.function)
  #expect(functions.prefix(7) == ArraySlice(repeating: "recurse(_:)", count: 7))
  #expect(functions.last == "main")
}
