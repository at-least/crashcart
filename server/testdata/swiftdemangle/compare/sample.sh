#!/bin/sh
# Prints a deterministic sample of <corpus dir>/names.txt: for every node kind swift-demangle's trees hold (and every
# index of a kind whose index picks its words, such as a value witness's), the three shortest names holding it, and every
# <step>th name of the corpus. A chunk swift-demangle does not finish within two minutes or 1 GB is run again a name at
# a time, each ended after three seconds, and a name it fails on holds no kind. <corpus dir>/kinds.txt gets each kind
# (or kind/index) with the count of names holding it.
#   server/testdata/swiftdemangle/compare/sample.sh <corpus dir> <step> >names.txt
set -eu
corpus=$(cd "$1" && pwd)
step=$2
. "$(dirname "$0")/toolchain.sh"
tool=$toolchain/bin/swift-demangle
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
grep -v -e "^#" -e "^$" "$corpus/names.txt" | split -l 2000 -a 4 - "$work/chunk."
# shellcheck disable=SC2016
printf '%s\n' "$work"/chunk.???? | xargs -P 8 -I{} sh -c '
  ulimit -v 1000000
  if ! timeout 120 xargs -d "\n" "$2" --tree-only -- <"$1" >"$1.trees" 2>/dev/null; then
    while IFS= read -r name; do
      timeout 3 "$2" --tree-only -- "$name" 2>/dev/null || true
    done <"$1" >"$1.trees"
  fi
  awk <"$1.trees" "
    /^Demangling for / { name = substr(\$0, 16); next }
    /kind=/ {
      sub(/^ */, \"\")
      split(\$0, field, \", \")
      key = substr(field[1], 6)
      if (field[2] ~ /^index=/ && key ~ /^(Index|FunctionSignatureSpecializationParamKind|Directness|AutoDiffFunctionKind|DifferentiableFunctionType|SpecializationPassID)$/) { print name \"\t\" key; key = key \"/\" field[2] }
      print name \"\t\" key
    }" | sort -u >"$1.kinds"' _ {} "$tool"
cat "$work"/chunk.????.kinds >"$work/pairs"
cut -f2 "$work/pairs" | LC_ALL=C sort | uniq -c | awk '{ print $2 "\t" $1 }' >"$corpus/kinds.txt"
{
  awk -F '\t' '{ print length($1) "\t" $2 "\t" $1 }' "$work/pairs" | LC_ALL=C sort -t "$(printf '\t')" -k2,2 -k1,1n -k3,3 |
    awk -F '\t' '$2 != kind { kind = $2; taken = 0 } taken < 3 { taken++; print $3 }'
  grep -v -e "^#" -e "^$" "$corpus/names.txt" | awk -v step="$step" 'NR % step == 1'
} | LC_ALL=C sort -u
