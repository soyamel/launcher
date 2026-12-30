#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export CLAUDE_CONFIG_DIR="$work/local"
logs="$CLAUDE_CONFIG_DIR/projects/-tmp-test"
mkdir -p "$logs" "$work/Codex.launcherplugin"
mkdir -p "$work/Claude.launcherplugin"
cp plugins/claude/manifest.json "$work/Claude.launcherplugin/"
swiftc -D SPARK_FIXTURES plugins/claude/{main,Reply}.swift -o "$work/Claude.launcherplugin/run"
cp Tests/ClaudeFixture.py "$CLAUDE_CONFIG_DIR/mock-cli"
chmod +x "$CLAUDE_CONFIG_DIR/mock-cli"
id=11111111-2222-3333-4444-555555555555
cat > "$logs/$id.jsonl" <<'JSON'
{"type":"user","cwd":"/tmp/test","message":{"role":"user","content":"Spark 示例 s2"}}
{"type":"assistant","uuid":"a","message":{"role":"assistant","content":[{"type":"thinking","thinking":"SECRET"},{"type":"text","text":"如何重试？"},{"type":"tool_use","input":"SECRET"}],"stop_reason":"end_turn"}}
{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"SECRET"}]}}
{"type":"user","isSidechain":true,"message":{"role":"user","content":"SECRET"}}
{"type":"user","message":
JSON
sed -i '' 's@/tmp/test@'"$CLAUDE_CONFIG_DIR"'@g' "$logs/$id.jsonl"
ln -s "$logs/$id.jsonl" "$logs/99999999-2222-3333-4444-555555555555.jsonl"
cp plugins/codex/manifest.json "$work/Codex.launcherplugin/"
cat > "$work/Codex.launcherplugin/run" <<'MOCK'
#!/bin/bash
case "${1:-}" in
    archivedIDs|hiddenIDs) echo '[]'; exit;;
    '') sleep 0.25;;
esac
echo '[{"id":"11111111-2222-3333-4444-555555555555","title":"Codex 示例","project":"Spark","projectPath":"/tmp/test","url":"codex://test","updatedAt":1,"state":"Done"}]'
MOCK
chmod +x "$work/Codex.launcherplugin/run"
cp "$logs/$id.jsonl" "$work/original"
python3 Tests/ClaudeReplyTests.py "$work/Claude.launcherplugin/run"
cp "$work/original" "$logs/$id.jsonl"
sed '/^@main/,$d' Launcher.swift > "$work/Panel.swift"
cat Tests/SessionScopeTests.swift >> "$work/Panel.swift"
swiftc "$work/Panel.swift" Sessions/*.swift -o "$work/ScopeCheck"
"$work/ScopeCheck" "$work"
