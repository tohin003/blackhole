#!/bin/bash
# Removes Blackhole from this Mac: stops the hub and the renewal check, removes their LaunchAgents and the app.
#   scripts/uninstall.sh          keeps ~/.blackhole (token, renewal state) and the logs
#   scripts/uninstall.sh --all    also removes ~/.blackhole and ~/Library/Logs/Blackhole
# The iPhone app stays until you delete it on the phone.
set -euo pipefail
DOMAIN="gui/$(/usr/bin/id -u)"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX=$(/usr/bin/sed -n 's/^BLACKHOLE_BUNDLE_PREFIX *= *\([A-Za-z0-9.-]*\).*/\1/p' "$ROOT_DIR/Config/Local.xcconfig" "$ROOT_DIR/Config/Base.xcconfig" 2>/dev/null | /usr/bin/head -1)
for label in "${PREFIX:-io.github.blackhole}.BlackholeMac" "${PREFIX:-io.github.blackhole}.Blackhole.renew"; do
  /bin/launchctl bootout "$DOMAIN/$label" >/dev/null 2>&1 || true
  /bin/rm -f "$HOME/Library/LaunchAgents/$label.plist"
done
/bin/rm -rf "$HOME/Applications/Blackhole.app"
if [ "${1:-}" = "--all" ]; then
  /bin/rm -rf "$HOME/.blackhole" "$HOME/Library/Logs/Blackhole"
fi
echo "uninstall.sh: removed."
