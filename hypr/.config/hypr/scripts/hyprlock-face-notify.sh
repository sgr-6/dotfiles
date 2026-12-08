#!/usr/bin/env bash
set -u

start="$(date --iso-8601=seconds)"
hyprlock "$@" &
pid=$!

status=0
wait "$pid" || status=$?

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

face_approved() {
  journalctl -q -t pam_howdy _PID="$pid" --since="$start" -o cat 2>/dev/null |
    grep -q 'Login approved'
}

# journald may not have flushed pam_howdy's line yet when hyprlock exits: retry briefly
if command -v journalctl >/dev/null 2>&1; then
  for _ in 1 2 3 4 5; do
    if face_approved; then show_notice || true; break; fi
    sleep 0.2
  done
fi

exit "$status"
