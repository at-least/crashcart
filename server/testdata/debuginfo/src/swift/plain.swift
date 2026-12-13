// compiled without -g: these are found only through the symbol table

public final class PlainBox<T> {
  public var value: T
  public init(_ value: T) { self.value = value }

  @inline(never)
  public func map<U>(_ transform: (T) throws -> U) rethrows -> PlainBox<U> {
    PlainBox<U>(try transform(value))
  }
}

public struct PlainPoint: Equatable {
  public var x: Int
  public var y: Int
  public init(x: Int, y: Int) { self.x = x; self.y = y }

  @inline(never)
  public static func + (lhs: PlainPoint, rhs: PlainPoint) -> PlainPoint {
    PlainPoint(x: lhs.x &+ rhs.x, y: lhs.y &+ rhs.y)
  }

  public subscript(index: Int) -> Int {
    @inline(never) get { index == 0 ? x : y }
  }
}

@inline(never)
public func plainCrash(_ values: [Int], at index: Int) -> Int {
  values[index]
}

@inline(never)
public func plainAsync(_ x: Int) async -> Int {
  await Task.yield()
  return x &* 3
}

public enum PlainState {
  case idle, running(Int)

  @inline(never)
  public func describe() -> String {
    switch self {
    case .idle: return "idle"
    case .running(let n): return "running \(n)"
    }
  }
}
