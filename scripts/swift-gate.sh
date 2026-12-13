#!/usr/bin/env bash
# The Swift SDK's gate, on the mini: the root package an app takes the SDK by, then the SDK's tests. Its layout is
# scripts/server-gate.sh's to check, which `make test` runs first.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/test-steps.sh
swift build
swift build --package-path sdk/swift --build-tests
test_step unit swift test --package-path sdk/swift --skip-build
test_steps_end "the root package and the SDK's tests clean"
