#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Use Spark's real NSPanel and views without installing hotkeys or starting its watchers.
sed '/^@main/,$d' Launcher.swift > "$work/Panel.swift"
cat Tests/PanelRecoveryTests.swift >> "$work/Panel.swift"
swiftc "$work/Panel.swift" Sessions/*.swift -o "$work/check"
"$work/check"
