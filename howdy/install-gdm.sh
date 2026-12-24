#!/usr/bin/env bash
# install-gdm.sh - face unlock for the GDM login screen and the GNOME lock screen.
#
#   sudo ./install-gdm.sh             install (backup first; auto-restore on any failure)
#   sudo ./install-gdm.sh --dry-run   show the change, touch nothing
#   sudo ./install-gdm.sh --remove    take the face block out again
#
# /etc/pam.d/gdm-password belongs to the gdm package, so this does not replace the file: it
# inserts the marked block from gdm/howdy-block.pam right after the pam_selinux_permit line
# (as Howdy's README.fedora says), and --remove deletes exactly that block. Re-running is safe.
# It also sets Howdy's [core] workaround = input in /etc/howdy/config.ini: pam_howdy then asks
# for the password while it scans, so face and password work at the same time.
#
# Fail-safe: any face failure, a missing camera or a missing helper falls through to the
# normal password prompt. Keep a terminal with `sudo -i` open the first time you try it.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
PAM_FILE=/etc/pam.d/gdm-password
HOWDY_CONF=/etc/howdy/config.ini
HELPER=/usr/local/libexec/pam-password-typed
OLD_HELPER=/usr/local/libexec/pam-empty-authtok   # used by the earlier one-after-the-other stacks
BLOCK=gdm/howdy-block.pam
BACKUP=/var/backups/howdy/$(date +%Y%m%d-%H%M%S)
MODE=install
case ${1:-} in --dry-run) MODE=dry ;; --remove) MODE=remove ;; "") ;; *) echo "unknown option: $1"; exit 1 ;; esac
say() { printf '%s\n' "$*"; }

(( EUID == 0 )) || { say "run with sudo"; exit 1; }
: "${SUDO_USER:?run with sudo from your own user}"
[[ -f $PAM_FILE ]] || { say "$PAM_FILE not found - is GDM installed?"; exit 1; }
[[ -f $HOWDY_CONF ]] || { say "$HOWDY_CONF not found - is Howdy installed?"; exit 1; }
[[ $(readlink -f /etc/systemd/system/display-manager.service 2>/dev/null) == */gdm.service ]] ||
  say "NOTE: GDM is not the selected display manager; the lock screen part still applies to GNOME."
semodule -l 2>/dev/null | grep -q howdy || say "WARNING: howdy SELinux module not loaded; GDM may not reach the camera."
grep -q 'pam_u2f\|pam_oath\|pam_sss.*require' "$PAM_FILE" &&
  { say "A second factor is configured in $PAM_FILE; adding face unlock would skip it. Refusing."; exit 1; }

# render: current file without any old block, then the block after pam_selinux_permit (or first auth)
render() {
  /usr/bin/python3 -I - "$PAM_FILE" "$BLOCK" "$1" <<'PY'
import sys
path, block, mode = sys.argv[1], open(sys.argv[2]).read(), sys.argv[3]
out, skip = [], False
for l in open(path).read().splitlines(keepends=True):
    if l.startswith("# >>> howdy face unlock"): skip = True; continue
    if l.startswith("# <<< howdy face unlock <<<"): skip = False; continue
    if not skip: out.append(l)
if mode == "install":
    idx = next((i + 1 for i, l in enumerate(out) if l.split()[:1] == ["auth"] and "pam_selinux_permit" in l), None)
    if idx is None:
        idx = next(i for i, l in enumerate(out) if l.split()[:1] == ["auth"])
    out[idx:idx] = [block]
sys.stdout.write("".join(out))
PY
}
NEW=$(mktemp); CONF_NEW=$(mktemp); trap 'rm -f "$NEW" "$CONF_NEW"' EXIT
if [[ $MODE == remove ]]; then render remove >"$NEW"; else render install >"$NEW"; fi
cat "$HOWDY_CONF" >"$CONF_NEW"
if [[ $MODE != remove ]]; then
  # [core] workaround = input: ask for the password while scanning
  sed -i -E '/^\[core\]/,/^\[/ s/^([[:space:]]*workaround[[:space:]]*=[[:space:]]*).*/\1input/' "$CONF_NEW"
  sed -n '/^\[core\]/,/^\[/p' "$CONF_NEW" | grep -Eq '^[[:space:]]*workaround[[:space:]]*=[[:space:]]*input[[:space:]]*$' ||
    { say "could not find [core] workaround in $HOWDY_CONF; nothing changed"; exit 1; }

  say "Checking the new gdm-password stack with the real PAM modules (sandbox)..."
  chmod 0644 "$NEW"
  sudo -u "$SUDO_USER" /usr/bin/python3 -I tests/test_pam_stack.py gdm "$NEW" | tail -1 | tee /dev/stderr | grep -q ' 0 failed' ||
    { say "sandbox test failed; nothing changed"; exit 1; }
fi
say ""; say "Change to $PAM_FILE:"; diff -u "$PAM_FILE" "$NEW" || true
if [[ $MODE != remove ]]; then say ""; say "Change to $HOWDY_CONF:"; diff -u "$HOWDY_CONF" "$CONF_NEW" || true; fi
[[ $MODE == dry ]] && { say "[dry-run] nothing changed"; exit 0; }
if cmp -s "$PAM_FILE" "$NEW" && cmp -s "$HOWDY_CONF" "$CONF_NEW" &&
   { [[ $MODE == remove ]] || cmp -s libexec/pam-password-typed "$HELPER"; }; then
  say "Already up to date."; exit 0
fi

say "Backing up to $BACKUP"
install -d -m 0700 "$BACKUP"
cp -a "$PAM_FILE" "$BACKUP/pam.d-gdm-password"
cp -a "$HOWDY_CONF" "$BACKUP/howdy-config.ini"
trap 'rc=$?; rm -f "$NEW" "$CONF_NEW"; (( rc == 0 )) || { say "FAILED - restoring $PAM_FILE and $HOWDY_CONF"; cp -a "$BACKUP/pam.d-gdm-password" "$PAM_FILE"; cp -a "$BACKUP/howdy-config.ini" "$HOWDY_CONF"; }' EXIT

replace() {   # $1 = target, $2 = new content file: atomic, keeps owner, mode and SELinux label
  local tmp
  tmp=$(mktemp "$(dirname "$1")/.$(basename "$1").XXXXXX")
  cat "$2" >"$tmp"; chown --reference="$1" "$tmp"; chmod --reference="$1" "$tmp"; mv -f "$tmp" "$1"
  command -v restorecon >/dev/null && restorecon -F "$1"
  cmp -s "$2" "$1" || { say "verify: $1 differs from what was rendered"; exit 1; }
}
if [[ $MODE == install ]]; then
  install -D -o root -g root -m 0755 libexec/pam-password-typed "$HELPER"
  command -v restorecon >/dev/null && restorecon -F "$HELPER"
  printf 'x\0' | "$HELPER" || { say "verify: helper rejected a typed password"; exit 1; }
  if printf '\0' | "$HELPER"; then say "verify: helper accepted an empty field"; exit 1; fi
  replace "$HOWDY_CONF" "$CONF_NEW"
fi
replace "$PAM_FILE" "$NEW"

if [[ $MODE == install ]]; then
  say "Installed. Lock the screen (Super+L) to try it; the login screen uses it from the next login."
else
  say "Removed the face block."
fi
# the earlier stacks' helper goes once no PAM file uses it (a copy stays in the backup)
if [[ -e $OLD_HELPER ]]; then
  if users=$(grep -rls -- "$OLD_HELPER" /etc/pam.d); then
    say "Keeping $OLD_HELPER for now: still used by $(echo $users)"
  else
    cp -a "$OLD_HELPER" "$BACKUP/" && rm -f -- "$OLD_HELPER" && say "Removed $OLD_HELPER (no longer used)"
  fi
fi
say "Undo: sudo cp -a $BACKUP/pam.d-gdm-password $PAM_FILE && sudo cp -a $BACKUP/howdy-config.ini $HOWDY_CONF"
