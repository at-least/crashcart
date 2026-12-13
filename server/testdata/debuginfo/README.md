# debuginfo's fixtures and reference answers

Each fixture is built from `src/` by the script beside its sources, with paths mapped to `/build/…` so that no file
holds the name of a machine or an account:

| fixture | built by | holds |
|---|---|---|
| `libnames.so` | `src/names/build-elf.sh` (clang and lld in a container) | an arm64 Android-style ELF library: C and C++ with DWARF 5, one unit without |
| `names.dSYM` | `src/names/build-macho.sh` (a Mac) | the same C and C++ as a universal dSYM, arm64 and x86_64 |
| `SwiftApp.dSYM` | `src/swift/build.sh` (a Mac) | a Swift executable's dSYM: Swift with DWARF and inlined calls, a module without, C called from Swift |
| `SwiftAppNoDebug` | `src/swift/build.sh` (a Mac) | the same executable built without debug info: the symbol table alone |
| `SwiftShapes.dSYM` | `src/swift-shapes/build.sh` (a Mac) | what the comparison with atos found in a Swift app: an `@Observable` class's macro closures with line rows and no subprogram, merged identical accessors under several symbols |
| `libnames-zlib.so`, `libnames-zstd.so` | `src/names/build-ndk.sh` (Linux, the Android SDK) | `libnames.so`'s sources built by the NDK's clang, the debug sections compressed with zlib and zstd |
| `relocated-<abi>.o` | `src/names/build-ndk.sh` | an object file of each NDK ABI (arm64, arm, x86, x86_64): debug sections that hold relocations |
| `libshapes-dwarf4.so`, `libshapes-dwarf5.so` | `src/shapes/build-ndk.sh` | what the comparison below found: ".." in a line table's directory under a relative and an absolute compilation directory, one body under several symbols, assembly with line rows and no subprogram |

What a test compares DebugInfo with is what the platform's own tool answered for the same file, written down by a script
and read by the server's DebugInfoTests, which need none of the tools:

| answers | written by | tool | read by |
|---|---|---|---|
| `llvm-symbolizer/*.txt` | `record-llvm-symbolizer.sh` (Linux, the Android SDK) | the NDK's `llvm-symbolizer`: raw names, files and lines at every address of each fixture's code | `lookupAnswersAsLLVMSymbolizerDoes` |
| `atos/*.txt` | `record-atos.sh` (a Mac) | Xcode's `atos -i`: demangled names, files and lines at the same addresses of the Mach-O fixtures | `lookupAnswersAsAtosDoes` |
| `c++filt.txt` | `record-cxxfilt.sh` (Linux) | GNU binutils' `c++filt`, the demangler of `addr2line -C`: every C++ name of the fixtures | `namesDemangleAsCxxfiltDoes` |

After a fixture is rebuilt, `record-llvm-symbolizer.sh` runs first: the other two read the addresses and names it wrote.
Where DebugInfo answers otherwise than a tool, server/Sources/ToolAnswers names the difference and why it stands.

`compare/` compares DebugInfo with the tools on a corpus kept outside the repository (server/SPEC.md, stage 4):
`build-elf.sh` builds NDK libraries, `record-elf.sh` records the NDK's llvm-symbolizer at each function's first,
middle and last address, and `compare.sh` runs `DebugInfoCompare`,
which judges each address with ToolAnswers, the one list of the tools' own differences the tests above use too. A
Mach-O corpus is a dSYM's DWARF file beside its atos answers (`<file>.atos.txt`, record-atos.sh's format), recorded on
a Mac.
