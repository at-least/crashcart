import Foundation
import Testing

@testable import VigilHarness

/// A serve that runs but never answers /health 200 is refused rather than handed to the test's body, with what serve
/// wrote to its standard error: the folder that holds serve.err is deleted before the refusal is read. Here an address
/// that answers every request 302, and a child that only sleeps.
@Test func aServerThatNeverAnswersHealthIsRefusedRatherThanUsed() async throws {
  try await withFolder { folder in
    try "serve: a line of its own standard error\n".write(
      to: folder.appending(path: "serve.err"), atomically: true, encoding: .utf8)
    let address = try RedirectingAddress(location: "http://127.0.0.1:1/")
    let thread = Thread { address.serve() }
    thread.start()
    defer { address.stop() }
    let output = folder.appending(path: "sleep").path
    let sleeping = try Child(
      "/bin/sleep", ["60"], environment: [], output: output + ".out", errorOutput: output + ".err")
    let server = Server(url: address.url, folder: folder, standingClock: nil)
    let refusal = await #expect(throws: HarnessError.self) {
      try await waitForHealth(server, serving: sleeping, polls: 4)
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
