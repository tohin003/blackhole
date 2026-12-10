#!/bin/bash
# One-time admin step that lets the Blackhole menu bar app keep this Mac awake with the lid closed.
# macOS only stops lid-close sleep through `pmset disablesleep`, and that needs root. This installs
# /etc/sudoers.d/blackhole with exactly one rule: your user (named by its user ID) may run these two commands as root
# without a password, and nothing else:
#   /usr/bin/pmset -a disablesleep 0
#   /usr/bin/pmset -a disablesleep 1
#
#   scripts/enable-lid-awake.sh             install the rule (asks for this Mac's password once)
#   scripts/enable-lid-awake.sh --remove    delete the rule and set disablesleep back to 0
#   scripts/enable-lid-awake.sh --check     exit 0 if the rule is in place and works, 1 if not; changes nothing
#   scripts/enable-lid-awake.sh --dry-run   print the rule and the root step that would install it; changes nothing
#   --password-stdin                        with install or --remove: read the password from standard input (one
#                                           line) instead of asking on the terminal
#
# Run it as yourself, not as root or with sudo. All the root work is one sudo call: it writes the rule under a name
# sudo ignores, checks it with visudo, and only then moves it into place.
set -euo pipefail

FILE=/etc/sudoers.d/blackhole
PMSET=/usr/bin/pmset
SUDO=(/usr/bin/sudo)
mode=install

# Run by root as /bin/sh -c, with the rule as $1 and $FILE as $2. Only root can write in /etc/sudoers.d, and sudo
# skips file names with a dot, so nothing another process can change is read after the password is given.
# shellcheck disable=SC2016 # expands in root's shell, not here
INSTALL_STEP='set -e
umask 077
new=/etc/sudoers.d/.blackhole.new
/bin/rm -f "$new"
printf "%s\n" "$1" > "$new"
/usr/sbin/chown root:wheel "$new"
/bin/chmod 0440 "$new"
if ! /usr/sbin/visudo -cf "$new" >/dev/null; then /bin/rm -f "$new"; exit 1; fi
/bin/mv -f "$new" "$2"'
# Run by root as /bin/sh -c, with $FILE as $1. The rule and a leftover from an interrupted install go whatever the
# reset returns; "ran" says the password was accepted, and the exit status is the reset's.
# shellcheck disable=SC2016
REMOVE_STEP='/usr/bin/pmset -a disablesleep 0 >&2
status=$?
/bin/rm -f "$1" /etc/sudoers.d/.blackhole.new
echo ran
exit $status'

say() { printf 'enable-lid-awake.sh: %s\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --remove) mode=remove ;;
    --check) mode=check ;;
    --dry-run) mode=dry ;;
    --password-stdin) SUDO=(/usr/bin/sudo -S -p '') ;;
    -h|--help) /usr/bin/awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
    *) say "unknown option: $1"; exit 64 ;;
  esac
  shift
done

# The rule is for whoever runs this; for root it would be useless, and --check would always pass.
uid="$(/usr/bin/id -u)"
if [ "$uid" = 0 ]; then
  say "run this as your own user, not as root or with sudo; it asks for the password itself."
  exit 64
fi
case "$uid" in
  ''|*[!0-9]*) say "refusing user ID '$uid': it is written into a sudoers file and must be a number."; exit 65 ;;
esac

if [ "$mode" = check ]; then
  /usr/bin/sudo -n -l "$PMSET" -a disablesleep 1 >/dev/null 2>&1
  exit $?
fi

# "#uid" matches only that user; a name could be ALL or a User_Alias.
rule="#$uid ALL=(root) NOPASSWD: $PMSET -a disablesleep 0, $PMSET -a disablesleep 1"

if [ "$mode" = remove ]; then
  status=0
  ran="$("${SUDO[@]}" /bin/sh -c "$REMOVE_STEP" sh "$FILE")" || status=$?
  if [ "$ran" != ran ]; then
    say "nothing done: sudo refused (the password was not accepted, or this user may not use sudo)."
    exit 1
  fi
  if [ "$status" != 0 ]; then
    say "removed $FILE, but setting disablesleep back to 0 failed (pmset exited $status)."
    say "do it by hand: sudo $PMSET -a disablesleep 0"
    exit "$status"
  fi
  say "removed $FILE and set disablesleep to 0."
  exit 0
fi

if [ "$mode" = dry ]; then
  say "would write this rule to $FILE (mode 0440, root:wheel):"
  printf '%s\n' "$rule"
  say "with one root step: $(printf '%q ' "${SUDO[@]}")/bin/sh -c \"\$STEP\" sh \"\$RULE\" $FILE"
  say "where RULE is the line above and STEP is:"
  printf '%s\n' "$INSTALL_STEP"
  exit 0
fi

say "installing $FILE (your Mac's password may be asked):"
if ! "${SUDO[@]}" /bin/sh -c "$INSTALL_STEP" sh "$rule" "$FILE"; then
  say "nothing installed: the password was not accepted or the rule did not validate."
  exit 1
fi
say "done: the menu bar app can now keep this Mac awake with the lid closed."
