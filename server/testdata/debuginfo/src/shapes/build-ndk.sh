#!/bin/sh
# Builds, with the Android NDK's clang and lld, libshapes-dwarf4.so and libshapes-dwarf5.so: the shapes the comparison
# with llvm-symbolizer found (server/testdata/debuginfo/compare): a ".." in a line table's directory under a relative
# and an absolute compilation directory, one body under several symbols, and assembly with line rows and no
# subprogram. Run on Linux:
#   src/shapes/build-ndk.sh <out dir>
set -eu
out=$(cd "$1" && pwd)
cd "$(dirname "$0")"
ndk=29.0.14206865
bin=${ANDROID_HOME:?the Android SDK}/ndk/$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for dwarf in 4 5; do
  cc="$bin/clang --target=aarch64-linux-android24 -fPIC -O0 -g -gdwarf-$dwarf"
  $cc -fdebug-compilation-dir=build/shapes -c relative.c -o "$tmp/relative.o"
  $cc -fdebug-compilation-dir=/build/shapes -fdebug-prefix-map="$PWD/inc"=/build/include -I"$PWD/inc/../inc" \
    -c absolute.c -o "$tmp/absolute.o"
  $cc -fdebug-compilation-dir=/build/shapes -c aliases.c -o "$tmp/aliases.o"
  $cc -fdebug-compilation-dir=/build/shapes -c lines.S -o "$tmp/lines.o"
  "$bin/clang" --target=aarch64-linux-android24 -fuse-ld=lld -shared -nostdlib -Wl,--build-id=sha1 \
    "$tmp/relative.o" "$tmp/absolute.o" "$tmp/aliases.o" "$tmp/lines.o" -o "$out/libshapes-dwarf$dwarf.so"
done
