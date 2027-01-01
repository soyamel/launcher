#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc Sessions/WindowTiling.swift Tests/WindowTilingTests.swift -o "$work/check"
"$work/check"
