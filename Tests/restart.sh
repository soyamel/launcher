#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Keep the production wait loop. Replace only macOS calls and wall time.
sed -e '/^    nonisolated static func requestQuit/,/^    private func quit/{
    /^    private func quit/!d
}' -e '/^    private static func confirmForceQuit/,$d' \
    -e 's/NSRunningApplication/TestApp/g' \
    -e 's/try await NSWorkspace.shared.openApplication(at: url, configuration: .init())/try TestApp.open(url)/' \
    -e 's/ProcessInfo.processInfo.systemUptime/TestApp.now/g' \
    -e 's/try? await Task.sleep(nanoseconds: .*)/await TestApp.tick(app)/' \
    -e 's/await Task.detached { Self.requestQuit(app) }.value/app.quitReply()/' \
    Sessions/AppRestart.swift > "$work/Restart.swift"
echo '}' >> "$work/Restart.swift"
cat Tests/RestartTests.swift >> "$work/Restart.swift"
if grep -Eq 'NSWorkspace|NSRunningApplication|sendEvent|NSAlert|AXUIElement' "$work/Restart.swift"; then
    echo "Unmocked restart interaction" >&2
    exit 1
fi
swiftc -parse-as-library "$work/Restart.swift" -o "$work/check"
"$work/check"
