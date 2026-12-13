#!/usr/bin/env bash
# The SHA-256 of what server/Sources/Tombstone/tombstone.pb.swift is generated from: the .proto and
# scripts/tombstone-proto.sh. On Linux (sha256sum) and macOS (shasum).
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v sha256sum >/dev/null; then sum=(sha256sum); else sum=(shasum -a 256); fi
cat server/Sources/Tombstone/tombstone.proto scripts/tombstone-proto.sh | "${sum[@]}" | cut -d' ' -f1
