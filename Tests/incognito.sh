#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Exercise the real selection and dismissal path without sending searches to Chrome.
sed -e '/^@main/,$d' -e 's/private func openIncognitoSearch(/private func original_openIncognitoSearch(/' \
    Launcher.swift > "$work/Panel.swift"
cat Tests/IncognitoTests.swift >> "$work/Panel.swift"
if [[ ${1:-} == --asan ]]; then
    swiftc -O -whole-module-optimization -sanitize=address -gline-tables-only \
        "$work/Panel.swift" Sessions/*.swift -o "$work/check"
else
    swiftc "$work/Panel.swift" Sessions/*.swift -o "$work/check"
fi
"$work/check"
