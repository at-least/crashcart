#!/bin/sh
# Builds names.dSYM, a fat (arm64 + x86_64) Mach-O dSYM, with Xcode's clang.
# Prints each slice's debug id; ../../names.dSYM is the dSYM's DWARF file
# (names.dSYM/Contents/Resources/DWARF/names), and LookupTests.swift names the ids.
set -eu
cd "$(dirname "$0")"
out=${1:?usage: build-macho.sh <out dir>}
mkdir -p "$out"
for arch in arm64 x86_64; do
  clang -arch $arch -O2 -c nodebug.c -o "$out/nodebug-$arch.o"
  clang -arch $arch -O2 -g -fdebug-prefix-map="$PWD"=/build/names -c main.c -o "$out/main-$arch.o"
  clang++ -arch $arch -std=c++17 -O2 -g -fdebug-prefix-map="$PWD"=/build/names -DSTD_NS=__1 -c names.cpp -o "$out/names-$arch.o"
  clang++ -arch $arch "$out/main-$arch.o" "$out/names-$arch.o" "$out/nodebug-$arch.o" -o "$out/names-$arch"
done
lipo -create "$out/names-arm64" "$out/names-x86_64" -output "$out/names"
dsymutil "$out/names" -o "$out/names.dSYM"
dwarfdump --uuid "$out/names.dSYM"
