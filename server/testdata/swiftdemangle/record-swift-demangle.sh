#!/bin/sh
# Records what this Mac's swift-demangle answers for each name of names.txt
# ("#" lines are comments), one process a name, one at a time and ended after
# three seconds, since it crashes on some and on others never returns while
# its memory grows (run over many names at once with no limit, it took all of
# a Mac's memory and swap): swift-demangle/simplified.txt (--simplified, what
# Xcode and atos show) and swift-demangle/no-sugar.txt (--no-sugar, the form
# of Swift's manglings.txt). swiftDemangleAnswersTheSame compares the port
# with both. Run it again when the port moves to another Swift tag.
set -eu
cd "$(dirname "$0")"
tool=$(xcrun -f swift-demangle)
version=$(xcrun swift --version 2>&1 | sed -n 's/.*\(Apple Swift version [0-9.]*\).*/\1/p' | head -1)
mkdir -p swift-demangle
for mode in simplified no-sugar; do
  out=swift-demangle/$mode.txt
  printf '# swift-demangle --%s of %s: a name, an arrow and the answer a line\n' "$mode" "$version" >"$out"
  grep -v -e '^#' -e '^$' names.txt | while IFS= read -r name; do
    if answer=$(perl -e 'alarm 3; exec @ARGV' "$tool" "--$mode" --compact -- "$name" 2>/dev/null); then
      printf '%s ---> %s\n' "$name" "$answer"
    else
      printf '%s ---> <no answer>\n' "$name"
    fi
  done >>"$out"
done
