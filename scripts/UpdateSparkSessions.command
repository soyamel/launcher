#!/bin/bash
# Update the installed Codex provider and rebuild Spark without changing plugin preferences.
set -euo pipefail
cd "$(dirname "$0")/.."
base="$HOME/Library/Application Support/Launcher/Plugins"
plugin="$base/Codex.launcherplugin"
if [[ ! -d "$plugin" || -L "$plugin" || ! -x "$plugin/run" ||
      "$(plutil -extract name raw "$plugin/manifest.json")" != "Codex" ||
      "$(plutil -extract command raw "$plugin/manifest.json")" != "ss" ]]; then
    echo "Expected the installed Codex session plugin at $plugin. Nothing changed."
    exit 1
fi
work=$(mktemp -d "$base/.spark-sessions.XXXXXXXX")
restore() {
    if [[ -d "$work/previous" ]]; then
        if [[ -d "$plugin" ]]; then mv "$plugin" "$work/failed"; fi
        mv "$work/previous" "$plugin"
    fi
    rm -rf "$work"
}
trap restore EXIT
bash plugins/codex/build.sh "$work"
codesign --verify --strict "$work/Codex.launcherplugin/run"
mv "$plugin" "$work/previous"
mv "$work/Codex.launcherplugin" "$plugin"
bash install.command
mv "$work/previous" "$work/replaced"
echo "Codex session plugin updated."
