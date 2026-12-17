import Foundation

/// How many tests may hold a folder, and so run servers of their own, at once. The test runner starts every test
/// together: on GitHub's Mac of 3 cores some 150 shared the cores, and half the tests took over a minute each, near the
/// harness's limits on a wait (20 s) and on a command (`runLimit`), which are there to end what hangs.
let testsAtOnce = 2 * ProcessInfo.processInfo.activeProcessorCount

/// Whether this task already holds a slot.
@TaskLocal var isHoldingASlot = false

/// The slots `withFolder` takes: the tests past them wait, in the order they came, before any clock of theirs runs.
let testSlots = TestSlots(count: testsAtOnce)

actor TestSlots {
  private var free: Int
  private var waiting: [CheckedContinuation<Void, Never>] = []

  var waitingCount: Int { waiting.count }

  init(count: Int) {
    free = count
  }

  func take() async {
    if free > 0 {
      free -= 1
    } else {
      await withCheckedContinuation { waiting.append($0) }
    }
  }

  func giveBack() {
    if waiting.isEmpty {
      free += 1
    } else {
      waiting.removeFirst().resume()
    }
  }
}
