#!/usr/bin/env bash
# Prints what a release built from this checkout is stamped with and `crashcart version` then says: the commit, with
# `-dirty` after it when server/ or sdk/swift differ from it.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(git rev-parse --short HEAD)
changed=$(git status --porcelain -- server sdk/swift)
[[ -z "$changed" ]] || version+=-dirty
echo "$version"
