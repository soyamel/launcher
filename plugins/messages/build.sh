#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
  wechat) name=WeChat ;;
  teams) name=Teams ;;
  *) echo "Usage: $0 wechat|teams [output directory]" >&2; exit 2 ;;
esac
out="${2:-$PWD/../build/messages}"
dst="$out/$name.launcherplugin"
mkdir -p "$dst"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/arm64" "$tmp/x86_64"; rmdir "$tmp"' EXIT
for arch in arm64 x86_64; do
    swiftc -O -target "$arch-apple-macosx14.0" messages/Contract.swift "$1/main.swift" -o "$tmp/$arch"
done
lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$dst/run"
cp "$1/manifest.json" "$dst/"
codesign --force --sign "${SIGN_ID:--}" --identifier "com.johnzhang.launcher.$name" "$dst/run"
ditto -c -k --norsrc --keepParent "$dst" "$dst.zip"
