#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Exercise the optimized dispatcher without installing Spark, registering hotkeys
# or opening real sessions. Keep process instrumentation outside the app.
sed -e '/^@main/,$d' -e 's/NSHomeDirectory()/CommandLine.arguments[1]/g' \
    -e 's/NSPasteboard.general/StressTests.clipboard/g' Launcher.swift > "$work/Panel.swift"
cat Tests/StressTests.swift >> "$work/Panel.swift"
swiftc -O -whole-module-optimization "$work/Panel.swift" Sessions/*.swift -o "$work/stress"
if [[ "${1:-}" == --leaks ]]; then
    leaks --atExit -- "$work/stress" "$work"
else
    "$work/stress" "$work"
fi
