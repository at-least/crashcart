import Foundation
import Synchronization
import Testing
import VigilWire

@testable import VigilSDK

/// MetricKit names a frame's binary, not whose it is: the SDK lists the bundle's own, the executable and each
/// embedded framework by the name of its `.framework` directory.
@Test func theAppsBinariesAreItsExecutableAndItsEmbeddedFrameworks() throws {
  let frameworks = try temporaryDirectory()
  for name in ["Connect.framework", "AnalyticsSDK.framework", "libswiftCore.dylib", "notes.txt"] {
    try FileManager.default.createDirectory(
      at: frameworks.appending(path: name), withIntermediateDirectories: true)
  }
  let executable = URL(
    filePath: "/private/var/containers/Bundle/Application/X/Shop.app/Shop")
  #expect(
    Vigil.appBinaries(executable: executable, frameworks: frameworks) == [
      "Shop", "AnalyticsSDK", "Connect",
    ])
  #expect(
    Vigil.appBinaries(executable: executable, frameworks: frameworks.appending(path: "absent"))
      == ["Shop"],
    "an app that embeds no framework has no Frameworks directory")
}

/// The tests are compiled with `DEBUG` set; server/Tests' iOS end-to-end test holds what a Release build reports.
@Test func aBuildWithDEBUGSetReportsDebug() {
  #expect(Vigil.environment == .debug)
}

/// The executable's UUID is the one its dSYM carries: dwarfdump reads the same one from the file on disk.
@Test func theExecutablesUUIDIsTheOneDwarfdumpReads() throws {
  let found = try #require(Vigil.executable(), "the test runner's executable has an LC_UUID")
  let dwarfdump = Process()
  dwarfdump.executableURL = URL(filePath: "/usr/bin/xcrun")
  dwarfdump.arguments = ["dwarfdump", "--uuid", found.path]
  let out = Pipe()
  dwarfdump.standardOutput = out
  try dwarfdump.run()
  dwarfdump.waitUntilExit()
  let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  #expect(text.contains("UUID: \(found.uuid.uuidString) "), "dwarfdump says \(text)")
}

/// An app does not fail over its logging: a line before `start` is dropped, and said once.
@Test func aLogBeforeStartIsDroppedAndSaidOnce() {
  let said = Said()
  Vigil.log(.info, "op=app action=start", site: site, say: { said.append($0) })
  Vigil.log(.info, "op=app action=start", site: site, say: { said.append($0) })
  #expect(said.lines == ["vigil dropped a line logged before Vigil.start"])
}

/// Only the app records: an app extension's container is not the app's, so its process would be another install
/// counting its own sessions.
@Test func anAppExtensionRecordsNothingAndSaysWhyItsLinesAreDropped() {
  #expect(
    Vigil.records(
      bundle: URL(filePath: "/private/var/containers/Bundle/Application/X/Shop.app")))
  #expect(
    !Vigil.records(
      bundle: URL(
        filePath: "/private/var/containers/Bundle/Application/X/Shop.app/PlugIns/Share.appex")))
  #expect(
    Vigil.dropped("a line logged", .appExtension(installID: "x"))
      == "vigil dropped a line logged in an app extension: lines and operations are recorded in the app alone"
  )
  #expect(Vigil.dropped("a line logged", nil) == "vigil dropped a line logged before Vigil.start")
  #expect(
    Vigil.dropped("an operation begun", nil)
      == "vigil dropped an operation begun before Vigil.start")
}

/// An Info.plist's version or build that is empty is none, as vigil refuses a launch that names an empty one with 400:
/// `start` ends the app at once, as it does for one with none.
@Test func anEmptyVersionOrBuildIsNone() {
  #expect(Vigil.release("CFBundleVersion", in: ["CFBundleVersion": "219"]) == "219")
  #expect(Vigil.release("CFBundleVersion", in: ["CFBundleVersion": ""]) == nil)
  #expect(Vigil.release("CFBundleShortVersionString", in: ["CFBundleVersion": "219"]) == nil)
  #expect(Vigil.release("CFBundleVersion", in: nil) == nil)
}

/// A second `start` traps before it opens anything: a second recorder on the queue would seal the first's lines and
/// count a second session.
@Test func aSecondStartTrapsBeforeItOpensTheQueue() async {
  await #expect(processExitsWith: .failure) {
    let slot = Mutex<Vigil.Started?>(nil)
    Vigil.begin(in: slot, firstStart)
    Vigil.begin(in: slot, secondStart)
  }
}

private func firstStart() -> Vigil.Started {
  .appExtension(installID: installA)
}

/// Ends the process as a success: a second `start` that runs it opened before it trapped.
private func secondStart() -> Vigil.Started {
  exit(0)
}
