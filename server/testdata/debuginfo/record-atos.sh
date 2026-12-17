#!/usr/bin/env bash
# Records what Xcode's atos answers for the addresses the llvm-symbolizer
# files list (the lines starting 0x of llvm-symbolizer/<fixture>[.<arch>].txt:
# every address of __text, as the file has them, so the load address is
# __TEXT's 0x100000000), with inlined functions (-i) and names demangled as
# atos demangles them: atos/<fixture>[.<arch>].txt, one address a line, then
# one tab-indented line a function, the innermost first, as atos prints it
# ("run() (in SwiftApp.dSYM) (main.swift:181)"; an address with no line under
# it is one atos answered with nothing). lookupAnswersAsAtosDoes compares DebugInfo
# with them. Run it again, on a Mac, when a fixture is rebuilt or the
# llvm-symbolizer files change.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p atos
# atos opens a path ending in .dSYM as a bundle and fails on a bare DWARF
# file of that name: it is given the file under a name without the suffix
links=$(mktemp -d)
trap 'rm -rf "$links"' EXIT
version="atos of $(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"
record() {
  file=$1 arch=$2
  name=$file${arch:+.$arch}
  ln -s "$PWD/$file" "$links/${file%.dSYM}"
  grep '^0x' "llvm-symbolizer/$name.txt" >"$links/addresses"
  printf '# %s on %s%s\n' "$version" "$file" "${arch:+, $arch}" >"atos/$name.txt"
  # with -i atos ends each address's answer with an empty line, and where it
  # knows the image but no function its answer is an empty line itself (two
  # in all): such an address is written with no function under it. The END
  # holds the answers to the addresses, one for one
  atos -o "$links/${file%.dSYM}" ${arch:+-arch "$arch"} -l 0x100000000 -i -f "$links/addresses" |
    awk -v addresses="$links/addresses" '
      function next_address() {
        if ((getline address < addresses) <= 0) { print "more answers than addresses" > "/dev/stderr"; failed = 1; exit 1 }
        print address
      }
      state == "" { next_address(); if ($0 == "") { state = "empty" } else { state = "functions"; printf "\t%s\n", $0 }; next }
      $0 == "" { state = ""; next }
      state == "empty" { print "an empty answer is followed by: " $0 > "/dev/stderr"; failed = 1; exit 1 }
      { printf "\t%s\n", $0 }
      END {
        if (!failed && (state != "" || (getline address < addresses) > 0)) { print "fewer answers than addresses" > "/dev/stderr"; exit 1 }
      }' >>"atos/$name.txt"
  rm "$links/${file%.dSYM}"
  echo "atos/$name.txt: $(grep -c '^0x' "atos/$name.txt") addresses"
}
record names.dSYM arm64
record names.dSYM x86_64
record SwiftApp.dSYM ""
record SwiftAppNoDebug ""
record SwiftShapes.dSYM ""
