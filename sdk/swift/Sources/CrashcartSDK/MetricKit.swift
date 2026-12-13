import Foundation
import MetricKit

/// Passes MetricKit's diagnostic payloads (crashes, hangs) on to crashcart as Apple's own JSON: crashcart keeps the
/// platform's report and maps it into no shape of its own. A diagnostic arrives at the launch after the one it is of,
/// and names its own app version and build. MetricKit calls a subscriber on a device only, never in a simulator.
///
/// @unchecked: an NSObject subclass cannot be checked, and its one stored property is an immutable Recorder, which
/// is Sendable.
final class MetricKitSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
  private let recorder: Recorder

  init(recorder: Recorder) {
    self.recorder = recorder
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    recorder.report(diagnostics: payloads.map { $0.jsonRepresentation() })
  }
}
