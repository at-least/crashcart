#!/usr/bin/env bash
# The Swift server's gate, on lab (swift.org's toolchain) or the mini: swift-format, ShellCheck (lab alone), the checks
# of server/Gate (those of server/SPEC.md section 7 over the server's targets, the CrashcartWire it takes from sdk/swift, and
# server/Package.swift; those of the repository, section 8, over the files git lists), then the server package's
# build with its tests', its compiler warnings errors (server/Package.swift), and the planted await in Store.write
# refused. Past those every test step runs: the checks' own tests, the server's, and ReaderFuzz.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-steps.sh
# the hooks are the repository's (.githooks): a fresh clone gets them here
if [ "$(git config core.hooksPath || true)" != .githooks ]; then
  git config core.hooksPath .githooks
  echo "server-gate: set core.hooksPath to .githooks" >&2
fi
scripts/swift-format.sh lint
# every shell script but the vendored gradlew, named or not *.sh. On lab alone, whose packages hold ShellCheck
if [[ $(uname) == Linux ]]; then
  shell_scripts=$( (git ls-files '*.sh' && git grep -lE '^#!.*[/ ](ba)?sh( |$)' -- ':!*/gradlew') | sort -u)
  [[ $shell_scripts == *scripts/server-gate.sh* && $shell_scripts == *deploy/crashcart-admin* ]]
  xargs -d '\n' shellcheck -x -P SCRIPTDIR <<<"$shell_scripts"
fi
scripts/tombstone-fresh.sh
# SwiftPM's native build system: a rebuild after an edit takes seconds where the default one's planning alone takes
# about 10 (measured on lab, Swift 6.4.3)
native=(--build-system native)
swift build --package-path server/Gate --build-tests "${native[@]}"
swift package --package-path server dump-package \
  | "$(swift build --package-path server/Gate --show-bin-path "${native[@]}")/RunGateChecks" \
    CrashcartWire=sdk/swift/Sources/CrashcartWire
swift build --package-path server --build-tests "${native[@]}"
# hazard 3: Store.write's closure is synchronous, so an await inside it does not build
plant=(swiftc -typecheck -swift-version 6 -I "$(swift build --package-path server --show-bin-path "${native[@]}")/Modules"
  -Xcc -fmodule-map-file=server/.build/checkouts/OneDB/Sources/CSQLite/include/module.modulemap
  server/testdata/plants/await-in-store-write.swift)
"${plant[@]}"
if refused=$("${plant[@]}" -D PLANT 2>&1); then
  echo "server-gate: an await inside Store.write built: server/testdata/plants/await-in-store-write.swift" >&2
  exit 1
fi
grep -q "await-in-store-write.swift:8:29: error: cannot pass function of type '@Sendable (WriteTx) async throws" \
  <<<"$refused" || { echo "$refused" >&2; echo "server-gate: the planted await was refused for another reason" >&2; exit 1; }
fuzz_products=$(swift build --package-path server --show-bin-path "${native[@]}")
test_step checks-tests swift test --package-path server/Gate --skip-build "${native[@]}"
test_step tests swift test --package-path server --skip-build "${native[@]}"
# hazard 10: ReaderFuzz, a new seed each run, printed with the hashing fixed so a failure repeats
fuzz_out=$(mktemp -d)
seed=$(date +%s)
reader_fuzz() {
  local fuzz=("$fuzz_products/ReaderFuzz" 5 "$seed" server/testdata "$fuzz_out")
  export SWIFT_DETERMINISTIC_HASHING=1
  if [[ $(uname) == Linux ]]; then
    (ulimit -v 4194304 && timeout 120 "${fuzz[@]}")
  else
    "${fuzz[@]}"
  fi || { echo "server-gate: ReaderFuzz failed with seed $seed; its input is in $fuzz_out" >&2; return 1; }
  rm -rf "$fuzz_out"
}
test_step fuzz reader_fuzz
test_steps_end "swift-format, the section 7 and repository checks, the server's build, its tests and ReaderFuzz clean"
