#!/bin/bash
# One-time admin step that lets the Blackhole menu bar app keep this Mac awake with the lid closed.
# macOS only stops lid-close sleep through `pmset disablesleep`, and that needs root. This installs
# /etc/sudoers.d/blackhole with exactly one rule: your user may run these two commands as root without a password,
# and nothing else:
#   /usr/bin/pmset -a disablesleep 0
#   /usr/bin/pmset -a disablesleep 1
#
#   scripts/enable-lid-awake.sh             install the rule (asks for this Mac's password once)
#   scripts/enable-lid-awake.sh --remove    delete the rule and set disablesleep back to 0
#   scripts/enable-lid-awake.sh --check     exit 0 if the rule is in place and works, 1 if not; changes nothing
#   scripts/enable-lid-awake.sh --dry-run   print the rule and what would be run; changes nothing
#
# The one privileged command is ${SUDO:-sudo}; a caller can pass SUDO="sudo -S -p ''" and feed the password on stdin.
set -euo pipefail

FILE=/etc/sudoers.d/blackhole
PMSET=/usr/bin/pmset
SUDO_CMD="${SUDO:-sudo}"
mode=install
tmp=""

say() { printf 'enable-lid-awake.sh: %s\n' "$*"; }
cleanup() { if [ -n "$tmp" ]; then /bin/rm -f "$tmp"; fi; }
trap cleanup EXIT

while [ $# -gt 0 ]; do
  case "$1" in
    --remove) mode=remove ;;
    --check) mode=check ;;
    --dry-run) mode=dry ;;
    -h|--help) /usr/bin/awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
    *) say "unknown option: $1"; exit 64 ;;
  esac
  shift
done

if [ "$mode" = check ]; then
  /usr/bin/sudo -n -l "$PMSET" -a disablesleep 1 >/dev/null 2>&1
  exit $?
fi

# The name is written into a sudoers file, so it must be plain.
user="$(/usr/bin/id -un)"
case "$user" in
  ''|*[!A-Za-z0-9._-]*) say "refusing user name '$user': only letters, digits, dot, dash and underscore are allowed."; exit 65 ;;
esac
rule="$user ALL=(root) NOPASSWD: $PMSET -a disablesleep 0, $PMSET -a disablesleep 1"

if [ "$mode" = remove ]; then
  # shellcheck disable=SC2086 # $SUDO_CMD is a command plus options on purpose
  $SUDO_CMD "$PMSET" -a disablesleep 0
  # shellcheck disable=SC2086
  $SUDO_CMD /bin/rm -f "$FILE"
  say "removed $FILE and set disablesleep to 0."
  exit 0
fi

if [ "$mode" = dry ]; then
  say "would write this rule to $FILE (mode 0440, root:wheel):"
  printf '%s\n' "$rule"
  exit 0
fi

tmp="$(/usr/bin/mktemp -t blackhole-sudoers)"
printf '%s\n' "$rule" > "$tmp"
/usr/sbin/visudo -cf "$tmp" >/dev/null || { say "the generated rule did not validate; nothing installed."; exit 1; }
say "installing $FILE (your Mac's password may be asked):"
# shellcheck disable=SC2086
$SUDO_CMD /usr/bin/install -m 0440 -o root -g wheel "$tmp" "$FILE"
say "done: the menu bar app can now keep this Mac awake with the lid closed."
