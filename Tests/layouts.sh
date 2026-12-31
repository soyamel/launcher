#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "$work/cache" Sessions/AIService.swift Sessions/LayoutTemplates.swift Tests/LayoutTests.swift -o "$work/check"
"$work/check" "$work"
