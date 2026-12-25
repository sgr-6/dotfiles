#!/usr/bin/env bash
# install-pam.sh - install the hyprlock PAM stack and its helpers from this folder (see README.md).
#
#   sudo ./install-pam.sh            install (backup first; auto-restore on any failure)
#   sudo ./install-pam.sh --dry-run  show what would change, touch nothing
#
# Fail-safe by design: if a helper is ever missing or fails, the password check still runs, so
# the password always works. The face scan beside the password field is the user-side
# hyprlock-face-watch.sh (stow package "hypr"), which uses the howdy-face-check installed here.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
PAM_FILE=/etc/pam.d/hyprlock
LIBEXEC=/usr/local/libexec
HELPERS=(pam-password-typed howdy-face-check)
OLD_HELPER=$LIBEXEC/pam-empty-authtok   # used by the earlier one-after-the-other stacks
BACKUP=/var/backups/howdy/$(date +%Y%m%d-%H%M%S)
DRY=0; [[ ${1:-} == --dry-run ]] && DRY=1
say() { printf '%s\n' "$*"; }

(( EUID == 0 )) || { say "run with sudo"; exit 1; }
: "${SUDO_USER:?run with sudo from your own user}"
rpm -q howdy >/dev/null 2>&1 || command -v howdy >/dev/null || { say "Howdy is not installed"; exit 1; }
[[ -f /usr/share/howdy/compare.py ]] || { say "/usr/share/howdy/compare.py not found"; exit 1; }

say "Checking the stack with the real PAM modules (sandbox)..."
sudo -u "$SUDO_USER" /usr/bin/python3 -I tests/test_pam_stack.py hyprlock pam.d/hyprlock | tail -1 | tee /dev/stderr | grep -q ' 0 failed' ||
  { say "sandbox test failed; nothing changed"; exit 1; }
say ""
if [[ -f $PAM_FILE ]]; then
  say "Change to $PAM_FILE:"; diff -u "$PAM_FILE" pam.d/hyprlock || true
fi
for h in "${HELPERS[@]}"; do cmp -s "libexec/$h" "$LIBEXEC/$h" || say "Install/update $LIBEXEC/$h"; done
(( DRY )) && { say "[dry-run] nothing changed"; exit 0; }

say "Backing up to $BACKUP"
install -d -m 0700 "$BACKUP"
[[ -f $PAM_FILE ]] && cp -a "$PAM_FILE" "$BACKUP/pam.d-hyprlock"
restore() {
  say "FAILED - restoring $PAM_FILE"
  if [[ -f $BACKUP/pam.d-hyprlock ]]; then cp -a "$BACKUP/pam.d-hyprlock" "$PAM_FILE"; else rm -f "$PAM_FILE"; fi
}
trap 'rc=$?; (( rc == 0 )) || restore' EXIT

for h in "${HELPERS[@]}"; do install -D -o root -g root -m 0755 "libexec/$h" "$LIBEXEC/$h"; done
tmp=$(mktemp /etc/pam.d/.hyprlock.XXXXXX)
cp pam.d/hyprlock "$tmp"; chown root:root "$tmp"; chmod 0644 "$tmp"; mv -f "$tmp" "$PAM_FILE"
command -v restorecon >/dev/null && restorecon -F "${HELPERS[@]/#/$LIBEXEC/}" "$PAM_FILE"

cmp -s pam.d/hyprlock "$PAM_FILE" || { say "verify: $PAM_FILE differs"; exit 1; }
printf 'x\0' | sudo -u "$SUDO_USER" "$LIBEXEC/pam-password-typed" || { say "verify: helper rejected a typed password"; exit 1; }
if printf '\0' | sudo -u "$SUDO_USER" "$LIBEXEC/pam-password-typed"; then say "verify: helper accepted an empty field"; exit 1; fi
sudo -u "$SUDO_USER" /usr/bin/python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$LIBEXEC/howdy-face-check" ||
  { say "verify: howdy-face-check does not parse"; exit 1; }
# an empty Enter must never keep hyprlock "checking": --background answers at once (and scans
# only for hyprlock, so this call starts no scan)
start=$(date +%s%N)
timeout 3 sudo -u "$SUDO_USER" "$LIBEXEC/howdy-face-check" --background </dev/null ||
  { say "verify: howdy-face-check --background failed"; exit 1; }
(( ($(date +%s%N) - start) / 1000000 < 1500 )) || { say "verify: howdy-face-check --background is slow"; exit 1; }
say "Installed. Lock the screen in Hyprland (Super+L) to try it."

# the earlier stacks' helper goes once no PAM file uses it (a copy stays in the backup)
if [[ -e $OLD_HELPER ]]; then
  if users=$(grep -rls -- "$OLD_HELPER" /etc/pam.d); then
    say "Keeping $OLD_HELPER for now: still used by $(echo $users)"
  else
    cp -a "$OLD_HELPER" "$BACKUP/" && rm -f -- "$OLD_HELPER" && say "Removed $OLD_HELPER (no longer used)"
  fi
fi
say "Undo: sudo cp -a $BACKUP/pam.d-hyprlock $PAM_FILE"
