#!/bin/bash
# Draws the Blackhole mark (Tools/IconGen/main.swift) and writes the iPhone and Mac app icons, the menu bar
# glyphs and docs/logo/icon-1024.png. Safe to run again: it overwrites the same files.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUILD="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$BUILD"' EXIT
/usr/bin/nice -n 10 /usr/bin/xcrun swiftc -O "$ROOT/Tools/IconGen/main.swift" -o "$BUILD/icongen"
"$BUILD/icongen" "$ROOT"
