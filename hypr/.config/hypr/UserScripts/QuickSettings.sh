#!/usr/bin/env bash
# GNOME-style quick settings for the swaync panel.
#   QuickSettings.sh get <tile>      -> prints true/false (swaync update-command)
#   QuickSettings.sh toggle <tile>   -> applies $SWAYNC_TOGGLE_STATE (swaync toggle button)
#   QuickSettings.sh open <page>     -> opens GNOME Settings on a page (wifi, bluetooth, ...)
# Tiles: wifi bluetooth powersaver nightlight dark dnd airplane caffeine

scripts="$HOME/.config/hypr/scripts"
PP=(net.hadess.PowerProfiles /net/hadess/PowerProfiles net.hadess.PowerProfiles)

get() {
  case "$1" in
    wifi) [ "$(nmcli radio wifi)" = enabled ] ;;
    bluetooth) bluetoothctl show 2>/dev/null | grep -q 'Powered: yes' ;;
    powersaver) busctl get-property "${PP[@]}" ActiveProfile 2>/dev/null | grep -q power-saver ;;
    nightlight) "$scripts/Hyprsunset.sh" status 2>/dev/null | grep -q '"class":"on"' ;;
    dark) [ "$(gsettings get org.gnome.desktop.interface color-scheme)" = "'prefer-dark'" ] ;;
    dnd) [ "$(swaync-client -D 2>/dev/null)" = true ] ;;
    airplane) rfkill list wlan 2>/dev/null | grep -q 'Soft blocked: yes' ;;
    caffeine) ! pgrep -x hypridle >/dev/null ;;
    *) return 1 ;;
  esac
}

set_tile() { # set_tile <tile> <true|false>
  local on="$2"
  case "$1" in
    wifi) nmcli radio wifi "$([ "$on" = true ] && echo on || echo off)" ;;
    bluetooth)
      if [ "$on" = true ]; then
        rfkill unblock bluetooth
        for _ in 1 2 3 4 5; do bluetoothctl power on >/dev/null 2>&1 && break; sleep 0.4; done
      else
        bluetoothctl power off >/dev/null 2>&1
      fi ;;
    powersaver) busctl set-property "${PP[@]}" ActiveProfile s "$([ "$on" = true ] && echo power-saver || echo balanced)" ;;
    nightlight) get nightlight; [ $? -eq 0 ] && cur=true || cur=false
      [ "$cur" != "$on" ] && "$scripts/Hyprsunset.sh" toggle >/dev/null 2>&1 ;;
    dark) gsettings set org.gnome.desktop.interface color-scheme "$([ "$on" = true ] && echo prefer-dark || echo default)" ;;
    dnd) [ "$on" = true ] && swaync-client -dn >/dev/null || swaync-client -df >/dev/null ;;
    airplane) [ "$on" = true ] && rfkill block all || { rfkill unblock wlan; nmcli radio wifi on; } ;;
    caffeine)
      if [ "$on" = true ]; then pkill -x hypridle
      elif ! pgrep -x hypridle >/dev/null; then setsid hypridle >/dev/null 2>&1 &
      fi ;;
  esac
}

case "$1" in
  get) get "$2" && echo true || echo false ;;
  toggle) set_tile "$2" "${SWAYNC_TOGGLE_STATE:-false}" ;;
  open) timeout 1 swaync-client -cp >/dev/null 2>&1
        # GNOME Settings' Bluetooth page needs GNOME's rfkill helper, which only
        # GNOME starts; without it the page says "No Bluetooth Found".
        if ! busctl --user status org.gnome.SettingsDaemon.Rfkill >/dev/null 2>&1; then
          setsid -f /usr/libexec/gsd-rfkill >/dev/null 2>&1 </dev/null
          sleep 0.5
        fi
        # GTK_THEME=Hypr-BW (~/.themes/Hypr-BW): the black-and-white look, only here
        setsid env XDG_CURRENT_DESKTOP=GNOME GTK_THEME=Hypr-BW gnome-control-center ${2:+"$2"} >/dev/null 2>&1 & ;;
  *) echo "usage: $0 get|toggle <tile> | open [page]" >&2; exit 1 ;;
esac
