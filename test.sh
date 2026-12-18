#!/bin/bash
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
cache="$(mktemp -d)"
trap 'rm -rf "$cache"' EXIT
swiftc -warnings-as-errors -module-cache-path "$cache" \
    "$source_dir/Proto.swift" "$source_dir/Tests/ProtoRegressionTests.swift" \
    -o "$cache/proto-regression-tests"
"$cache/proto-regression-tests"
swiftc -warnings-as-errors -module-cache-path "$cache" \
    "$source_dir/DesktopImportMetadata.swift" "$source_dir/Tests/DesktopImportMetadataTests.swift" \
    -o "$cache/desktop-import-metadata-tests"
"$cache/desktop-import-metadata-tests"
