#!/usr/bin/env bash
# Show/hide the Quickshell music card (~/.config/quickshell/musiccard)
# right under the Waybar "now playing" module, where the mouse clicked.

x=$(hyprctl cursorpos 2>/dev/null | cut -d, -f1 | tr -dc '0-9')
x=$(( ${x:-70} - 70 ))
[ "$x" -lt 6 ] && x=6

call() { qs -c musiccard ipc call card toggle "$x" >/dev/null 2>&1; }

if ! call; then
  # Not running yet: start it in the background, then ask again.
  setsid -f qs -c musiccard -n >/dev/null 2>&1 </dev/null
  for _ in $(seq 1 20); do
    sleep 0.15
    call && exit 0
  done
  notify-send "Music card" "Quickshell could not start the music card" 2>/dev/null
fi
