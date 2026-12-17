import Foundation
import Synchronization
import Testing

@testable import VigilHarness

@Test func aChildInheritsNoDescriptorOfTheTests() throws {
  // not close-on-exec: a child that kept it would hold another test's socket or file
  let held = unsafe open("/dev/null", O_RDONLY)
  defer { close(held) }
  #expect(fcntl(held, F_GETFD) & FD_CLOEXEC == 0)
  // past 2 they are ls's own: of the folder it lists, and on macOS fts's of the folder it started in
  #if os(Linux)
    let listed = try run("/bin/ls", ["/proc/self/fd"], environment: [], in: URL(filePath: "/"))
    let lsOwn: [Substring] = ["3"]
  #else
    let listed = try run("/bin/ls", ["/dev/fd"], environment: [], in: URL(filePath: "/"))
    let lsOwn: [Substring] = ["3", "4"]
  #endif
  #expect(listed.end == .exited(0))
  #expect(listed.text.split(separator: "\n") == ["0", "1", "2"] + lsOwn)
}

@Test func aCommandsStatusOutputFolderAndEnvironmentAreItsOwn() throws {
  let folder = FileManager.default.temporaryDirectory
  let ran = try run(
    "/bin/sh", ["-c", "pwd; echo $GREETING; echo late >&2; exit 3"],
    environment: ["GREETING=hello"], in: folder)
  #expect(ran.end == .exited(3))
  // pwd answers the physical path: macOS's temporary folder is under /var, a link to /private/var that Foundation's
  // resolvingSymlinksInPath keeps
  let resolved = unsafe try #require(realpath(folder.path, nil))
  defer { unsafe free(resolved) }
  let physical = unsafe String(cString: resolved)
  #expect(ran.text == "\(physical)\nhello\nlate\n")
  #expect(throws: HarnessError.self) {
    try run("/no/such/program", [], environment: [], in: folder)
  }
}

@Test func aChildAmongManyOpenDescriptorsStartsAndIsStopped() async throws {
  // past the 1,350 at which Foundation's Process read beyond readdir's buffer
  let held = (0..<1_500).map { _ in unsafe open("/dev/null", O_RDONLY | O_CLOEXEC) }
  defer {
    for descriptor in held where descriptor >= 0 {
      close(descriptor)
    }
  }
  let opened = held.count { $0 >= 0 }
  try #require(
    opened == held.count,
    "the soft limit of descriptors (ulimit -n) is under 1,500: run the tests after ulimit -n 4096")
  try await withFolder { folder in
    let output = folder.appending(path: "sleep").path
    let child = try Child(
      "/bin/sleep", ["60"], environment: [], output: output + ".out",
      errorOutput: output + ".err")
    #expect(child.isRunning)
    await child.stop()
    #expect(!child.isRunning)
    #expect(await child.end == .signaled(SIGTERM))
  }
}

/// A wait for the child's end that was cancelled, as `Server.run`'s is when its hang limit passes, leaves the stop
/// after it waiting until the child has ended: this child takes a second to end after SIGTERM.
@Test func aStopAfterACancelledWaitWaitsUntilTheChildHasEnded() async throws {
  try await withFolder { folder in
    let output = folder.appending(path: "slow").path
    let child = try Child(
      "/bin/sh", ["-c", "trap 'kill $!; sleep 1; exit 0' TERM; echo ready; sleep 60 & wait"],
      environment: [], output: output + ".out", errorOutput: output + ".err")
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(20)
    while (try? String(contentsOfFile: output + ".out", encoding: .utf8))?.contains("ready") != true
    {
      try #require(clock.now < deadline, "the child did not start within 20 s")
      try await Task.sleep(for: .milliseconds(10))
    }
    let waiting = Task { await child.end }
    waiting.cancel()
    #expect(await waiting.value == nil)
    await child.stop()
    #expect(!child.isRunning)
    #expect(await child.end == .exited(0))
  }
}

@Test func aChildASignalEndedIsNotOneThatExitedWithItsNumber() throws {
  let folder = FileManager.default.temporaryDirectory
  let interrupted = try run("/bin/sh", ["-c", "kill -INT $$"], environment: [], in: folder)
  #expect(interrupted.end == .signaled(SIGINT))
  let refused = try run("/bin/sh", ["-c", "exit 2"], environment: [], in: folder)
  #expect(refused.end == .exited(2))
}

/// A test past the slots waits for one: with every test's servers started at once a small machine answers none in time.
@Test func aTestPastTheSlotsWaitsUntilOneIsGivenBack() async throws {
  let slots = TestSlots(count: 2)
  await slots.take()
  await slots.take()
  let hasTaken = Mutex(false)
  let third = Task {
    await slots.take()
    hasTaken.withLock { $0 = true }
  }
  while await slots.waitingCount == 0 && !hasTaken.withLock({ $0 }) {
    await Task.yield()
  }
  #expect(!hasTaken.withLock { $0 })
  await slots.giveBack()
  await third.value
  #expect(await slots.waitingCount == 0)
}

@Test func aFolderAskedForInsideAnotherIsRefusedRatherThanWaitedFor() async throws {
  try await withFolder { _ in
    let refusal = await #expect(throws: HarnessError.self) { try await withFolder { _ in } }
    #expect(refusal?.description.contains("inside another's body") == true)
  }
}

@Test func aMachineLockIsHeldByOneTakerAtATime() async throws {
  let name = "harness-test-\(UUID().uuidString)"
  let path = "/tmp/vigil-\(name).lock"
  defer { unsafe unlink(path) }
  let order = Mutex<[String]>([])
  try await withThrowingTaskGroup(of: Void.self) { group in
    try await withMachineLock(name, holder: "the first") {
      order.withLock { $0.append("first took it") }
      group.addTask {
        try await withMachineLock(name, holder: "the second") {
          order.withLock { $0.append("second took it") }
        }
      }
      // long enough for the second to take a lock that held nothing
      try await Task.sleep(for: .seconds(1))
      #expect(try String(contentsOfFile: path, encoding: .utf8) == "pid \(getpid()), the first")
      order.withLock { $0.append("first let go") }
    }
    try await group.waitForAll()
  }
  #expect(order.withLock { $0 } == ["first took it", "first let go", "second took it"])
}
