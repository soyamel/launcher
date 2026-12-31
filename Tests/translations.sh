#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Compile the real command handler with isolated preferences and stub HTTP responses.
sed -e '/^@main/,$d' -e 's/NSPasteboard.general/TranslationChecks.clipboard/g' \
    -e 's/e.post(tap: .cgSessionEventTap)/_ = e/g' \
    -e '/^    var dataDir: String {$/,/^    }$/c\
    var dataDir: String { CommandLine.arguments[1] }
' Launcher.swift > "$work/Panel.swift"
if grep -Eq '\.post\(tap:|NSPasteboard.general' "$work/Panel.swift"; then
    echo "Unmocked selection capture" >&2
    exit 1
fi
cat Tests/Translations.swift >> "$work/Panel.swift"
swiftc "$work/Panel.swift" Tests/AICommands.swift Sessions/*.swift -o "$work/check"
"$work/check" "$work"
