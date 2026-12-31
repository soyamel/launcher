#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Compile the real command handler with isolated preferences and stub HTTP responses.
sed -e '/^@main/,$d' -e '/^    var dataDir: String {$/,/^    }$/c\
    var dataDir: String { CommandLine.arguments[1] }
' Launcher.swift > "$work/Panel.swift"
cat Tests/Translations.swift >> "$work/Panel.swift"
swiftc "$work/Panel.swift" Tests/AICommands.swift Sessions/*.swift -o "$work/check"
"$work/check" "$work"
