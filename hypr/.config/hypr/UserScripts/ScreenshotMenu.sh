#!/usr/bin/env bash
# GNOME-style screenshot options (rofi). Opened by plain Print and by the
# screenshot button in the quick settings panel. Uses KooL's ScreenShot.sh,
# which saves to ~/Pictures/Screenshots and copies to the clipboard.

shot="$HOME/.config/hypr/scripts/ScreenShot.sh"
theme="$HOME/.config/hypr/rofi/raw-menu.rasi"

# Pressing Print again closes the menu.
if pgrep -x rofi >/dev/null; then
  pkill -x rofi
  exit 0
fi

timeout 1 swaync-client -cp >/dev/null 2>&1

choice=$(printf '%s\n' \
  "󰩭  area" \
  "󱂬  window" \
  "󰍹  full screen" \
  "󰔛  full screen in 5s" \
  "󰏫  area + edit" |
  rofi -dmenu -i -no-custom -hover-select -me-select-entry '' -me-accept-entry MousePrimary \
       -theme "$theme" -theme-str 'window {width: 280px;}' -p "screenshot")

# Let rofi and the panel leave the screen before the shot is taken.
[ -n "$choice" ] && sleep 0.3

case "$choice" in
  *"area + edit") "$shot" --swappy ;;
  *area) "$shot" --area ;;
  *window) "$shot" --active ;;
  *"in 5s") "$shot" --in5 ;;
  *"full screen") "$shot" --now ;;
esac
