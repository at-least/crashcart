import CryptoKit
import Foundation
import VigilWire

/// vigil's last answer of the install's settings, kept in `settings`: the release it was given to and when, which say
/// whether `start` asks again.
struct KeptSettings: Codable, Equatable, Sendable {
  /// A day: `start` asks for settings answered longer ago than this.
  static let maxAge: TimeInterval = 24 * 60 * 60
  /// vigil's `rateHeldFor`, two days: a launch samples by no settings answered longer ago.
  static let rateHeldFor: TimeInterval = 2 * maxAge

  var settings: API.Settings
  /// When vigil answered, in milliseconds since 1970.
  var answeredAtMs: Int64
  var version: String
  var build: String

  /// Whether a launch of `version` and `build` at `now` asks vigil for its settings: once a day, and at the first
  /// launch of each release, so every install names each release it runs, which the deploy rule reads. An answer the
  /// clock puts in the future is due too: a clock once wrong ahead would otherwise keep the install from asking for
  /// days.
  func due(version: String, build: String, now: Date) -> Bool {
    let nowMs = milliseconds(now)
    return version != self.version || build != self.build || nowMs < answeredAtMs
      || nowMs - answeredAtMs > milliseconds(Self.maxAge)
  }

  /// Whether a launch at `now` may sample by these settings: vigil takes a rate for two days after it replaced it
  /// (`rateHeldFor`), so settings answered longer ago, or in the clock's future, are none, and the launch sends its
  /// problems alone at no rate vigil checks.
  func held(at now: Date) -> Bool {
    let nowMs = milliseconds(now)
    return nowMs >= answeredAtMs && nowMs - answeredAtMs <= milliseconds(Self.rateHeldFor)
  }

  private static func file(in dir: URL) -> URL { dir.appendingPathComponent("settings") }

  /// Deletes the kept settings: a new install id takes none of the id's before it.
  static func forget(in dir: URL) throws {
    let kept = file(in: dir)
    if FileManager.default.fileExists(atPath: kept.path) {
      try FileManager.default.removeItem(at: kept)
    }
  }

  /// The kept settings, or nil where none are: a file that cannot be read or decoded (cut by a kill, an older SDK's)
  /// is none, and the next answer replaces it.
  static func read(in dir: URL) -> KeptSettings? {
    guard let body = try? Data(contentsOf: file(in: dir)) else { return nil }
    return try? JSONDecoder().decode(KeptSettings.self, from: body)
  }

  /// Keeps `kept` whole (beside, then renamed): a kill leaves the one before.
  static func write(_ kept: KeptSettings, in dir: URL) throws {
    try OneRPCWire.encoder.encode(kept).write(to: file(in: dir), options: .atomic)
  }
}

/// How a launch sends, fixed at its start: an answer during it is taken from the next launch.
struct Sampling: Equatable, Sendable {
  var sampled: Bool
  var rate: Double
  var threshold: API.LogSeverity
  /// Each operation's time budget in milliseconds by name, nil where the launch samples by no settings: it times no
  /// operation against a budget, and its rate is no rate vigil set.
  var budgets: [String: Int64]?

  /// The launch's sampling at `now` by `kept`: an install with no settings it may sample by (`KeptSettings.held`)
  /// sends its problems alone, at the rate 1 and the threshold `error`, so a large app taking the SDK cannot flood
  /// vigil before it has answered once.
  static func of(installID: String, kept: KeptSettings?, now: Date) -> Sampling {
    guard let settings = kept.flatMap({ $0.held(at: now) ? $0.settings : nil }) else {
      return Sampling(sampled: false, rate: 1, threshold: .error, budgets: nil)
    }
    return Sampling(
      sampled: sampled(installID: installID, rate: settings.rate), rate: settings.rate,
      threshold: settings.threshold,
      // vigil names each operation once; were one named twice, the last is taken, as the Kotlin SDK takes it
      budgets: Dictionary(
        settings.budgets.map { ($0.operation, $0.milliseconds) },
        uniquingKeysWith: { _, last in last }))
  }

  /// Whether `installID` is in the sample at `rate`: its fraction is under it.
  static func sampled(installID: String, rate: Double) -> Bool {
    fraction(of: installID) < rate
  }

  /// Where `installID` falls in [0, 1): the first 8 bytes of the SHA-256 of its UTF-8, read big-endian and unsigned,
  /// over 2^64, as sdk/testdata's vectors have it: Python wrote them apart from either SDK, so an install is sampled by
  /// both SDKs or by neither.
  static func fraction(of installID: String) -> Double {
    let digest = SHA256.hash(data: Data(installID.utf8))
    let prefix = digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    // Double(UInt64) rounds once, to the nearest, as Python's and Kotlin's conversions do
    return Double(prefix) / 18_446_744_073_709_551_616.0
  }

  /// `rate` as an operation's `tracestate` writes it: the shortest decimal that reads back as it, in plain digits with
  /// no trailing zero (`1`, `0.5`, `0.0001`), where Swift's own text writes `1.0` and `1e-05`. sdk/testdata's vectors
  /// hold both SDKs to it.
  static func rateText(_ rate: Double) -> String {
    // the shortest decimal that reads back as the rate, perhaps with an exponent
    let shortest = rate.description.lowercased()
    let parts = shortest.split(separator: "e", maxSplits: 1)
    let exponent = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
    var mantissa = Substring(parts.first ?? "")
    let sign = mantissa.hasPrefix("-") ? "-" : ""
    mantissa = mantissa.drop { $0 == "-" }
    let halves = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    let whole = halves.first ?? ""
    let fraction = halves.count > 1 ? halves[1] : ""
    var digits = String(whole + fraction)
    var point = whole.count + exponent
    if point < 0 {
      digits = String(repeating: "0", count: -point) + digits
      point = 0
    }
    if point > digits.count {
      digits += String(repeating: "0", count: point - digits.count)
    }
    let integer = digits.prefix(point).drop { $0 == "0" }
    let decimals = digits.dropFirst(point).reversed().drop { $0 == "0" }.reversed()
    return sign + (integer.isEmpty ? "0" : String(integer))
      + (decimals.isEmpty ? "" : "." + String(decimals))
  }
}

extension API.LogSeverity {
  /// Its place among the severities, for "at or above the threshold". A word this SDK does not know ranks as `error`:
  /// as a threshold, every line ranking above it would send a logged error vigil refuses.
  var rank: Int {
    let known = API.LogSeverity.known
    return known.firstIndex(of: self) ?? known.firstIndex(of: .error) ?? known.count
  }
}

/// `date` in milliseconds since 1970, as vigil writes a time.
func milliseconds(_ date: Date) -> Int64 {
  milliseconds(date.timeIntervalSince1970)
}

/// `interval` in milliseconds, to the nearest.
func milliseconds(_ interval: TimeInterval) -> Int64 {
  Int64((interval * 1000).rounded())
}
