#!/bin/bash
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
output_dir="${1:-$source_dir/build}"
app="$output_dir/Conversation Archive.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cache="$(mktemp -d)"
trap 'rm -rf "$cache"' EXIT
for architecture in arm64 x86_64; do
    swiftc -O -module-cache-path "$cache" -target "$architecture-apple-macos14.0" \
        "$source_dir/AppLogin.swift" "$source_dir/Proto.swift" "$source_dir/DesktopImportMetadata.swift" "$source_dir/Archive.swift" "$source_dir/Store.swift" "$source_dir/Reader.swift" "$source_dir/SignalDesktopImport.swift" \
        -lz -o "$cache/$architecture"
done
lipo -create "$cache/arm64" "$cache/x86_64" -output "$app/Contents/MacOS/ConversationArchive"
cp "$source_dir/Info.plist" "$app/Contents/Info.plist"
cp "$source_dir/Assets/ConversationArchive.icns" "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
