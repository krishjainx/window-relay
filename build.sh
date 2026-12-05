#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
output_dir="$project_dir/build"
bundle="$output_dir/Window Relay.app"
mkdir -p "$output_dir"
staging="$(mktemp -d "$output_dir/.build.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
staged_bundle="$staging/Window Relay.app"
resources="$staged_bundle/Contents/Resources"
mkdir -p "$staged_bundle/Contents/MacOS" "$resources"
cp "$project_dir/Assets/AppIcon.icns" "$resources/AppIcon.icns"

architecture="$(uname -m)"
xcrun --sdk macosx swiftc \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -module-cache-path "$output_dir/module-cache" \
    -target "$architecture-apple-macosx14.0" \
    -swift-version 6 -O -warnings-as-errors \
    -module-name WindowRelay \
    "$project_dir"/Sources/*.swift -o "$staged_bundle/Contents/MacOS/WindowRelay"
cp "$project_dir/Info.plist" "$staged_bundle/Contents/Info.plist"
codesign --force --sign - "$staged_bundle"
codesign --verify --strict "$staged_bundle"

if [[ -e "$bundle" ]]; then
    mv "$bundle" "$staging/previous.app"
fi
if ! mv "$staged_bundle" "$bundle"; then
    if [[ -e "$staging/previous.app" ]]; then
        mv "$staging/previous.app" "$bundle"
    fi
    exit 1
fi
printf '%s\n' "$bundle"
