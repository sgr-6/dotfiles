#!/usr/bin/env bash
# Terminal tools in a floating window (window rule: class hyprset.tui).
# Used by the bar clicks and the settings menu instead of GNOME and GUI apps.
#   Tool.sh monitor   btop: processes, CPU, memory, disks, network
#   Tool.sh disk      gdu: what takes the space on /
#   Tool.sh mixer     wiremix on the output devices (speakers, headphones)
#   Tool.sh mic       wiremix on the input devices (microphones)
#   Tool.sh wifi      nmtui: every NetworkManager option
case "${1:-}" in
  monitor) cmd=(btop); pkg=btop ;;
  disk) cmd=(gdu /); pkg=gdu ;;
  mixer) cmd=(wiremix --tab output); pkg=wiremix ;;
  mic) cmd=(wiremix --tab input); pkg=wiremix ;;
  wifi) cmd=(nmtui); pkg=NetworkManager-tui ;;
  *) sed -n '2,8p' "$0" >&2; exit 1 ;;
esac
if ! command -v "${cmd[0]}" >/dev/null; then
  notify-send -u normal -a settings "${cmd[0]} is not installed" "sudo dnf install $pkg"
  exit 1
fi
exec setsid -f kitty --class hyprset.tui --title "$1" "${cmd[@]}" >/dev/null 2>&1
