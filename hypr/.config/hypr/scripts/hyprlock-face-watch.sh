#!/usr/bin/env bash
# hyprlock-face-watch.sh - face unlock beside the hyprlock password field.
#
#   hyprlock-face-watch.sh --lock PID   right after hyprlock starts (hyprlock-face-notify.sh)
#   hyprlock-face-watch.sh --resume     after suspend (hypridle after_sleep_cmd); waits for the camera
#   hyprlock-face-watch.sh --return     you came back to the lock screen (hypridle on-resume)
#
# /etc/pam.d/hyprlock asks for the password at once. This runs one Howdy face check at the same
# time, outside PAM (/usr/local/libexec/howdy-face-check, as you), and unlocks hyprlock with
# SIGUSR1 when your face matches. The password works the whole time: whichever is first unlocks.
# Nothing happens when hyprlock isn't running, while the system is going to sleep (the --resume
# call scans after it instead), or when Howdy says no (lid closed, disabled). One watcher at a
# time (flock); howdy-face-check's own camera lock keeps it apart from an Enter-on-empty scan.
# SIGTERM stops a running scan, so the camera goes off at once (the lock wrapper does that to every
# watcher when the password was first). Replaces hyprlock-face-retry.sh (pressed Enter via ydotool).
set -u
CHECK=${HOWDY_FACE_CHECK:-/usr/local/libexec/howdy-face-check}   # override for tests only
RUN=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
mode=${1:---return}
pid=${2:-}

log() { logger -t hyprlock-face -- "${mode#--}: $*" 2>/dev/null || true; }

[[ -x $CHECK ]] || { log "$CHECK missing: run dotfiles/howdy/install-pam.sh"; exit 0; }
[[ -n $pid ]] || pid=$(pidof -s hyprlock) || exit 0

exec 8>"$RUN/hyprlock-face-watch.lock"
if [[ $mode == --lock ]]; then
  flock -n 8 || exit 0
else
  flock -w 15 8 || exit 0   # let a scan that is already running finish first
fi

scan=
stop() {
  if [[ -n $scan ]]; then
    kill -TERM "$scan" 2>/dev/null
    wait "$scan" 2>/dev/null
    log "scan stopped: hyprlock closed first (password)"
  fi
  exit 0
}
trap stop TERM INT HUP

alive() { kill -0 "$pid" 2>/dev/null; }
ready() {   # hyprlock catches SIGUSR1 (until it does, SIGUSR1 would kill it instead of unlocking)
  local mask
  mask=$(awk '$1 == "SigCgt:" { print $2 }' "/proc/$pid/status" 2>/dev/null)
  [[ -n $mask ]] && (( (16#$mask >> 9) & 1 ))
}
going_to_sleep() {
  [[ $(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
      org.freedesktop.login1.Manager PreparingForSleep 2>/dev/null) == "b true" ]]
}

for ((i = 0; i < 100; i++)); do ready && break; alive || exit 0; sleep 0.05; done
ready || { log "hyprlock $pid does not catch SIGUSR1 yet, no scan"; exit 0; }
[[ $mode == --lock ]] && going_to_sleep && exit 0   # locked for suspend: --resume scans afterwards

case $mode in --resume) tries=8 ;; *) tries=2 ;; esac
for ((i = 1; i <= tries; i++)); do
  alive || exit 0
  "$CHECK" 8>&- &
  scan=$!
  wait "$scan"
  rc=$?
  scan=
  case $rc in
    0)
      alive || exit 0
      kill -USR1 "$pid"
      # a scan inside hyprlock's PAM (stacks before 2026-12-25) is not needed any more; the
      # --background scan of an Enter on the empty field stops by itself once hyprlock exits
      pkill -TERM -P "$pid" -f 'libexec/howdy-face-check' 2>/dev/null
      log "face matched, unlocked"
      exit 0 ;;
    14 | 21) sleep 1.25 ;;   # camera not back yet after resume, or busy: try again
    *) exit 0 ;;             # no match, too dark, lid closed: the password field is there
  esac
done
exit 0
