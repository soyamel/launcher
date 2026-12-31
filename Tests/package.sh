#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$1" in
    codex|claude) SIGN_IDENTITY=- bash "plugins/$1/build.sh" "$work" ;;
    teams|wechat) SIGN_ID=- bash plugins/messages/build.sh "$1" "$work" ;;
    *) exit 2 ;;
esac
archives=("$work"/*.launcherplugin.zip)
[[ ${#archives[@]} -eq 1 ]]
unzip -tq "${archives[0]}"
ditto -x -k "${archives[0]}" "$work/unpacked"
bundle="$work/unpacked/$(basename "${archives[0]}" .zip)"
cmp "plugins/$1/manifest.json" "$bundle/manifest.json"
python3 - "$1" "$bundle/manifest.json" <<'PY'
import json, sys
with open(sys.argv[2], encoding="utf8") as stream:
    manifest = json.load(stream)
expected = {"codex": ("ss", "sc"), "claude": ("ss", "sa"),
            "teams": ("messages", "tm"), "wechat": ("messages", "wx")}
command, keyword = expected[sys.argv[1]]
if manifest["command"] != command or keyword not in [manifest.get("shortcut"), *manifest.get("aliases", [])]:
    sys.exit("Wrong plugin command or shortcut")
if not manifest["name"] or not manifest["version"] or not manifest["capabilities"]:
    sys.exit("Incomplete plugin metadata")
PY
test -x "$bundle/run"
codesign --verify --strict "$bundle/run"
case "$1" in
    teams|wechat) lipo "$bundle/run" -verify_arch arm64 x86_64 ;;
esac
