#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sed '/^@main/,$d' Launcher.swift > "$work/Panel.swift"
cat Tests/IncognitoTests.swift >> "$work/Panel.swift"
swiftc "$work/Panel.swift" Sessions/*.swift -o "$work/check"
"$work/check"
