import Foundation

/// Refuses `project` unless it holds the bytes of `shared`, the detekt configuration of every Kotlin project: a String comparison would take a composed and a decomposed
/// letter for one.
public func refuseADetektConfigurationOtherThan(shared: String, project: String) throws {
  guard let sharedBytes = FileManager.default.contents(atPath: shared) else {
    throw Refused(
      "\(shared), the detekt configuration of every project, cannot be read: put it at "
        + "~/.config/detekt/detekt.yml")
  }
  guard FileManager.default.contents(atPath: project) == sharedBytes else {
    throw Refused(
      "\(project) is not \(shared) byte for byte: copy the shared file over it, and put a rule of this project's "
        + "alone in detekt-local.yml beside it, with its reason")
  }
}
