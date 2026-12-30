#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for suite in commands layouts incognito translations session-updates session-scopes; do
    echo "Running $suite"
    bash "Tests/$suite.sh"
done
cat plugins/teams/{main.swift,Fixtures.swift.txt} > "$work/main.swift"
swiftc -DFIXTURE plugins/messages/Contract.swift "$work/main.swift" -o "$work/teams"
"$work/teams"
if [[ "${1:-}" == --skip-focus ]]; then
    echo 'SKIP: foreground focus. Run Tests/panel-recovery.sh on an unlocked desktop.'
else
    bash Tests/panel-recovery.sh
fi
