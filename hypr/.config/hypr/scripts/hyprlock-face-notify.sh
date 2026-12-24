#!/usr/bin/env bash
# hyprlock-face-notify.sh - lock with hyprlock; face unlock runs beside the password field.
#
# Run by hypridle (lock_cmd) and LockScreen.sh; arguments go to hyprlock. hyprlock asks for the
# password at once while hyprlock-face-watch.sh scans your face: whichever is first unlocks.
# Afterwards this stops a scan that is still running (camera off) and, when your face unlocked
# the screen, shows "Face unlock successful".
set -u

mark=/run/user/$(id -u)/howdy-face-last-ok   # howdy-face-check touches it on every face match
start=$(date +%s)

hyprlock "$@" &
pid=$!
"$HOME/.config/hypr/scripts/hyprlock-face-watch.sh" --lock "$pid" &
watch=$!

status=0
wait "$pid" || status=$?
# the password was first: stop the scans still running (camera off), also one that hypridle
# started after a resume or when you came back
kill -TERM "$watch" 2>/dev/null
pkill -TERM -u "$(id -u)" -f 'hyprlock-face-watch\.sh --(resume|return)' 2>/dev/null
wait "$watch" 2>/dev/null

show_notice() {
  local overlay="$HOME/.config/quickshell/face-notice"
  if command -v quickshell >/dev/null 2>&1 && [ -f "$overlay/shell.qml" ]; then
    setsid timeout 5s quickshell -n -p "$overlay" >/dev/null 2>&1 &
    return 0
  fi
  if command -v hyprctl >/dev/null 2>&1; then
    hyprctl notify -1 4000 "rgb(ffffff)" "Face unlock successful" >/dev/null 2>&1 && return 0
  fi
  if command -v notify-send >/dev/null 2>&1; then
    notify-send -a "Face Unlock" "Face unlock successful" "Welcome back" && return 0
  fi
  return 1
}

if (( status == 0 )) && [[ -e $mark ]] && (( $(stat -c %Y "$mark") >= start )); then
  show_notice || true
fi

exit "$status"
