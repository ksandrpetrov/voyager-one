#!/bin/bash
# Offscreen previews. The real app delegate, power controller and authorization are never started.
set -eu
cd "$(dirname "$0")/.."
output="${1:-dist/Previews}"
work="$(mktemp -d "${TMPDIR:-/tmp}/VoyagerPreview.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$output"
cp Resources/*.png "$work/"
cp -R Sources/Shared/*.lproj "$work/"
xcrun --sdk macosx swiftc -D VOYAGER_PREVIEWS -module-name VoyagerPreview \
    Sources/Shared/*.swift Sources/App/{Installer,SessionController,VoyagerModel,Views,SessionControls}.swift \
    Tools/Preview.swift -o "$work/VoyagerPreview"
"$work/VoyagerPreview" "$output"
