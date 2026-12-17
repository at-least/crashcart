#!/usr/bin/env bash
# Builds the binary the box runs, on Debian 13 as the box is (it takes the builder's glibc): the
# release configuration with Swift's runtime linked in, since no Debian package holds it, stamped with
# scripts/release-version.sh's answer. bin/vigil-linux-amd64 is the stripped file that
# ships; the .unstripped one beside it names a crash's addresses.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(scripts/release-version.sh)
flags=(--package-path server -c release --product vigil --static-swift-stdlib)
VIGIL_VERSION=$version swift build "${flags[@]}"
built="$(VIGIL_VERSION=$version swift build "${flags[@]}" --show-bin-path)/vigil"
mkdir -p bin
cp "$built" bin/vigil-linux-amd64.unstripped
strip -o bin/vigil-linux-amd64 "$built"
bytes=$(stat -c %s bin/vigil-linux-amd64)
echo "release-build: bin/vigil-linux-amd64 is $version, $((bytes / 1000000)) MB stripped"
