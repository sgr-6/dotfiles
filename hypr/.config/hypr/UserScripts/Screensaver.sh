#!/usr/bin/env bash
# Terminal screensaver. hypridle starts it (Settings > power & idle > screensaver)
# and stops it again on mouse or touchpad movement (its on-resume); any key closes
# it too. The lock and screen-off timers still run on time behind it.
#
#   Screensaver.sh start     start it unless the screen is locked or it already runs
#   Screensaver.sh preview   start it now (from the settings menu)
#   Screensaver.sh stop      close it
CLASS=hyprset.screensaver

running() { pgrep -f -- "--class $CLASS" >/dev/null; }

start() {
  running && return 0
  local effects=()
  command -v cbonsai >/dev/null && effects+=("cbonsai -S -L 48 -t 0.04")
  command -v cmatrix >/dev/null && effects+=("cmatrix -s -b -u 6 -C white")
  [ ${#effects[@]} -eq 0 ] && effects+=("'$0' clock")
  local pick=${effects[RANDOM % ${#effects[@]}]}
  setsid -f kitty --class "$CLASS" --start-as fullscreen \
    -o background=#000000 -o foreground=#b0b0b0 -o window_padding_width=0 \
    -o confirm_os_window_close=0 -o cursor_blink_interval=0 \
    sh -c "$pick" >/dev/null 2>&1
}

clock() { # fallback when neither cbonsai nor cmatrix is installed
  tput civis; trap 'tput cnorm' EXIT
  while :; do
    clear
    printf '\n%.0s' $(seq $(( $(tput lines) / 2 - 1 )))
    printf '%*s\n' $(( ($(tput cols) + 5) / 2 )) "$(date +%H:%M)"
    read -rsn1 -t 5 && break
  done
}

case "${1:-}" in
  start) pgrep -x hyprlock >/dev/null || start ;;
  preview) start ;;
  stop) pkill -f -- "--class $CLASS" ;;
  clock) clock ;;
  *) echo "usage: $0 start|preview|stop" >&2; exit 1 ;;
esac
