#!/bin/bash
# One-time setup of Blackhole on this Mac and your iPhone:
#   1. xcodegen, via Homebrew, if missing
#   2. Config/Local.xcconfig: your team and bundle ID prefix, this Mac's tailnet name, the pairing token
#                                                                                      (scripts/configure.sh)
#   3. the app icons                                                                  (scripts/make-icons.sh)
#   4. the Mac hub in the menu bar, started at login, and the renewal check          (scripts/install-mac.sh)
#      (and an offer to keep the Mac awake with the lid closed                       (scripts/enable-lid-awake.sh))
#   5. the iPhone app, built, signed with your Personal Team and installed           (scripts/renew.sh --from-tree)
#
#   scripts/install.sh [--team ABCDE12345] [--prefix io.github.you] [--skip-phone]
#   scripts/install.sh --mac-only   set up just this Mac (steps 1 to 4, but no renewal check): how you add another
#                                   Mac. Open Blackhole on your iPhone afterwards; the Mac appears by itself.
#   scripts/install.sh --dry-run    print the plan (add the other options to see theirs); change nothing
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
team_args=()
phone=1
mac_only=0
dry=0

while [ $# -gt 0 ]; do
  case "$1" in
    --team) team_args+=(--team "${2:-}"); shift ;;
    --prefix) team_args+=(--prefix "${2:-}"); shift ;;
    --skip-phone) phone=0 ;;
    --mac-only) mac_only=1; phone=0 ;;
    --dry-run) dry=1 ;;
    -h|--help) /usr/bin/awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
    *) echo "install.sh: unknown option $1"; exit 64 ;;
  esac
  shift
done

mac_args=()
[ "$mac_only" -eq 1 ] && mac_args+=(--no-renew)
if [ "$dry" -eq 1 ]; then
  echo "install.sh plan:"
  command -v xcodegen >/dev/null || echo "  brew install xcodegen"
  echo "  scripts/configure.sh ${team_args[*]+${team_args[*]}}"
  echo "  scripts/make-icons.sh"
  echo "  scripts/install-mac.sh ${mac_args[*]+${mac_args[*]}} --dry-run, which would:"
  "$ROOT/scripts/install-mac.sh" ${mac_args[@]+"${mac_args[@]}"} --dry-run | /usr/bin/sed 's/^/    /'
  if [ "$phone" -eq 1 ]; then echo "  scripts/renew.sh --from-tree --reason manual   (builds and installs the iPhone app)"
  else echo "  no iPhone build"; fi
  exit 0
fi

command -v xcodegen >/dev/null || HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen
"$ROOT/scripts/configure.sh" ${team_args[@]+"${team_args[@]}"}
"$ROOT/scripts/make-icons.sh"
"$ROOT/scripts/install-mac.sh" ${mac_args[@]+"${mac_args[@]}"}
if [ "$phone" -eq 1 ]; then
  "$ROOT/scripts/renew.sh" --from-tree --reason manual
fi
echo
if [ "$mac_only" -eq 1 ]; then
  echo "This Mac is set up: Blackhole is in the menu bar and starts at login. No iPhone app was built here."
  echo "Next: allow Blackhole under Screen & System Audio Recording and Accessibility in System Settings,"
  echo "then open Blackhole on your iPhone; this Mac appears by itself."
else
  echo "Blackhole is set up on this Mac and, unless you skipped it, on your iPhone, and the renewal check keeps it signed."
  echo "Next: allow Blackhole under Screen & System Audio Recording and Accessibility in System Settings, then open"
  echo "Blackhole on your iPhone; it connects to this Mac over Tailscale."
  echo "If iOS says the developer isn't trusted: Settings › General › VPN & Device Management › your Apple ID › Trust."
fi
