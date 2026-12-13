import DebugInfo
import Testing
import ToolAnswers

@Test func eachKnownDifferenceIsNamedAndNothingElseIs() throws {
  let library = try open(read("libshapes-dwarf5.so"), debugID: "")
  let object = try open(read("relocated-arm64.o"), debugID: "")
  let cases: [(got: [Location], want: [String], file: SymbolFile, judgement: Judgement)] = [
    (
      [Location(function: "f", path: "/a/b.c", line: 3)], ["f\t/a/./x/../b.c:3"], library,
      .known(reason: "a path's . and .. left as the debug info writes them")
    ),
    (
      [Location(function: "f", path: "<compiler-generated>", line: 0)],
      ["f\t/unit/<compiler-generated>:0"], library,
      .known(reason: "the unit's directory before a file that is no path (<compiler-generated>)")
    ),
    (
      [Location(function: "_ZN1AC1Ev", path: "a.cpp", line: 2)], ["_ZN1AC2Ev\ta.cpp:2"], library,
      .known(reason: "a constructor's or destructor's other name")
    ),
    (
      [Location(function: "alias_global", path: "a.c", line: 2)], ["shared_body\ta.c:2"], library,
      .known(reason: "another name of a body several symbols share")
    ),
    (
      [Location(function: "f", path: nil, line: nil)], ["f\tcrtbegin_so.c:0"], library,
      .known(reason: "the symbol table's source file of a function without debug info")
    ),
    ([], ["f\t??:0"], library, .known(reason: "padding after a function")),
    ([], ["??\ta.c:4"], object, .known(reason: "padding after an object file's function")),
    ([], ["??\ta.c:4"], library, .differs(kind: "no answer where the tool names a function")),
    (
      [], ["alias_global\t??:0"], library,
      .differs(kind: "no answer where the tool names a function")
    ),
    (
      [Location(function: "relative_entry", path: "a.c", line: 2)], ["absolute_entry\ta.c:2"],
      library, .differs(kind: "another function")
    ),
    (
      [Location(function: "f", path: "/a/b.c", line: 3)], ["f\t/a/c.c:3"], library,
      .differs(kind: "another file")
    ),
    (
      [Location(function: "f", path: "/a/b.c", line: 3)], ["f\t/a/b.c:4"], library,
      .differs(kind: "another line")
    ),
  ]
  // padding lies past a symbol; at one's first byte an empty answer is a miss
  let symbolStart = try #require(library.symbolAddress(named: "alias_global"))
  for (got, want, file, judgement) in cases {
    let offset = want == ["alias_global\t??:0"] ? symbolStart : 1
    #expect(
      judgeAgainstLLVMSymbolizer(got, want: want, at: offset, in: file) == judgement, "\(want)")
  }
  let atosCases: [(got: [Location], want: [String], judgement: Judgement)] = [
    (
      [Location(function: "f<int>(int)", path: "/a/b.cpp", line: 3)],
      ["int f<int>(int) (in App) (b.cpp:3)"], .known(reason: "a template function's return type")
    ),
    (
      [Location(function: "g()", path: "/a/b.swift", line: 3)],
      ["<deduplicated_symbol> (in App) + 4"],
      .known(reason: "a function the linker deduplicated, which atos calls <deduplicated_symbol>")
    ),
    (
      [Location(function: "g()", path: "/a/b.swift", line: 3)], ["h() (in App) (b.swift:3)"],
      .differs(kind: "another function")
    ),
    (
      [Location(function: "g()", path: "/a/b.swift", line: 3)],
      ["h() (in App) (b.swift:3)", "<deduplicated_symbol> (in App) + 4"],
      .differs(kind: "another number of inlined frames")
    ),
  ]
  for (got, want, judgement) in atosCases {
    #expect(try judgeAgainstAtos(got, want: want) == judgement, "\(want)")
  }
}
