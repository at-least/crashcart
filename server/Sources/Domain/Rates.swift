import Foundation

/// Below this many sessions on a side, a crash rate is not compared, a release waits for at least this many, and a
/// fix is not judged on fewer.
public let minSessions = 100

/// `rose`'s thresholds: at least this many, at least `roseRatio` times the expected, and less likely than `roseP` by
/// chance.
public let roseMinCount = 5
public let roseRatio = 2.0
let roseP = 0.001

/// `count` is at least `roseMinCount`, at least `roseRatio` times `expected`, and its Poisson tail is below `roseP`.
public func rose(_ count: Int, expected: Double) -> Bool {
  count >= roseMinCount && Double(count) >= roseRatio * expected
    && poissonTail(count, expected) < roseP
}

/// What `wanted` sessions hold at the rate of `count` in `sessions`.
public func scaled(_ count: Double, from sessions: Int, to wanted: Int) -> Double {
  count * Double(wanted) / Double(max(sessions, 1))
}

/// P(X ≥ k) for X ~ Poisson(lambda), summed in log space, as lambda^i and i! overflow a Double.
public func poissonTail(_ k: Int, _ lambda: Double) -> Double {
  guard k > 0 else { return 1 }
  guard lambda > 0 else { return 0 }
  var below = 0.0
  var logTerm = -lambda
  for i in 0..<k {
    if i > 0 {
      logTerm += log(lambda) - log(Double(i))
    }
    below += exp(logTerm)
  }
  return max(0, 1 - below)
}
