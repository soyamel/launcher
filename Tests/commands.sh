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
    -e 's/NSWorkspace.shared.open\(/Probe.open(/g' \
    -e 's/NSMetadataQueryUserHomeScope/CommandLine.arguments[1]/g' \
    -e 's/NSRunningApplication.runningApplications\(withBundleIdentifier: "com.google.Chrome"\)/[NSRunningApplication.current]/' \
    -e 's/NSAppleScript\(source: jump\)\?.executeAndReturnError\(nil\)/Probe.action = jump/' \
    -e 's@"/usr/sbin/lsof"@CommandLine.arguments[1] + "/lsof"@' \
    -e 's/kill\(pidInt, SIGTERM\)/Probe.action = "stop " + String(pidInt)/' \
    -e 's/URLSession.shared.dataTask/Probe.session.dataTask/g' \
    -e 's/    installPasteQueueMonitor\(\)$/    \/\/ No global key monitor in tests./' \
    -e 's/func (tile|tileCurrent|tileApp|portalCurrent|applyLayout|runShell|appleScript|sendToMuse)\(/func original_\1(/' \
    Launcher.swift > "$work/Panel.swift"
cat Tests/CommandTests.swift >> "$work/Panel.swift"
cat > "$work/lsof" <<'SH'
#!/bin/bash
echo 'COMMAND PID'
if [[ "$2" == -iTCP:4321 ]]; then echo 'fixture 987654'; fi
SH
chmod +x "$work/lsof"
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
