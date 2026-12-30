#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Compile the production types without starting the app or connecting to Codex.
{
    sed '/^final class SessionBoard /,$d' Sessions/SessionBoard.swift
    cat Sessions/SessionLink.swift Sessions/SessionPlugin.swift Sessions/SessionUpdates.swift
    cat plugins/codex/{RecentLines,Questions,ChatCatalog}.swift
    sed '/^guard let cli = CodexThread.executable()/,$d' plugins/codex/main.swift
    cat Tests/SessionUpdatesTests.swift
} > "$work/main.swift"
swiftc -parse-as-library "$work/main.swift" -o "$work/tests"
"$work/tests" "$work"
