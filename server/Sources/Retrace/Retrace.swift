// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; BSD-3-Clause (THIRD_PARTY_NOTICES.md).

public import Budget

public struct ObfuscatedFrame: Equatable, Sendable {
  public var className: String
  public var method: String
  public var line: Int?

  public init(className: String, method: String, line: Int?) {
    self.className = className
    self.method = method
    self.line = line
  }
}

public struct OriginalFrame: Equatable, Sendable {
  public var className: String
  public var method: String
  public var file: String
  public var line: Int?

  public init(className: String, method: String, file: String, line: Int?) {
    self.className = className
    self.method = method
    self.file = file
    self.line = line
  }
}

public enum Remapped: Equatable, Sendable {
  /// No mapping knows the frame's class: it stays as it is.
  case unknown
  /// Innermost first; none for an outline, a synthesized method or a frame a rewrite rule removes.
  case known([OriginalFrame])
}

/// The first mapping that knows the class wins.
public func originalClass(of className: String, in mappings: [Mapping], budget: inout WorkBudget)
  throws(TooMuchWork) -> String?
{
  let name = Array(className.utf8)
  for mapping in mappings {
    try budget.step()
    if let mapped = mapping.classes[name] {
      return String(decoding: mapped.original, as: UTF8.self)
    }
  }
  return nil
}

/// Remaps one exception's frames in turn, innermost first, so its caller can stop once it keeps enough of them: what
/// one frame leaves for the next (an outline's position, whether a rewrite rule may still apply) is kept here.
public struct Remapper {
  private let mappings: [Mapping]
  /// The thrown class's descriptor while rewrite rules apply: only the first frame that is no outline can be rewritten.
  private var rewritesWith: [UInt8]?
  private var outlinePositions: [Int?]

  /// `thrown` is the obfuscated class of the exception the frames were thrown with.
  public init(thrown: String?, using mappings: [Mapping], budget: inout WorkBudget)
    throws(TooMuchWork)
  {
    self.mappings = mappings
    if let thrown {
      rewritesWith = descriptor(
        ofClass: Array(
          (try originalClass(of: thrown, in: mappings, budget: &budget) ?? thrown).utf8))
    }
    outlinePositions = [Int?](repeating: nil, count: mappings.count)
  }

  public mutating func remap(_ frame: ObfuscatedFrame, budget: inout WorkBudget)
    throws(TooMuchWork) -> Remapped
  {
    try budget.step(1 + frame.className.utf8.count + frame.method.utf8.count)
    let lookup = Lookup(
      className: Array(frame.className.utf8), method: Array(frame.method.utf8),
      line: frame.line.flatMap { $0 > 0 ? $0 : nil })
    for (i, mapping) in mappings.enumerated() {
      try budget.step()
      switch try mapping.remap(
        lookup, rewritingFor: rewritesWith, outlinePosition: &outlinePositions[i],
        budget: &budget)
      {
      case .outline:
        return .known([])
      case .unknown:
        continue
      case .known(let frames):
        rewritesWith = nil
        // retrace leaves out a method the compiler synthesized
        return .known(frames.filter { !$0.isSynthesized }.map(\.original))
      }
    }
    rewritesWith = nil
    return .unknown
  }
}
