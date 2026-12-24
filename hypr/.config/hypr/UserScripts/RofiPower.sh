#!/usr/bin/env bash
# Raw rofi power menu (replaces wlogout).
# Used by Ctrl+Alt+P, the Waybar power button and battery right-click.

scripts="$HOME/.config/hypr/scripts"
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
  *lock) "$scripts/LockScreen.sh" ;;
  *suspend) systemctl suspend ;;
  *"log out") confirm "log out" && "$scripts/Logout.sh" ;;
  *reboot) confirm "reboot" && { awww kill >/dev/null 2>&1; systemctl reboot; } ;;
  *"shut down") confirm "shut down" && { awww kill >/dev/null 2>&1; systemctl poweroff; } ;;
esac
