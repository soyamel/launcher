#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Use the real dispatcher with a temporary home, private pasteboard and test doubles.
# Renaming the original methods means a missed substitution fails at compile time.
sed -E -e '/^@main/,$d' \
    -e 's/NSHomeDirectory\(\)/CommandLine.arguments[1]/g' \
    -e 's/NSPasteboard.general/Probe.clipboard/g' \
    -e 's/e\.post\(tap: \.cgSessionEventTap\)/_ = e/g' \
    -e 's/query\.start\(\)$/query.start(); Probe.duringSearch?()/' \
    -e 's/NSAppleScript\(source: script\)/Probe.tabScript(script)/' \
    -e 's/NSWorkspace.shared.open\(/Probe.open(/g' \
    -e 's/NSMetadataQueryUserHomeScope/CommandLine.arguments[1]/g' \
    -e 's/NSRunningApplication.runningApplications\(withBundleIdentifier: "com.google.Chrome"\)/[NSRunningApplication.current]/' \
    -e 's/NSAppleScript\(source: jump\)\?.executeAndReturnError\(nil\)/Probe.action = jump/' \
    -e 's@"/usr/sbin/lsof"@CommandLine.arguments[1] + "/lsof"@' \
    -e 's/kill\(pidInt, SIGTERM\)/Probe.action = "stop " + String(pidInt)/' \
    -e 's/app\.hide\(\)/Probe.record("hide", app)/' \
    -e 's/app\.terminate\(\)/Probe.record("quit", app)/' \
    -e 's/Task \{ await AppRestart.start\(app\) \}/Probe.record("restart", app)/' \
    -e 's/try\? task.run\(\)/Probe.action = (task.arguments ?? []).joined(separator: " ")/' \
    -e 's@"/usr/bin/caffeinate"@CommandLine.arguments[1] + "/caffeinate"@' \
    -e 's/var files: \[\(name: String, path: String\)\] = \[\]/var files = Probe.files/' \
    -e '/if q.lowercased\(\) == "wi"/,/if q.lowercased\(\) == "rf"/ {
        s/var wins: .* = \[\]/var wins = Probe.windows/
        s/NSWorkspace.shared.runningApplications/[NSRunningApplication]()/
        s/entry.app.activate\(\)/Probe.action = entry.title/
        s/AXUIElementPerformAction\(entry.window, .*\)/Probe.raised = true/
        s/AXUIElementSetAttributeValue\(entry.window, .*\)/Probe.main = true/
    }' \
    -e '/if q.lowercased\(\) == "mp"/,/if q.lowercased\(\) == "vc"/ {
        s/let screens = NSScreen.screens/let screens = Probe.screens/
        s/let target: NSScreen/let target: Probe.Screen/
        s/CGWarpMouseCursorPosition/Probe.warp/
    }' \
    -e 's/    installPasteQueueMonitor\(\)$/    \/\/ No global key monitor in tests./' \
    -e 's/func (tile|tileCurrent|tileApp|portalCurrent|applyLayout|runShell|appleScript|sendToMuse)\(/func original_\1(/' \
    Launcher.swift > "$work/Panel.swift"
if grep -Eq '\.post\(tap:|NSAppleScript\(source: script\)|NSPasteboard.general|kill\(pidInt|/usr/sbin/lsof|app\.(hide|terminate)\(|AppRestart.start|/usr/bin/caffeinate|CGWarpMouseCursorPosition|try\? task.run\(' "$work/Panel.swift"; then
    echo "Unmocked macOS interaction in command fixtures" >&2
    exit 1
fi
cat Tests/CommandTests.swift >> "$work/Panel.swift"
cat > "$work/lsof" <<'SH'
#!/bin/bash
echo 'COMMAND PID'
if [[ "$2" == -iTCP:4321 ]]; then
    if [[ -f "$0.changed" ]]; then echo 'other 987655'; else echo 'fixture 987654'; fi
fi
SH
chmod +x "$work/lsof"
printf '#!/bin/sh\nexec /bin/sleep 10\n' > "$work/caffeinate"
chmod +x "$work/caffeinate"
for name in teams wechat; do
    dir="$work/$name.launcherplugin"
    mkdir "$dir"
    cp "plugins/$name/manifest.json" "$dir/"
    cat > "$dir/run" <<'SH'
#!/bin/bash
echo '{"chats":[{"id":"one","title":"Spark Test","subtitle":"local"},{"id":"two","title":"Other","subtitle":"local"}],"messages":["fixture"],"setup":false}'
SH
    chmod +x "$dir/run"
done
swiftc "$work/Panel.swift" Tests/BoundaryTests.swift Sessions/*.swift -o "$work/check"
"$work/check" "$work"
