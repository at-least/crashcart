#!/bin/sh
# Compares SwiftDemangle with swift-demangle on every Swift symbol of the toolchain and of the files named (a corpus
# kept outside the repository, since an app's symbols are its own); exits 0 when no name differs but as
# SwiftDemangleTests' knownDifference allows. The module's answers go to <corpus dir>/swiftdemangle/, to be diffed
# with another build's. Run on Linux:
#   server/testdata/swiftdemangle/compare/compare.sh <corpus dir> [<ELF or Mach-O file>...]
set -eu
here=$(cd "$(dirname "$0")" && pwd)
corpus=$1
shift
"$here/collect.sh" "$corpus" "$@"
"$here/record.sh" "$corpus"
rm -rf "$corpus/swiftdemangle"
SWIFTDEMANGLE_CORPUS=$(cd "$corpus" && pwd) swift test --package-path "$here/../../.." --filter corpusAnswersAsSwiftDemangle
for mode in simplified no-sugar; do
  [ -f "$corpus/swiftdemangle/$mode.txt" ] || { echo "corpusAnswersAsSwiftDemangle did not run" >&2; exit 1; }
done
