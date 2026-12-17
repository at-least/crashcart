#!/usr/bin/env bash
# Regenerates server/Sources/Tombstone/tombstone.pb.swift: Android's tombstone.proto (debuggerd's schema) at the tag
# below, compiled by protoc with protoc-gen-swift built from swift-protobuf at the version server/Package.swift pins.
# The last line records the inputs' SHA-256 (the .proto and this script), which `gate test` compares, so the
# gate needs neither protoc nor the network while the inputs stay as they are.
set -euo pipefail
cd "$(dirname "$0")/.."
tag=android-14.0.0_r1
protoc_version="libprotoc 36.2"
swift_protobuf=1.43.0
folder=server/Sources/Tombstone
protoc=${PROTOC:-protoc}
found=$("$protoc" --version)
[[ "$found" == "$protoc_version" ]] || {
  echo "tombstone-proto: $protoc is $found, want $protoc_version (PROTOC names another)" >&2
  exit 1
}
grep -q "swift-protobuf.git\", exact: \"$swift_protobuf\"" server/Package.swift || {
  echo "tombstone-proto: server/Package.swift does not pin swift-protobuf $swift_protobuf" >&2
  exit 1
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -sSf "https://android.googlesource.com/platform/system/core/+/refs/tags/$tag/debuggerd/proto/tombstone.proto?format=TEXT" |
  base64 -d >"$work/tombstone.proto"
# replaced only once the download is whole: a failed curl leaves the tracked file as it was
mv "$work/tombstone.proto" "$folder/tombstone.proto"
git clone -q --depth 1 --branch "$swift_protobuf" https://github.com/apple/swift-protobuf.git "$work/swift-protobuf"
swift build --package-path "$work/swift-protobuf" --scratch-path "$work/build" -c release --product protoc-gen-swift
"$protoc" --plugin=protoc-gen-swift="$work/build/release/protoc-gen-swift" --swift_out="$work" \
  -I "$folder" "$folder/tombstone.proto"
# protoc-gen-swift does not mark its read of a nonisolated(unsafe) instance, which strict memory safety refuses
inputs=$(scripts/tombstone-proto-inputs.sh)
{
  sed 's/= _StorageClass\.defaultInstance$/= unsafe _StorageClass.defaultInstance/' "$work/tombstone.pb.swift"
  echo "// inputs: $inputs"
} >"$folder/tombstone.pb.swift"
