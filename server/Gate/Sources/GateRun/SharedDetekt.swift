import Foundation

/// The detekt configuration of every Kotlin project, outside this repository: a project's
/// detekt.yml is this file byte for byte.
public let sharedDetektConfiguration =
  NSHomeDirectory() + "/.config/detekt/detekt.yml"

/// Refuses `project` unless it holds `shared`'s bytes: a String comparison would take a composed and a decomposed
/// letter for one.
public func refuseADetektConfigurationOtherThan(shared: String, project: String) throws {
  guard let sharedBytes = FileManager.default.contents(atPath: shared) else {
    throw Refused(
      "\(shared), the detekt configuration of every project, cannot be read: put it there"
    )
  }
  guard FileManager.default.contents(atPath: project) == sharedBytes else {
    throw Refused(
      "\(project) is not \(shared) byte for byte: copy the shared file over it, and put a rule of this project's "
        + "alone in detekt-local.yml beside it, with its reason")
  }
}
