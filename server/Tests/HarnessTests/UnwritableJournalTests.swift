import Foundation
import Testing

@testable import VigilHarness

/// A serve that runs but never answers /health 200 is refused rather than handed to the test's body, with what serve
/// wrote to its standard error: the folder that holds it is deleted before the refusal is read. Here an address that
/// answers every request 302, and a child that writes a line to its standard error and sleeps.
@Test func aServerThatNeverAnswersHealthIsRefusedRatherThanUsed() async throws {
  try await withFolder { folder in
    let address = try RedirectingAddress(location: "http://127.0.0.1:1/")
    let thread = Thread { address.serve() }
    thread.start()
    defer { address.stop() }
    let output = folder.appending(path: "serve")
    let errors = output.appendingPathExtension("err")
    let sleeping = try Child(
      "/bin/sh", ["-c", "echo 'serve: a line of its own standard error' >&2; exec sleep 60"],
      environment: [], output: output.appendingPathExtension("out").path, errorOutput: errors.path)
    try await waitUntil(errors, holds: "serve: a line of its own standard error")
    let server = Server(url: address.url, folder: folder, standingClock: nil)
    let refusal = await #expect(throws: HarnessError.self) {
      try await waitForHealth(server, serving: sleeping, errors: errors, polls: 4)
    }
    #expect(
      refusal?.description.contains("did not answer /health") == true,
      "\(String(describing: refusal))")
    #expect(
      refusal?.description.contains("serve: a line of its own standard error") == true,
      "\(String(describing: refusal))")
    await sleeping.stop()
  }
}

/// A serve that ends before it answers /health is refused with what it wrote to its standard error.
@Test func aServerThatEndsBeforeItAnswersHealthIsRefusedWithWhatItSaid() async throws {
  try await withFolder { folder in
    let output = folder.appending(path: "serve")
    let errors = output.appendingPathExtension("err")
    let ending = try Child(
      "/bin/sh", ["-c", "echo 'serve: the environment is refused' >&2; exit 2"],
      environment: [], output: output.appendingPathExtension("out").path, errorOutput: errors.path)
    #expect(await ending.end == .exited(2))
    let server = Server(url: URL(filePath: "/"), folder: folder, standingClock: nil)
    let refusal = await #expect(throws: HarnessError.self) {
      try await waitForHealth(server, serving: ending, errors: errors, polls: 4)
    }
    #expect(
      refusal?.description.contains("ended before it answered /health") == true,
      "\(String(describing: refusal))")
    #expect(
      refusal?.description.contains("serve: the environment is refused") == true,
      "\(String(describing: refusal))")
  }
}

/// A serve that exits before its `serve: listening` line is refused with what it wrote to both its outputs: its
/// standard error holds why a start failed.
@Test func aServerThatExitsBeforeItListensIsRefusedWithWhatItWrote() async throws {
  try await withFolder { folder in
    let output = folder.appending(path: "serve.out")
    let errors = folder.appending(path: "serve.err")
    let ending = try Child(
      "/bin/sh",
      [
        "-c",
        "echo '{\"msg\":\"serve: starting\"}'; echo 'serve: the database is locked' >&2; exit 2",
      ],
      environment: [], output: output.path, errorOutput: errors.path)
    #expect(await ending.end == .exited(2))
    let refusal = await #expect(throws: HarnessError.self) {
      try await listeningPort(output, errors: errors, serving: ending)
    }
    #expect(
      refusal?.description.contains("exited before it listened") == true,
      "\(String(describing: refusal))")
    for line in [#"{"msg":"serve: starting"}"#, "serve: the database is locked"] {
      #expect(refusal?.description.contains(line) == true, "\(String(describing: refusal))")
    }
  }
}

/// Waits until `file` holds `text`, at most 20 s.
private func waitUntil(_ file: URL, holds text: String) async throws {
  let clock = ContinuousClock()
  let deadline = clock.now + .seconds(20)
  while (try? String(contentsOf: file, encoding: .utf8))?.contains(text) != true {
    try #require(clock.now < deadline, "\(file.lastPathComponent) did not hold \(text) within 20 s")
    try await Task.sleep(for: .milliseconds(10))
  }
}
