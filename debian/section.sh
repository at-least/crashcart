#!/usr/bin/env bash
# Prints the packages of the named sections of debian/packages.txt, one per line: the one reader of its sections.
#
#   debian/section.sh <section>...
set -euo pipefail
want=" $* "
awk -v want="$want" '
  /^# (build|run|server)[[:space:]]*$/ { section = $2; next }
  { sub(/#.*/, "") }
  index(want, " " section " ") { for (i = 1; i <= NF; i++) print $i }
' "$(dirname "$0")/packages.txt"
