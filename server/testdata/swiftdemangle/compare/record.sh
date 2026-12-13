#!/bin/sh
# Writes swift-demangle's answers for <corpus dir>/names.txt ("#" lines are comments) to <corpus dir>/simplified.txt
# and no-sugar.txt in record-swift-demangle.sh's format, the names in chunks run side by side. A chunk the tool does
# not finish within a minute or within 1 GB (it crashes on some names, and on others never returns while its memory
# grows) is run again a name at a time, each ended after three seconds.
#   server/testdata/swiftdemangle/compare/record.sh <corpus dir>
set -eu
corpus=$(cd "$1" && pwd)
. "$(dirname "$0")/toolchain.sh"
tool=$toolchain/bin/swift-demangle
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
grep -v -e '^#' -e '^$' "$corpus/names.txt" | split -l 2000 -a 4 - "$work/chunk."
for mode in simplified no-sugar; do
  # shellcheck disable=SC2016
  printf '%s\n' "$work"/chunk.???? | xargs -P 8 -I{} sh -c '
    names=$1 tool=$2 mode=$3
    ulimit -v 1000000
    if timeout 60 xargs -d "\n" "$tool" "--$mode" --compact -- <"$names" >"$names.$mode" 2>/dev/null \
      && [ "$(wc -l <"$names.$mode")" -eq "$(wc -l <"$names")" ]; then
      paste "$names" "$names.$mode" | sed "s/\t/ ---> /" >"$names.$mode.lines"
    else
      while IFS= read -r name; do
        if answer=$(timeout 3 "$tool" "--$mode" --compact -- "$name" 2>/dev/null); then
          printf "%s ---> %s\n" "$name" "$answer"
        else
          printf "%s ---> <no answer>\n" "$name"
        fi
      done <"$names" >"$names.$mode.lines"
    fi' _ {} "$tool" "$mode"
  {
    printf '# swift-demangle --%s of Swift %s (Linux): a name, an arrow and the answer a line\n' "$mode" "$version"
    cat "$work"/chunk.????."$mode".lines
  } >"$corpus/$mode.txt"
  wc -l "$corpus/$mode.txt"
done
