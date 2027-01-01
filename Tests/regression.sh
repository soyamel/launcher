#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
focus=yes
case "${1:-}" in
    '') ;;
    --skip-focus) focus=no ;;
    *) echo "Usage: $0 [--skip-focus]" >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
passed=0
failed=()
skipped=0
run_suite() {
    local name=$1 start=$SECONDS status
    shift
    printf '\n== %s ==\n' "$name"
    if "$@"; then
        passed=$((passed + 1))
        printf 'PASS %s (%ss)\n' "$name" "$((SECONDS-start))"
    else
        status=$?
        failed+=("$name")
        printf 'FAIL %s (exit %s, %ss)\n' "$name" "$status" "$((SECONDS-start))" >&2
    fi
}
# Run in series. Several AppKit fixtures briefly need the key window.
for suite in commands incognito translations layouts window-tiling restart session-updates session-scopes; do
    run_suite "$suite" bash "Tests/$suite.sh"
done
run_suite teams bash -euo pipefail -c '
    cat plugins/teams/{main.swift,Fixtures.swift.txt} > "$1/main.swift"
    swiftc -DFIXTURE plugins/messages/Contract.swift "$1/main.swift" -o "$1/teams"
    "$1/teams"
' _ "$work"
for plugin in codex claude teams wechat; do
    run_suite "package-$plugin" bash Tests/package.sh "$plugin"
done
if [[ $focus == yes ]]; then
    run_suite panel-recovery bash Tests/panel-recovery.sh
else
    skipped=1
    echo "SKIP panel-recovery (needs an unlocked desktop)"
fi
run_suite incognito-asan bash Tests/incognito.sh --asan
run_suite stress bash Tests/stress.sh
printf '\n%s passed, %s failed, %s skipped in %ss\n' "$passed" "${#failed[@]}" "$skipped" "$SECONDS"
if (( ${#failed[@]} )); then
    printf 'Failed suites: %s\n' "${failed[*]}" >&2
    exit 1
fi
