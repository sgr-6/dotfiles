#!/usr/bin/env bash
# BatteryInfo.sh - Waybar battery click: a notification with charge, state, time left,
# power draw and battery health (from UPower).
bat=$(upower -e | grep -m1 -i battery_BAT) || { notify-send -a Battery "Battery" "No battery found"; exit 0; }
info=$(upower -i "$bat")
get() { awk -F': *' -v k="$1" '$1 ~ "^ *"k"$" { print $2; exit }' <<<"$info"; }
pct=$(get percentage); state=$(get state); rate=$(get energy-rate); health=$(get capacity)
left=$(get "time to empty"); [ -n "$left" ] || left=$(get "time to full")
body="State: ${state:-unknown}"
[ -n "$left" ] && body+=$'\n'"Time left: $left"
[ -n "$rate" ] && body+=$'\n'"Power: $rate"
[ -n "$health" ] && body+=$'\n'"Health: $health of design capacity"
notify-send -a Battery -h string:x-canonical-private-synchronous:battery-info "Battery ${pct:-?}" "$body"
