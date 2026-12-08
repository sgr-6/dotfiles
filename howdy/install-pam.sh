#!/usr/bin/env bash
# install-pam.sh - install the hyprlock PAM stack from this folder (see README.md).
#
#   sudo ./install-pam.sh            install (backup first; auto-restore on any failure)
#   sudo ./install-pam.sh --dry-run  show what would change
#
# Fail-safe by design: if the helper is ever missing or fails, pam_exec just skips the
# re-scan and the normal password check runs, so the password always still works.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
PAM_FILE=/etc/pam.d/hyprlock
HELPER=/usr/local/libexec/pam-empty-authtok
BACKUP=/var/backups/howdy/$(date +%Y%m%d-%H%M%S)
DRY=0; [[ ${1:-} == --dry-run ]] && DRY=1
say() { printf '%s\n' "$*"; }

(( EUID == 0 )) || { say "run with sudo"; exit 1; }
: "${SUDO_USER:?run with sudo from your own user}"
rpm -q howdy >/dev/null 2>&1 || command -v howdy >/dev/null || { say "Howdy is not installed"; exit 1; }
[[ -f /usr/lib64/security/pam_howdy.so || -f /usr/lib/security/pam_howdy.so ]] || { say "pam_howdy.so not found"; exit 1; }

say "Checking the stack with the real PAM modules (sandbox)..."
sudo -u "$SUDO_USER" /usr/bin/python3 -I tests/test_pam_stack.py | tail -1
say ""
if [[ -f $PAM_FILE ]]; then
  say "Change to $PAM_FILE:"; diff -u "$PAM_FILE" pam.d/hyprlock || true
fi
(( DRY )) && { say "[dry-run] nothing changed"; exit 0; }

say "Backing up to $BACKUP"
install -d -m 0700 "$BACKUP"
[[ -d /etc/howdy ]] && cp -a /etc/howdy "$BACKUP/howdy"
[[ -f $PAM_FILE ]] && cp -a "$PAM_FILE" "$BACKUP/pam.d-hyprlock"
restore() {
  say "FAILED - restoring $PAM_FILE"
  if [[ -f $BACKUP/pam.d-hyprlock ]]; then cp -a "$BACKUP/pam.d-hyprlock" "$PAM_FILE"; else rm -f "$PAM_FILE"; fi
}
trap 'rc=$?; (( rc == 0 )) || restore' EXIT

install -D -o root -g root -m 0755 libexec/pam-empty-authtok "$HELPER"
tmp=$(mktemp /etc/pam.d/.hyprlock.XXXXXX)
cp pam.d/hyprlock "$tmp"; chown root:root "$tmp"; chmod 0644 "$tmp"; mv -f "$tmp" "$PAM_FILE"
command -v restorecon >/dev/null && restorecon -F "$HELPER" "$PAM_FILE"

cmp -s pam.d/hyprlock "$PAM_FILE" || { say "verify: $PAM_FILE differs"; exit 1; }
printf '\0' | sudo -u "$SUDO_USER" "$HELPER" || { say "verify: helper does not run as $SUDO_USER"; exit 1; }
printf 'x\0' | sudo -u "$SUDO_USER" "$HELPER" && { say "verify: helper accepted a non-empty password"; exit 1; }
say "Installed. Undo with: sudo cp -a $BACKUP/pam.d-hyprlock $PAM_FILE"
