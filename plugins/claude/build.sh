#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
output="${1:?Provide an output directory}"
plugin="$output/Claude.launcherplugin"
mkdir -p "$plugin"
cp manifest.json "$plugin/"
swiftc -O main.swift Reply.swift -o "$plugin/run"
codesign --force --sign "${SIGN_IDENTITY:--}" "$plugin/run"
ditto -c -k --norsrc --keepParent "$plugin" "$output/Claude.launcherplugin.zip"
