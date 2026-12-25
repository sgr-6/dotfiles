#!/usr/bin/env bash
# Quick settings tiles for the swaync panel.
#   QuickSettings.sh get <tile>      -> prints true/false (swaync update-command)
#   QuickSettings.sh toggle <tile>   -> applies $SWAYNC_TOGGLE_STATE (swaync toggle button)
#   QuickSettings.sh open <page>     -> the native settings menu (Settings.sh) on that page;
#                                       GNOME page names are mapped, no GNOME window opens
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
    caffeine) systemctl --user is-active --quiet idle-inhibit.service ;;   # = the bar's stay awake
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
    caffeine) "$scripts/IdleInhibit.sh" "$([ "$on" = true ] && echo on || echo off)" ;;
  esac
}

case "$1" in
  get) get "$2" && echo true || echo false ;;
  toggle) set_tile "$2" "${SWAYNC_TOGGLE_STATE:-false}" ;;
  open)
    case "${2:-}" in
      network|wifi|wwan) page=wifi ;;
      mouse) page=touchpad ;;
      applications|default-apps) page=apps ;;
      universal-access) page=accessibility ;;
      multitasking) page=windows ;;
      background|color) page=appearance ;;
      online-accounts|search|wellbeing|wacom) page= ;;
      *) page=${2:-} ;;
    esac
    exec "$HOME/.config/hypr/UserScripts/Settings.sh" $page ;;
  *) echo "usage: $0 get|toggle <tile> | open [page]" >&2; exit 1 ;;
esac
