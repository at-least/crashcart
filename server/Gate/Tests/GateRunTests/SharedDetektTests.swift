import Foundation
import GateRun
import Testing

@Test func aDetektConfigurationOtherThanTheSharedOneIsRefused() throws {
  try inFolder { folder in
    let shared = "\(folder)/shared.yml"
    let project = "\(folder)/detekt.yml"
    try Data("style:\n  active: true\n".utf8).write(to: URL(fileURLWithPath: shared))
    try Data("style:\n  active: true\n".utf8).write(to: URL(fileURLWithPath: project))
    try refuseADetektConfigurationOtherThan(shared: shared, project: project)

    // é composed and decomposed: equal as Strings, not as bytes
    try Data("style:\n  active: true # \u{E9}\n".utf8).write(to: URL(fileURLWithPath: shared))
    try Data("style:\n  active: true # e\u{301}\n".utf8).write(to: URL(fileURLWithPath: project))
    #expect {
      try refuseADetektConfigurationOtherThan(shared: shared, project: project)
    } throws: {
      "\($0)"
        == "\(project) is not \(shared) byte for byte: copy the shared file over it, and put a rule "
        + "of this project's alone in detekt-local.yml beside it, with its reason"
    }

    #expect {
      try refuseADetektConfigurationOtherThan(shared: "\(folder)/none.yml", project: project)
    } throws: {
      "\($0)".hasPrefix(
        "\(folder)/none.yml, the detekt configuration of every project, cannot be read")
    }
  }
}
