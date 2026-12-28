#!/bin/bash
set -eu
cd "$(dirname "$0")"
output="${1:?Provide an output directory}"
plugin="$output/Codex.launcherplugin"
mkdir -p "$plugin"
cp manifest.json "$plugin/"
swiftc -O main.swift ChatCatalog.swift Questions.swift RecentLines.swift -o "$plugin/run"
codesign --force --sign "${SIGN_IDENTITY:--}" "$plugin/run"
ditto -c -k --norsrc --keepParent "$plugin" "$output/Codex.launcherplugin.zip"
