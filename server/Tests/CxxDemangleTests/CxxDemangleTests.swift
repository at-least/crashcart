// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

import Foundation
import Testing

@testable import CxxDemangle

private let testdata = URL(filePath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent().appending(path: "testdata")

private func demangled(_ name: String, includingReturnType: Bool = true) -> Result<
  String, DemangleError
> {
  Result { () throws(DemangleError) -> String in
    try demangle(name, includingReturnType: includingReturnType)
  }
}

@Test func aTreePrintsAsItsDemangledName() throws {
  var tree = Tree()
  let s = try tree.add(.name("s"))
  let c = try tree.add(.name("C"))
  let qualified = try tree.add(.qualified(scope: s, name: c, isLocal: false))
  #expect(try tree.description(of: qualified) == "s::C")
  let v = try tree.add(.name("v"))
  let int = try tree.add(.builtin("int"))
  let typed = try tree.add(.typed(name: v, type: int))
  #expect(try tree.description(of: typed) == "int v")
}

@Test func theGoPackagesNamesDemangleAsThere() {
  for c in demanglerCases {
    #expect(demangled(c.input) == .success(c.want), "\(c.input)")
  }
}

@Test func aNameThatDoesNotParseSaysWhyAndWhere() {
  for c in failureCases {
    guard case .failure(.malformed(let reason, let offset)) = demangled(c.input) else {
      Issue.record(
        "demangle(\(c.input)) = \(demangled(c.input)), want \"\(c.error)\" at \(c.offset)")
      continue
    }
    #expect(
      reason.contains(c.error),
      "demangle(\(c.input)) failed with \"\(reason)\", want \"\(c.error)\"")
    #expect(
      offset == c.offset,
      "demangle(\(c.input)) failed at \(String(describing: offset)), want \(c.offset)")
  }
}

private let expectedExceptions: Set<String> = [
  // The standard demangler picks the wrong template for a reference to a substitution of a template parameter.
  "_ZN3mdr16in_cached_threadIRZNK4cudr6GPUSet17parallel_for_eachIZN5tns3d20shape_representation7compute7GPUImpl7executeERKNS_1AINS_7ptr_refIKjEELl3ELl3ENS_8c_strideILl1ELl0EEEEERKNS8_INS9_IjEELl4ELl1ESD_EEEUliRKNS1_7ContextERNS7_5StateEE_JSt6vectorISO_SaISO_EEEEEvOT_DpRT0_EUlSP_E_JSt17reference_wrapperISO_EEEENS_12ScopedFutureIDTclfp_spcl7forwardISW_Efp0_EEEEESV_DpOSW_",
  "_ZNSt9_Any_data9_M_accessIPZN3sel8Selector6SetObjI3FooJPKcMS4_FviEEEEvRT_DpT0_EUlvE_EESA_v",
  "_ZNSt9_Any_data9_M_accessIPZN13ThreadManager7newTaskIRSt5_BindIFSt7_Mem_fnIM5DiaryFivEEPS5_EEIEEESt6futureINSt9result_ofIFT_DpT0_EE4typeEEOSF_DpOSG_EUlvE_EERSF_v",
  "_ZNSt9_Any_data9_M_accessIPZN6cereal18polymorphic_detail15getInputBindingINS1_16JSONInputArchiveEEENS1_6detail15InputBindingMapIT_E11SerializersERS7_jEUlPvRSt10unique_ptrIvNS5_12EmptyDeleterIvEEEE0_EESA_v",
  "_ZNSt9_Any_data9_M_accessIPZ4postISt8functionIFvvEEEvOT_EUlvE_EERS5_v",
  "_ZNSt9_Any_data9_M_accessIPZN13ThreadManager10futureTaskISt5_BindIFSt7_Mem_fnIM6RunnerFvvEEPS5_EEEEvOT_EUlvE_EERSC_v",

  // The standard demangler reads this argument as a lambda auto, not a template argument.
  "_Z7forwardIZ3FoovEUlPA5_T_E1_EOS0_RS0_",

  // Recursion is handled differently, accepting names the standard demangler refuses.
  "_Z1KMMMMMMMMMMMMMMMA_xooooooooooooooo",
  "_ZdvMMMMMMMMMMMMMrrrrA_DTdvfp_fp_Eededilfdfdfdfd",
  "_Z1MA_aMMMMA_MMA_MMMMMMMMSt1MS_o11T0000000000t2M0oooozoooo",

  // The standard demangler mishandles an inheriting constructor.
  "_ZN1DCI11BEi",

  // Template arguments in a constraint are not demangled: LLVM's names refer to templates that seem not to exist.
  "_Z1fIiQ1CIT_EEvv",
  "_Z1fIiEvvQ1CIT_E",
]

private struct ExpectedTest {
  let line: Int
  let input: String
  let expect: String
}

private func readExpected() throws -> [ExpectedTest] {
  let text = try String(
    contentsOf: testdata.appending(path: "cxxdemangle/demangle-expected"), encoding: .utf8)
  var lines = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
    .makeIterator()
  func next() -> (Int, String)? {
    while let (i, line) = lines.next() {
      if !line.hasPrefix("#") {
        return (i + 1, String(line))
      }
    }
    return nil
  }
  var tests: [ExpectedTest] = []
  while let (_, format) = next() {
    guard let (line, input) = next(), let (_, expect) = next() else {
      // the file ends in a newline, which split reads as one empty line more
      break
    }
    var skip = false
    var noParams = false
    if format.hasPrefix("-") {
      for arg in format.split(separator: " ") {
        switch arg {
        case "--format=gnu-v3":
          break
        case "--format=auto":
          skip = skip || !input.hasPrefix("_Z")
        case "--no-params":
          noParams = true
        default:
          skip = true
        }
      }
    }
    if noParams {
      _ = next()
    }
    // Type names in the testsuite demangle only with DMGL_TYPES, which demangle does not take.
    if skip || !(input.hasPrefix("_Z") || input.hasPrefix("_GLOBAL_")) {
      continue
    }
    tests.append(ExpectedTest(line: line, input: input, expect: expect))
  }
  return tests
}

@Test func libibertysNamesDemangleAsThereButForTheGoPackagesExceptions() throws {
  let tests = try readExpected()
  try #require(
    tests.count == 336, "demangle-expected holds \(tests.count) tests the Go package runs, want 336"
  )
  for t in tests {
    let exception = expectedExceptions.contains(t.input)
    let s: String
    switch demangled(t.input) {
    case .success(let got):
      s = got
    case .failure(.notMangledName):
      s = t.input
    case .failure(let error):
      if !exception {
        #expect(
          t.input == t.expect,
          "demangle-expected:\(t.line): \(t.input) failed: \(error), want \(t.expect)")
      }
      continue
    }
    if exception {
      #expect(
        s != t.expect,
        "demangle-expected:\(t.line): \(t.input) is listed as an exception and demangles as there")
    } else {
      #expect(s == t.expect, "demangle-expected:\(t.line): \(t.input)")
    }
  }
}

private struct MalformedCases: Error {
  let offset: Int
}

private func readLLVMCaseInputs() throws -> [String] {
  let bytes = Array(
    try Data(contentsOf: testdata.appending(path: "cxxdemangle/DemangleTestCases.inc")))
  var i = 0
  func unquoted() -> UInt8? {
    while i < bytes.count {
      let b = bytes[i]
      i += 1
      if b == UInt8(ascii: "/") {
        while i < bytes.count && bytes[i] != UInt8(ascii: "\n") {
          i += 1
        }
      } else if b != UInt8(ascii: " ") && b != UInt8(ascii: "\t") && b != UInt8(ascii: "\n") {
        return b
      }
    }
    return nil
  }
  func string() -> [UInt8] {
    var s: [UInt8] = []
    while i < bytes.count && bytes[i] != UInt8(ascii: "\"") {
      var b = bytes[i]
      i += 1
      if b == UInt8(ascii: "\\") {
        b = bytes[i]
        i += 1
        switch Unicode.Scalar(b) {
        case "t":
          b = UInt8(ascii: "\t")
        case "0"..."7":
          var value = b - UInt8(ascii: "0")
          while i < bytes.count, case "0"..."7" = Unicode.Scalar(bytes[i]) {
            value = value &* 8 &+ (bytes[i] - UInt8(ascii: "0"))
            i += 1
          }
          b = value
        default:
          break
        }
      }
      s.append(b)
    }
    i += 1
    return s
  }
  func strings(until end: UInt8) throws -> [UInt8] {
    var s: [UInt8] = []
    while true {
      let b = unquoted()
      if b == end {
        return s
      }
      guard b == UInt8(ascii: "\"") else {
        throw MalformedCases(offset: i)
      }
      s += string()
    }
  }
  var inputs: [String] = []
  while let b = unquoted() {
    guard b == UInt8(ascii: "{") else {
      throw MalformedCases(offset: i)
    }
    inputs.append(String(decoding: try strings(until: UInt8(ascii: ",")), as: UTF8.self))
    _ = try strings(until: UInt8(ascii: "}"))
    guard unquoted() == UInt8(ascii: ",") else {
      throw MalformedCases(offset: i)
    }
  }
  return inputs
}

@Test func everySeedOfTheGoPackagesFuzzTestDemanglesOrFails() throws {
  var seeds =
    demanglerCases.map(\.input) + failureCases.map(\.input) + (try readExpected()).map(\.input)
  for input in try readLLVMCaseInputs() {
    // demangle strips no extra underscore and reads no plain type.
    let name =
      input.hasPrefix("__Z") || input.hasPrefix("____Z") ? String(input.dropFirst()) : input
    if name.hasPrefix("_") {
      seeds.append(name)
    }
  }
  try #require(seeds.count == 30_336, "\(seeds.count) seeds, want the Go package's 30336")
  var answered = 0
  for seed in seeds where (try? demangle(seed)) != nil {
    answered += 1
  }
  #expect(answered == 30_280, "\(answered) of \(seeds.count) seeds demangled")
}

@Test func theFixturesNamesDemangleAsCxxfiltDoes() throws {
  let text = try String(
    contentsOf: testdata.appending(path: "debuginfo/c++filt.txt"),
    encoding: .utf8)
  var compared = 0
  for line in text.split(separator: "\n") where !line.hasPrefix("#") {
    guard let arrow = line.range(of: " ---> ") else {
      continue
    }
    let name = String(line[..<arrow.lowerBound])
    let want = String(line[arrow.upperBound...])
    compared += 1
    let got = (try? demangle(name, includingReturnType: false)) ?? name
    // c++filt prints a template function's return type before it
    let differsByReturnType = got.contains("<") && want.hasSuffix(" " + got)
    if !differsByReturnType { #expect(got == want, "\(name)") }
  }
  try #require(
    compared > 0, "c++filt.txt holds no answer: run server/testdata/debuginfo/record-cxxfilt.sh")
}

@Test func aRustNameIsNotDemangled() {
  #expect(
    demangled("_ZN4core3fmt5write17h0123456789abcdefE")
      == .success("core::fmt::write::h0123456789abcdef"))
  #expect(demangled("_RNvCs1234_7mycrate3foo") == .failure(.notMangledName))
}

// A String cannot hold a byte that forms no UTF-8 character, so it becomes U+FFFD.
@Test func aCharacterArraysBytesAreDecodedAsUTF8Whole() {
  #expect(
    demangled("_Z1fIXtl5HellotlA6_cLc240ELc159ELc152ELc138ELc33EEEEEvv")
      == .success("void f<Hello{\"\u{1F60A}!\"}>()"))
  #expect(
    demangled("_Z1fIXtl5HellotlA6_cLc72ELc101ELc185ELc111ELc33EEEEEvv")
      == .success("void f<Hello{\"He\u{FFFD}o!\"}>()"))
}

@Test func aCastOperatorsTemplateParameterNamesItsTemplate() throws {
  #expect(demangled("_ZN1n1CcvNS_1DIT_EEI1EEEv") == .success("n::C::operator n::D<E><E>()"))
}

@Test func aFunctionsReturnTypeIsLeftOutOnlyWhenAsked() {
  #expect(demangled("_ZN3app5twiceIiEET_S1_") == .success("int app::twice<int>(int)"))
  #expect(
    demangled("_ZN3app5twiceIiEET_S1_", includingReturnType: false)
      == .success("app::twice<int>(int)"))
  // under a method's qualifiers, a clone suffix and an enable_if
  #expect(
    demangled("_ZNK3app1A5twiceIiEET_T_", includingReturnType: false)
      == .success("app::A::twice<int>(int) const"))
  #expect(
    demangled("_ZN3app5twiceIiEET_T_.isra.0", includingReturnType: false)
      == .success("app::twice<int>(int) [clone .isra.0]"))
  #expect(
    demangled("_Z1fIiEUa9enable_ifIXLi1EEET_S0_", includingReturnType: false)
      == .success("f<int>(int) [enable_if:1]"))
}

@Test func aGlobalConstructorsKeyThatIsNoMangledNameIsPrintedAsItStands() {
  #expect(demangled("_GLOBAL__I_main.cpp") == .success("global constructors keyed to main.cpp"))
  #expect(demangled("_GLOBAL_.D_x.cc") == .success("global destructors keyed to x.cc"))
  #expect(demangled("_GLOBAL__I__Z2fnv") == .success("global constructors keyed to fn()"))
}

@Test func aCastOperatorAFriendOfAModulesClassDemangles() {
  #expect(demangled("_ZN1AW1MFcv1BEv") == .success("A::operator B@M[friend]()"))
}

/// A cast's template parameter that its template arguments cannot reach (inside a lambda's parameters, or a function
/// type's exception specification) is refused, never left for the printer to crash on.
@Test func aCastsTemplateParameterNothingBindsIsRefused() {
  for name in ["_ZcvUlT_E_IiEv", "_ZcvDwT_Eiv", "_ZcvDOT_Eiv", "_ZcvDwT_EFvvEv"] {
    guard case .failure(.malformed) = demangled(name) else {
      Issue.record("\(name) demangled as \(demangled(name)), want a malformed name")
      continue
    }
  }
  #expect(demangled("_ZcvDwT_EiIiEv") == .success("operator int throw(int)<int>()"))
}

@Test func aQualifierAddedToOneTypeLeavesAnotherThatSharesItsNode() {
  #expect(
    demangled("_Z1fIJiViEEvDpKT_")
      == .success("void f<int, int volatile>(int const, int const volatile)"))
  #expect(demangled("_Z1fPFvvREPKS_") == .success("f(void (*)() &, void (*)() const &)"))
}

@Test func aCharacterArrayOfANegativeValueIsNoString() {
  #expect(demangled("_Z1fIXtlA2_cLc-1EEEEvv") == .success("void f<char [2]{(char)-1}>()"))
}

/// Each parameter is B of a copy of the one before twice: a template parameter in it makes each substitution a copy.
private func copying(_ steps: Int) -> String {
  func seqID(_ n: Int) -> String {
    n == 0 ? "" : String(n - 1, radix: 36).uppercased()
  }
  return "_Z1fIiEv1BIT_T_E"
    + (0..<steps).map { "S0_IS\(seqID(4 + $0))_S\(seqID(4 + $0))_E" }.joined()
}

@Test func aNameWhoseCopiesPassTheTreesBoundIsTooLarge() {
  #expect(demangled(copying(8)) != .failure(.tooLarge))
  #expect(demangled(copying(16)) == .failure(.tooLarge))
  // 2^30 nodes unbounded
  #expect(demangled(copying(28)) == .failure(.tooLarge))
}

/// A cast's template arguments with no second set after them are read again by the prefix, the nodes of the first
/// reading kept: each level reads the one inside it twice, about 6 * 2^levels nodes.
private func castArgumentsReadTwice(_ levels: Int) -> String {
  "_ZTVN1ACI1" + String(repeating: "N1AcvT_I", count: levels) + "i"
    + String(repeating: "EE", count: levels) + "E"
}

@Test func aNameWhoseCastArgumentsAreReadAgainPastTheTreesBoundIsTooLarge() {
  #expect(demangled(castArgumentsReadTwice(8)) == .success("vtable for A::A"))
  #expect(demangled(castArgumentsReadTwice(14)) == .failure(.tooLarge))
  // 1.6 * 10^9 nodes unbounded
  #expect(demangled(castArgumentsReadTwice(28)) == .failure(.tooLarge))
}

private func demangledOnThePool(_ name: String) async -> Result<String, DemangleError> {
  await Task.detached { demangled(name) }.value
}

@Test func aNamePastItsDepthIsTooDeep() async {
  let pointers = { (n: Int) in "_Z1f" + String(repeating: "P", count: n) + "i" }
  #expect(
    await demangledOnThePool(pointers(maxDepth - 3))
      == .success("f(int" + String(repeating: "*", count: maxDepth - 3) + ")"))
  #expect(await demangledOnThePool(pointers(maxDepth - 2)) == .failure(.tooDeep))

  let scopes = { (n: Int) in "_ZN" + String(repeating: "1a", count: n) + "E" }
  #expect(
    await demangledOnThePool(scopes(maxDepth))
      == .success(Array(repeating: "a", count: maxDepth).joined(separator: "::")))
  #expect(await demangledOnThePool(scopes(maxDepth + 1)) == .failure(.tooDeep))

  let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ")
  var name = "_Z1fPi"
  for i in 0..<240 {
    var id = ""
    if i > 0 {
      var n = i - 1
      repeat {
        id = String(digits[n % 36]) + id
        n /= 36
      } while n > 0
    }
    name += "PS\(id)_"
  }
  let parameters = (1...241).map { "int" + String(repeating: "*", count: $0) }
  #expect(await demangledOnThePool(name) == .success("f(\(parameters.joined(separator: ", ")))"))
}

@Test func aNamePastItsLengthIsTooLong() {
  let identifier = String(repeating: "a", count: maxNameBytes - 6)
  let atBound = "_Z\(identifier.count)" + identifier
  #expect(atBound.utf8.count == maxNameBytes)
  #expect(demangled(atBound) == .success(identifier))
  #expect(demangled(atBound + "v") == .failure(.tooLong))
}

/// Each parameter is B of the one before twice, so the printed name doubles with each.
private func doubling(_ steps: Int) -> String {
  func seqID(_ n: Int) -> String {
    n == 0 ? "" : String(n - 1, radix: 36).uppercased()
  }
  // S_ is B, S0_ is B<int, int>, and each parameter after is the next substitution
  return "_Z1f1BIiiE" + (1...steps).map { "S_IS\(seqID($0))_S\(seqID($0))_E" }.joined()
}

@Test func aNameThatPrintsPastItsBoundIsTooLong() {
  #expect(
    demangled(doubling(2))
      == .success(
        "f(B<int, int>, B<B<int, int>, B<int, int> >, B<B<B<int, int>, B<int, int> >, B<B<int, int>, B<int, int> > >)"
      ))
  #expect(demangled(doubling(20)) == .failure(.printsTooLong))
  // the bound is checked before each node, so the last one may not pass it
  let identifier = String(repeating: "a", count: 4_000)
  #expect(
    demangled("_Z1f4000" + identifier + String(repeating: "S_", count: 16))
      == .failure(.printsTooLong))
}

private func pointers(_ levels: Int, in tree: inout Tree) throws -> NodeID {
  var id = try tree.add(.builtin("int"))
  for _ in 1..<levels {
    id = try tree.add(.pointer(id))
  }
  return id
}

/// A tree takes `maxNodes` nodes and no more.
@Test func aTreeHoldsMaxNodesAndRefusesTheNext() throws {
  var tree = Tree()
  for _ in 0..<maxNodes {
    _ = try tree.add(.name("filler"))
  }
  #expect(throws: DemangleError.tooLarge) { try tree.add(.name("filler")) }
}

/// The bound holds at every node made: a rewrite entered below it whose copies, made on its way back out, would pass it
/// is refused.
@Test func aRewriteWhoseCopiesPassTheBoundIsRefused() throws {
  var tree = Tree()
  let chain = try pointers(100, in: &tree)
  // 10 below the bound: the rewrite's 100 copies, one a level, pass it
  for _ in 0..<(maxNodes - 100 - 10) {
    _ = try tree.add(.name("filler"))
  }
  let keep = { (_: NodeID, _: Tree) -> Bool in false }
  let longForInt = { (id: NodeID, tree: inout Tree, _: Int) throws(DemangleError) -> NodeID? in
    tree.isBuiltin(id, named: "int") ? try tree.add(.builtin("long")) : nil
  }
  #expect(throws: DemangleError.tooLarge) {
    try tree.rewrite(chain, depth: 0, skip: keep, replace: longForInt)
  }
}

@Test func aTreePastItsDepthIsTooDeepEverywhere() throws {
  var tree = Tree()
  let atBound = try pointers(maxDepth, in: &tree)
  let past = try pointers(maxDepth + 1, in: &tree)

  #expect(try tree.description(of: atBound) == "int" + String(repeating: "*", count: maxDepth - 1))
  #expect(throws: DemangleError.tooDeep) { try tree.description(of: past) }

  let keep = { (_: NodeID, _: Tree) -> Bool in false }
  let changeNothing = { (_: NodeID, _: inout Tree, _: Int) throws(DemangleError) -> NodeID? in nil }
  #expect(try tree.rewrite(atBound, depth: 0, skip: keep, replace: changeNothing) == nil)
  #expect(throws: DemangleError.tooDeep) {
    try tree.rewrite(past, depth: 0, skip: keep, replace: changeNothing)
  }

  let visitAll = { (_: NodeID, _: inout Tree, _: Int) throws(DemangleError) -> Bool in true }
  #expect(throws: Never.self) { try tree.traverse(atBound, depth: 0, visitAll) }
  #expect(throws: DemangleError.tooDeep) { try tree.traverse(past, depth: 0, visitAll) }
}

@Test func nestedTemplatesPastTheParsersDepthAreTooDeep() async {
  let nested = { (n: Int) in
    "_Z1fI" + String(repeating: "1AI", count: n) + "i" + String(repeating: "E", count: n) + "Ev"
  }
  #expect(await demangledOnThePool(nested(maxDepth / 4)) != .failure(.tooDeep))
  #expect(await demangledOnThePool(nested(maxDepth / 2)) == .failure(.tooDeep))
}

private func demangled(_ name: String, onAStackOf bytes: Int) async -> Result<
  String, DemangleError
> {
  await withCheckedContinuation { continuation in
    let thread = Thread { continuation.resume(returning: demangled(name)) }
    thread.stackSize = bytes
    thread.start()
  }
}

/// The deepest name of each kind that recurses, which a crash on the small stack would end the run on.
@Test func theDeepestNamesDemangleOnA384KiBStack() async {
  let repeated = { (s: String, n: Int) in String(repeating: s, count: n) }
  var local = "1fv"
  for _ in 0..<84 {
    local = "Z" + local + "E1gv"
  }
  let deepest = [
    "_Z1f" + repeated("A1_", 253) + "i",
    "_Z1f" + repeated("P", 253) + "i",
    "_Z1f" + repeated("PF", 126) + "i" + repeated("vE", 126),
    "_Z1f" + repeated("Dp", 253) + "i",
    "_Z1fIX" + repeated("ng", 251) + "Li1EEEvv",
    "_Z1fI" + repeated("1AI", 84) + "i" + repeated("E", 84) + "Evv",
    "_Z" + local,
  ]
  for name in deepest {
    let got = await demangled(name, onAStackOf: 384 << 10)
    #expect(got != .failure(.tooDeep), "\(name.prefix(24))…")
    #expect((try? got.get()) != nil, "\(name.prefix(24))…: \(got)")
  }
}

@Test func nestedTemplateParameterPacksPastTheParsersDepthAreTooDeep() async {
  let packs = { (n: Int) in "_Z1fI" + String(repeating: "Tp", count: n) + "TyiEvv" }
  #expect(await demangledOnThePool(packs(2)) == .success("void f<int>()"))
  #expect(await demangled(packs(4000), onAStackOf: 384 << 10) == .failure(.tooDeep))
}
