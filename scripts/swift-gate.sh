#!/usr/bin/env bash
# The Swift SDK's gate, on the mini: swift-format, the root package an app takes the SDK by, the SDK's tests.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/swift-format.sh lint
swift build
(cd sdk/swift && swift test)
