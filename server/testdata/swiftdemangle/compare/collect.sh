#!/bin/sh
# Writes <corpus dir>/names.txt: every Swift symbol (a name starting $s, $S, $e or _ before one) defined in the
# toolchain's own libraries and programs and in each further binary named, sorted and unique. Run on Linux:
#   server/testdata/swiftdemangle/compare/collect.sh <corpus dir> [<ELF or Mach-O file>...]
# llvm-nm reads Mach-O as well as ELF; the NDK's is used when no other is on PATH.
set -eu
corpus=$1
shift
. "$(dirname "$0")/toolchain.sh"
nm=$(command -v llvm-nm || printf '%s\n' "$ANDROID_HOME"/ndk/*/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-nm | tail -1)
mkdir -p "$corpus"
for file in "$toolchain"/lib/swift/linux/*.so "$toolchain"/lib/swift/host/*.so "$toolchain"/lib/swift/host/compiler/*.so \
  "$toolchain"/lib/*.so "$toolchain"/bin/* "$@"; do
  [ -f "$file" ] || continue
  "$nm" --defined-only --no-sort "$file" 2>/dev/null || true
  "$nm" -D --defined-only --no-sort "$file" 2>/dev/null || true
done | awk '{ print $NF }' | grep -E '^_?\$[sSe]' | LC_ALL=C sort -u >"$corpus/names.txt"
wc -l "$corpus/names.txt"
