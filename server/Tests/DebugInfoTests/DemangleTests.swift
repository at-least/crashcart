import Testing

@testable import DebugInfo

/// A frame's function leaves out a template function's return type, which c++filt prints.
@Test func namesDemangleAsCxxfiltDoes() throws {
  var body = try text("c++filt.txt")
  if body.hasSuffix("\n") {
    body.removeLast()
  }
  var compared = 0
  for line in body.split(separator: "\n", omittingEmptySubsequences: false) {
    guard !line.hasPrefix("#"), let arrow = line.firstRange(of: " ---> ") else {
      continue
    }
    let name = String(line[..<arrow.lowerBound])
    let want = String(line[arrow.upperBound...])
    compared += 1
    let got = demangleFunction(name, language: .unknown) ?? name
    let differsByReturnType = got.contains("<") && want.hasSuffix(" " + got)
    if !differsByReturnType { #expect(got == want, "\(name)") }
  }
  #expect(
    compared > 0,
    "server/testdata/debuginfo/c++filt.txt holds no answer: run server/testdata/debuginfo/record-cxxfilt.sh"
  )
}

/// No app that reports here holds Rust, so no Rust demangler is carried.
@Test(arguments: [Language.unknown, .rust])
func aRustNameIsNotDemangled(_ language: Language) {
  #expect(
    demangleFunction("_ZN4core3fmt5write17h0123456789abcdefE", language: language)
      == "core::fmt::write::h0123456789abcdef")
  #expect(demangleFunction("_RNvCs1234_7mycrate3foo", language: language) == nil)
}
