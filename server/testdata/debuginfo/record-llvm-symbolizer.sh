#!/usr/bin/env bash
# Records what the Android NDK's llvm-symbolizer answers for every address of
# the fixtures' code (.text, __text), with the raw (mangled) names:
# llvm-symbolizer/<fixture>[.<arch>].txt, one address a line, then one
# "function<TAB>file:line" a function, the innermost first.
# lookupAnswersAsLLVMSymbolizerDoes compares DebugInfo with them. Run it again
# when a fixture is rebuilt.
set -euo pipefail
cd "$(dirname "$0")"
bin=${ANDROID_HOME:?the Android SDK}/ndk/29.0.14206865/toolchains/llvm/prebuilt/linux-x86_64/bin
mkdir -p llvm-symbolizer
record() {
  file=$1 arch=$2 step=$3
  out=llvm-symbolizer/$file${arch:+.$arch}.txt
  printf '# llvm-symbolizer of the Android NDK 29.0.14206865 (%s) on %s%s\n' \
    "$("$bin/llvm-symbolizer" --version | sed -n 's/.*LLVM version //p')" "$file" "${arch:+, $arch}" >"$out"
  # POSIX sh's arithmetic reads the hexadecimal sizes and addresses, so any awk does
  "$bin/llvm-objdump" ${arch:+--arch="$arch"} -h "$file" |
    while read -r _ name size address _; do
      case $name in .text | __text) ;; *) continue ;; esac
      a=$((0x$address)) end=$((0x$address + 0x$size))
      while [ "$a" -lt "$end" ]; do printf '0x%x\n' "$a"; a=$((a + step)); done
    done |
    "$bin/llvm-symbolizer" --obj="$file" ${arch:+--default-arch="$arch"} --no-demangle --inlines --addresses --functions=linkage |
    awk 'BEGIN { RS = ""; FS = "\n" } {
      printf "%s", $1
      for (i = 2; i < NF; i += 2) { sub(/:[0-9]+$/, "", $(i + 1)); printf "\n\t%s\t%s", $i, $(i + 1) }
      printf "\n"
    }' >>"$out"
  echo "$out: $(grep -c '^0x' "$out") addresses"
}
record libnames.so "" 4
record libnames-zlib.so "" 4
record libnames-zstd.so "" 4
record relocated-arm64.o "" 4
record relocated-arm.o "" 2
record relocated-x86.o "" 1
record relocated-x86_64.o "" 1
record libshapes-dwarf4.so "" 4
record libshapes-dwarf5.so "" 4
record names.dSYM arm64 4
record names.dSYM x86_64 1
record SwiftApp.dSYM "" 4
record SwiftAppNoDebug "" 4
record SwiftShapes.dSYM "" 4
