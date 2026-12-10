#!/bin/bash
# One xcodebuild at a time (this is an 8 GB Mac and several workers may build): waits for the lock, regenerates the
# project, then runs xcodebuild at low priority with two jobs. Usage: scripts/dev/xcb.sh <xcodebuild arguments>
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOCK="$ROOT/build/.xcodebuild.lock"
/bin/mkdir -p "$ROOT/build"
until /bin/mkdir "$LOCK" 2>/dev/null; do
  holder=$(/bin/cat "$LOCK/pid" 2>/dev/null)
  if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then /bin/rm -rf "$LOCK"; else /bin/sleep 5; fi
done
echo $$ > "$LOCK/pid"
trap '/bin/rm -rf "$LOCK"' EXIT
(cd "$ROOT" && /opt/homebrew/bin/xcodegen generate --quiet) || exit 1
cd "$ROOT" && /usr/bin/nice -n 15 /usr/bin/xcrun xcodebuild -project Blackhole.xcodeproj -jobs 2 "$@"
