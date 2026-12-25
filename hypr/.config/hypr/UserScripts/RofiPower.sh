#!/usr/bin/env bash
# Raw rofi power menu (replaces wlogout).
# Used by Ctrl+Alt+P, the Waybar power button and battery right-click.

scripts="$HOME/.config/hypr/scripts"
# lock and log out show the live dashboard for 2 s first, restart and power off the shutdown
# log for 3 s (Esc on either cancels; Settings > power & idle > before lock / power).
# Suspend stays instant.
exit_via() { "$HOME/.config/hypr/UserScripts/Screensaver.sh" exit "$1"; }
theme="$HOME/.config/hypr/rofi/raw-menu.rasi"
menu() { rofi -dmenu -i -no-custom -hover-select -me-select-entry '' -me-accept-entry MousePrimary -theme "$theme" "$@"; }

# Pressing the key again closes the menu.
if pgrep -x rofi >/dev/null; then
  pkill -x rofi
  exit 0
fi

confirm() {
  [ "$(printf '󰜺  no\n󰄬  yes\n' | menu -p "$1?" -theme-str 'window {width: 200px;}')" = "󰄬  yes" ]
}

choice=$(printf '%s\n' \
  "󰌾  lock" \
  "󰤄  suspend" \
  "󰍃  log out" \
  "󰜉  reboot" \
  "󰐥  shut down" |
  menu -p "power")

case "$choice" in
  *lock) exit_via lock ;;
  *suspend) systemctl suspend ;;
  *"log out") confirm "log out" && exit_via logout ;;
  *reboot) confirm "reboot" && exit_via reboot ;;
  *"shut down") confirm "shut down" && exit_via poweroff ;;
esac
