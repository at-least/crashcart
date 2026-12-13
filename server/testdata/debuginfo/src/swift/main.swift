import Dispatch
import ObjectiveC
import Plain

// Each declaration below is a kind of frame Swift apps crash in.

protocol Shape {
  func area() -> Double
  var name: String { get }
}

extension Shape {
  @inline(never)
  func describe() -> String { "\(name): \(area())" }
}

struct Square: Shape {
  var side: Double
  @inline(never)
  func area() -> Double { side * side }
  var name: String { "square" }
}

final class Counter {
  private(set) var count = 0
  var limit: Int = 10 {
    willSet { precondition(newValue >= 0, "negative limit") }
    didSet { if count > limit { count = limit } }
  }
  var doubled: Int {
    @inline(never) get { count * 2 }
    @inline(never) set { count = newValue / 2 }
  }
  private var storage: [String: Int] = [:]

  init(start: Int) { count = start }
  convenience init?(text: String) {
    guard let n = Int(text) else { return nil }
    self.init(start: n)
  }
  deinit { sink = count }

  @inline(never)
  func increment(by amount: Int) -> Int {
    count += amount
    return count
  }

  subscript(key: String) -> Int {
    @inline(never) get { storage[key]! }
    set { storage[key] = newValue }
  }

  @inline(never)
  static func make(_ n: Int) -> Counter { Counter(start: n) }

  @inline(never)
  class func shared() -> Int { 42 }
}

enum Command {
  case push(Int)
  case pop
  case clear

  @inline(never)
  mutating func apply(to stack: inout [Int]) -> Int {
    switch self {
    case .push(let n):
      stack.append(n)
      return n
    case .pop:
      return stack.removeLast()
    case .clear:
      stack.removeAll()
      self = .pop
      return 0
    }
  }
}

struct Matrix<Element: Numeric> {
  var rows: [[Element]]

  @inline(never)
  func element(_ r: Int, _ c: Int) -> Element { rows[r][c] }

  @inline(never)
  func sum() -> Element { rows.reduce(0) { $0 + $1.reduce(0, +) } }
}

@inline(never)
func largest<T: Comparable>(_ values: [T]) -> T {
  values.max()!
}

struct Vector: Equatable {
  var x: Int, y: Int
  @inline(never)
  static func * (lhs: Vector, rhs: Int) -> Vector { Vector(x: lhs.x * rhs, y: lhs.y * rhs) }
  @inline(never)
  static prefix func - (v: Vector) -> Vector { Vector(x: -v.x, y: -v.y) }
}

@inline(__always)
func checkedIndex(_ i: Int, _ count: Int) -> Int {
  precondition(i < count, "index out of range")
  return i
}

@inline(never)
func pick(_ values: [Int], _ i: Int) -> Int {
  values[checkedIndex(i, values.count)]
}

@inline(never)
func nestedClosures(_ values: [Int]) -> [Int] {
  values.map { outer in
    values.filter { inner in
      precondition(inner != 13, "unlucky")
      return inner < outer
    }.count
  }
}

nonisolated(unsafe) var handlers: [() -> Int] = []

@inline(never)
func register(_ n: Int, _ counter: Counter) {
  handlers.append {
    counter.increment(by: n)
  }
}

@inline(never)
func compute(_ x: Int) async throws -> Int {
  try await Task.sleep(nanoseconds: 1)
  let y = await plainAsync(x)
  if y < 0 { throw AppError.negative(y) }
  return y + x
}

@inline(never)
func continuation(_ x: Int) async -> Int {
  await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
    DispatchQueue.global().async {
      cont.resume(returning: x * 2)
    }
  }
}

@inline(never)
func callC(_ a: Int32, _ b: Int32) -> Int32 {
  c_divide(a, b)
}

@inline(never)
func callBack(_ x: Int32) -> Int32 {
  c_apply({ v in v == 3 ? Int32(truncatingIfNeeded: Int(v) / Int(sink)) : v }, x)
}

@inline(never)
func partial(_ counter: Counter) -> (Int) -> Int {
  counter.increment(by:)
}

@inline(never)
func throwing(_ s: String) throws -> Int {
  guard let n = Int(s) else { throw AppError.notANumber(s) }
  return n
}

nonisolated(unsafe) var sink = 0

enum AppError: Error {
  case negative(Int)
  case notANumber(String)
}

@inline(never)
func run() async throws {
  let shapes: [any Shape] = [Square(side: 2)]
  for s in shapes { sink += s.describe().count }
  let counter = Counter(start: 1)
  counter.limit = 5
  counter.doubled = 8
  counter["a"] = 1
  sink += counter["a"] + counter.doubled + Counter.make(2).count + Counter.shared()
  sink += Counter(text: "3")?.count ?? 0
  var stack: [Int] = []
  var cmd = Command.push(1)
  sink += cmd.apply(to: &stack)
  sink += Matrix(rows: [[1, 2], [3, 4]]).sum() + Matrix(rows: [[1.5]]).element(0, 0).exponent
  sink += largest([3, 1, 2]) + largest(["b", "a"]).count
  sink += (-(Vector(x: 1, y: 2) * 3)).x
  sink += pick([1, 2, 3], 1)
  sink += nestedClosures([1, 2, 3]).count
  register(2, counter)
  sink += handlers.map { $0() }.reduce(0, +)
  sink += try await compute(1)
  sink += await continuation(2)
  let bridge = Bridge()
  sink += (bridge.perform(#selector(Bridge.handle(_:)), with: 1) == nil) ? 0 : 1
  sink += Int(callC(10, 2)) + Int(callBack(4))
  sink += partial(counter)(1)
  sink += try throwing("5")
  sink += PlainBox(1).map { $0 + 1 }.value + (PlainPoint(x: 1, y: 2) + PlainPoint(x: 3, y: 4))[1]
  sink += plainCrash([1], at: 0) + PlainState.running(1).describe().count
}

try await run()
print(sink)
