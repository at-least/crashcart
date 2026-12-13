#!/bin/sh
# Builds two thin arm64 macOS binaries with Xcode's swiftc and clang and
# prints their debug ids; ../../SwiftApp.dSYM is the first one's DWARF file
# and LookupTests.swift names the ids.
#   SwiftApp.dSYM: main.swift and bridge.swift with -g (DWARF), plain.swift
#     without (symbol table only), and shim.c, the C that Swift calls into.
#   SwiftAppNoDebug: the same sources, none with -g; the executable itself is
#     the symbol file, so every name comes from the symbol table.
# -no-clang-module-breadcrumbs keeps dsymutil from copying the DWARF of every
# imported clang module into the dSYM (1.6 MB instead of 100 KB); those units
# hold types only, no functions.
set -eu
cd "$(dirname "$0")"
out=${1:?usage: build.sh <out dir>}
mkdir -p "$out"
# absolute, as the compiler writes it into the DWARF, so the prefix map below matches
out=$(cd "$out" && pwd -P)
target=arm64-apple-macos14
clang -target $target -O2 -g -fdebug-prefix-map="$PWD"=/build/swift -c shim.c -o "$out/shim.o"
swiftc -target $target -O -parse-as-library -module-name Plain -emit-module -emit-module-path "$out/Plain.swiftmodule" \
  -c plain.swift -o "$out/plain.o"
# the DWARF names Plain.swiftmodule and the bridging header's precompiled copy
# by path: the copy is written to the out dir, not a temporary directory of
# the account, and the out dir is mapped like the sources
swiftc -target $target -O -g -Xfrontend -no-clang-module-breadcrumbs -debug-prefix-map "$PWD"=/build/swift \
  -debug-prefix-map "$out"=/build/out -pch-output-dir "$out" \
  -module-name SwiftApp -I "$out" -import-objc-header shim.h -wmo -c main.swift bridge.swift -o "$out/main.o"
swiftc -target $target "$out/main.o" "$out/plain.o" "$out/shim.o" -o "$out/SwiftApp"
dsymutil "$out/SwiftApp" -o "$out/SwiftApp.dSYM"
dwarfdump --uuid "$out/SwiftApp.dSYM"

clang -target $target -O2 -c shim.c -o "$out/shim-nodebug.o"
swiftc -target $target -O -module-name SwiftApp -I "$out" -import-objc-header shim.h -wmo \
  -c main.swift bridge.swift -o "$out/main-nodebug.o"
swiftc -target $target "$out/main-nodebug.o" "$out/plain.o" "$out/shim-nodebug.o" -o "$out/SwiftAppNoDebug"
dwarfdump --uuid "$out/SwiftAppNoDebug"
