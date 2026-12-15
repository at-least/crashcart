#!/usr/bin/env bash
# Exits 0 when server/Sources/Tombstone/tombstone.pb.swift is generated from its inputs as they are: its last line
# holds their SHA-256, written by scripts/tombstone-proto.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
generated=server/Sources/Tombstone/tombstone.pb.swift
recorded=$(tail -n 1 "$generated")
inputs=$(scripts/tombstone-proto-inputs.sh)
[[ "$recorded" == "// inputs: $inputs" ]] || {
  echo "tombstone-fresh: $generated is not generated from its inputs as they are: gate generate writes it" >&2
  exit 1
}
