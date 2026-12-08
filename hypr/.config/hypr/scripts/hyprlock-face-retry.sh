#!/usr/bin/env bash
# hyprlock-face-retry.sh - re-run Howdy on the lock screen after resume.
#
# Why: before suspend, hypridle locks the session; hyprlock starts PAM at once and
# pam_howdy fails because the USB camera is already powering down ("not possible to
# open camera"). hyprlock then waits at the password prompt. After resume this waits
# for the camera to come back and for any running scan to finish, reads that hyprlock's
# verdict from the journal, and only if face auth has NOT succeeded submits one empty
# input (needs hyprlock general:ignore_empty_input = false). With /etc/pam.d/hyprlock's
# empty-Enter rule (pam_exec + pam-empty-authtok) that runs Howdy again at once; without
# it, hyprlock fails the empty password and restarts PAM, which also re-scans.
#
# Called from hypridle after_sleep_cmd. Safe to run any time: it does nothing when
# hyprlock isn't running or face unlock already succeeded. Single instance (flock).
# Replaces an earlier version that pressed Enter twice on fixed timers.
set -u

LOG=${XDG_CACHE_HOME:-$HOME/.cache}/hyprlock-face-retry.log
SOCKET=${YDOTOOL_SOCKET:-/run/ydotoold.socket}
YDOTOOL=${YDOTOOL:-/usr/bin/ydotool}
CONFIG=/etc/howdy/config.ini
# exact command line pam_howdy spawns (anchored, so editors/viewers of the file don't match)
SCAN_RE=${HOWDY_SCAN_RE:-^/usr/bin/python3 /usr/share/howdy/compare\.py( |$)}
MAX_ATTEMPTS=2          # re-scans after resume (the 2nd only after a camera error)
CAM_WAIT=10             # seconds to wait for the camera to re-enumerate
SCAN_WAIT=15            # seconds to wait for a running Howdy scan to finish

mkdir -p "$(dirname "$LOG")" 2>/dev/null
log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG" 2>/dev/null; }
if [ -f "$LOG" ] && [ "$(wc -l <"$LOG")" -gt 500 ]; then
  tail -n 200 "$LOG" >"$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"
fi

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/hyprlock-face-retry.lock"
flock -n 9 || { log "already running, skip"; exit 0; }

pid=$(pidof -s hyprlock) || { log "hyprlock not running, skip"; exit 0; }
since=$(date '+%F %T' -d '-10 min')
cam=$(sed -n 's/^device_path[[:space:]]*=[[:space:]]*//p' "$CONFIG" 2>/dev/null)

verdict() {   # last pam_howdy result for this hyprlock (pam_unix lines share the tag)
  journalctl -q -t pam_howdy _PID="$pid" --since "$since" -o cat 2>/dev/null |
    grep -v '^pam_unix' | tail -n 1
}
scanning() { pgrep -f "$SCAN_RE" >/dev/null 2>&1; }
alive() { kill -0 "$pid" 2>/dev/null; }

wait_camera() {
  local i
  for ((i = 0; i < CAM_WAIT * 4; i++)); do
    if [ -n "$cam" ] && [ -e "$cam" ] && v4l2-ctl -d "$cam" --get-fmt-video >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}
wait_idle() {
  local i
  for ((i = 0; i < SCAN_WAIT * 4; i++)); do scanning || return 0; sleep 0.25; done
  return 1
}
submit_empty() {
  YDOTOOL_SOCKET="$SOCKET" "$YDOTOOL" key 42:1 42:0 >/dev/null 2>&1   # Shift: wake input
  sleep 0.3
  YDOTOOL_SOCKET="$SOCKET" "$YDOTOOL" key 28:1 28:0 >/dev/null 2>&1   # Enter: restart PAM
}

log "resume: hyprlock=$pid camera=${cam:-unset}"
if ! wait_camera; then log "camera not ready after ${CAM_WAIT}s, giving up"; exit 0; fi

for ((attempt = 1; attempt <= MAX_ATTEMPTS; attempt++)); do
  alive || { log "hyprlock gone (unlocked)"; exit 0; }
  wait_idle || { log "scan still running after ${SCAN_WAIT}s, leaving it"; exit 0; }
  v=$(verdict)
  if [ "$v" = "Login approved" ]; then log "already unlocked by face"; exit 0; fi
  log "attempt $attempt: last verdict='${v:-none}', re-scanning"
  submit_empty
  for ((i = 0; i < 12; i++)); do scanning && break; sleep 0.25; done   # scan starts
  wait_idle                                                           # scan ends
  sleep 0.3
  v=$(verdict)
  log "attempt $attempt result: '${v:-none}'"
  case $v in
    "Login approved") exit 0 ;;
    *camera*) continue ;;   # transient camera error: one more try
    *) break ;;             # no match / too dark: leave it to the user
  esac
done
exit 0
