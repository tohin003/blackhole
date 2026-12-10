#!/bin/bash
# Removes Blackhole from this Mac: stops the hub and the renewal check, removes their LaunchAgents and the app, and
# sets disablesleep back to 0 when the sudoers rule allows it without a password.
#   scripts/uninstall.sh          keeps ~/.blackhole (token, renewal state), the logs and the sudoers rule
#   scripts/uninstall.sh --all    also removes ~/.blackhole, ~/Library/Logs/Blackhole and /etc/sudoers.d/blackhole
#                                 (that needs this Mac's password, so it is skipped when there is no terminal)
# The iPhone app stays until you delete it on the phone.
set -euo pipefail
case "$#:${1:-}" in
  0:|1:--all) ;;
  1:-h|1:--help) /usr/bin/awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
  *) echo "uninstall.sh: unknown option $*"; exit 64 ;;
esac
DOMAIN="gui/$(/usr/bin/id -u)"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX=$(/usr/bin/sed -n 's/^BLACKHOLE_BUNDLE_PREFIX *= *\([A-Za-z0-9.-]*\).*/\1/p' "$ROOT_DIR/Config/Local.xcconfig" "$ROOT_DIR/Config/Base.xcconfig" 2>/dev/null | /usr/bin/head -1)
for label in "${PREFIX:-io.github.blackhole}.BlackholeMac" "${PREFIX:-io.github.blackhole}.Blackhole.renew"; do
  /bin/launchctl bootout "$DOMAIN/$label" >/dev/null 2>&1 || true
  /bin/rm -f "$HOME/Library/LaunchAgents/$label.plist"
done
/bin/rm -rf "$HOME/Applications/Blackhole.app"
/usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 >/dev/null 2>&1 || true
if [ "${1:-}" = "--all" ]; then
  /bin/rm -rf "$HOME/.blackhole" "$HOME/Library/Logs/Blackhole"
  if [ -e /etc/sudoers.d/blackhole ]; then
    if [ -t 0 ] && [ -t 1 ]; then
      echo "uninstall.sh: removing /etc/sudoers.d/blackhole needs this Mac's password."
      "$ROOT_DIR/scripts/enable-lid-awake.sh" --remove || echo "uninstall.sh: could not remove it; run scripts/enable-lid-awake.sh --remove later."
    else
      echo "uninstall.sh: not in a terminal, so /etc/sudoers.d/blackhole stays; run scripts/enable-lid-awake.sh --remove."
    fi
  fi
fi
echo "uninstall.sh: removed."
