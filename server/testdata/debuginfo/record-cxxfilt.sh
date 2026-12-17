#!/usr/bin/env bash
# Records what GNU binutils' c++filt (addr2line -C's demangler) answers for
# every name llvm-symbolizer found in the C and C++ fixtures: c++filt.txt, a
# name, an arrow and the answer a line. namesDemangleAsCxxfiltDoes
# compares DebugInfo's names with them. Run it after record-llvm-symbolizer.sh.
set -euo pipefail
cd "$(dirname "$0")"
printf '# %s: a name, an arrow and the answer a line\n' "$(c++filt --version | sed -n 1p)" >c++filt.txt
cat llvm-symbolizer/libnames.so.txt llvm-symbolizer/names.dSYM.*.txt |
  awk -F '\t' '/^\t/ { print $2 }' | sort -u | while IFS= read -r name; do
  printf '%s ---> %s\n' "$name" "$(c++filt -- "$name")"
done >>c++filt.txt
echo "c++filt.txt: $(grep -c ' ---> ' c++filt.txt) names"
