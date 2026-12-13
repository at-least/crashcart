#!/bin/sh
# Compares DebugInfo with the tools' recordings under <corpus dir> (record-elf.sh's, and atos's from the mini); exits
# 0 when no address disagrees. Run on lab:
#   server/testdata/debuginfo/compare/compare.sh <corpus dir>
set -eu
corpus=$(cd "$1" && pwd)
cd "$(dirname "$0")/../../../.."
swift build -c release --package-path server --product DebugInfoCompare
server/.build/release/DebugInfoCompare "$corpus"
