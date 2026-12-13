#!/usr/bin/env bash
# swift-format over the Swift SDK, the root Package.swift and the server package (server/), with the repo's
# .swift-format: `lint` (server-gate.sh) or `format` (`make format`, in place). The Xcode toolchain's on the
# mini, swift.org's toolchain's on lab. server/testdata's Swift is left out: it is the source of the recorded dSYM
# fixtures, whose line tables the tests compare. So is OneRPC's output (*.generated.swift), written by
# server/Gate's GenerateAPI in OneRPC's own layout and held by GenerateAPITests.
set -euo pipefail
cd "$(dirname "$0")/.."
files=(Package.swift)
while IFS= read -r f; do files+=("$f"); done < <(git ls-files --cached --others --exclude-standard 'sdk/swift/*.swift' 'server/*.swift' ':!server/testdata/*' ':!*.generated.swift')
if command -v xcrun >/dev/null; then format=(xcrun swift-format); else format=(swift-format); fi
case ${1:-} in
  lint) "${format[@]}" lint --strict --parallel "${files[@]}" || {
    echo "swift-format: the files above are not in the repository's layout: make format rewrites them" >&2
    exit 1
  } ;;
  format) "${format[@]}" format --in-place --parallel "${files[@]}" ;;
  *) echo "usage: scripts/swift-format.sh lint|format" >&2; exit 2 ;;
esac
