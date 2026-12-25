#!/usr/bin/env bash
# ==================================================
#  KoolDots (2026)
#  Project URL: https://github.com/LinuxBeginnings
#  License: GNU GPLv3
#  SPDX-License-Identifier: GPL-3.0-or-later
# ==================================================
set -euo pipefail

# Hyprsunset toggle + Waybar status helper
# Phase 1: manual toggle only (no scheduling)
# Icons:
# - mono (default): Nerd Font glyphs at the bar's own size, white when on and
#   dimmed by the Waybar CSS (.off) when off. The old 18pt colour emoji made the
#   bar 33 px tall instead of its configured 26, and broke the black-and-white look.
# - sunset / blue: the old KooL emoji icons, kept for anyone who sets them.
#
# Customize via env vars:
#   HYPRSUNSET_TEMP   default 4500 (K)
#   HYPRSUNSET_ICON_MODE  mono|sunset|blue  (default: mono)
#
# Waybar: the `custom/nightlight` module re-renders on RTMIN+9, which this
# script sends whenever the state changes. It also keeps a long safety interval
# for the case where hyprsunset exits on its own, outside this script.

STATE_FILE="$HOME/.cache/.hyprsunset_state"
TARGET_TEMP="${HYPRSUNSET_TEMP:-$(cat "$HOME/.cache/.hyprsunset_temp" 2>/dev/null || echo 4500)}"   # warmth: Settings > night light
ICON_MODE="${HYPRSUNSET_ICON_MODE:-mono}"

ensure_state() {
  mkdir -p "$(dirname "$STATE_FILE")"
  [[ -f "$STATE_FILE" ]] || echo "off" > "$STATE_FILE"
}

stop_hyprsunset() {
  if pgrep -x hyprsunset >/dev/null 2>&1; then
    pkill -x hyprsunset 2>/dev/null || true
    for _ in {1..5}; do
      pgrep -x hyprsunset >/dev/null 2>&1 || return 0
      sleep 0.1
    done
    if pgrep -x hyprsunset >/dev/null 2>&1; then
      pkill -9 -x hyprsunset 2>/dev/null || true
      sleep 0.1
    fi
  fi
}

# Read the persisted state without forking `cat`. Waybar re-runs this script on
# a timer and on every RTMIN+9, so the cheap path matters.
STATE=""
read_state() {
  STATE=""
  read -r STATE <"$STATE_FILE" 2>/dev/null || true
  [[ -n "$STATE" ]] || STATE=off
}

# Tell Waybar the night-light state changed, so the icon updates now instead of
# waiting for the next interval. Signal 8 belongs to custom/hypr_layout.
refresh_waybar() {
  pkill -RTMIN+9 waybar 2>/dev/null || true
}

# Render icons using pango markup to allow colorization
icon_off() {
  if [[ "$ICON_MODE" == mono ]]; then
    printf "󰖙"   # nf-md-weather_sunny
  else
    # universally available sun symbol
    printf "☀"
  fi
}

icon_on() {
  case "$ICON_MODE" in
    mono)
      printf "󰖔"   # nf-md-weather_night
      ;;
    sunset)
      # sunset emoji (falls back to tofu if no emoji font)
      printf "🌇"
      ;;
    blue)
      # no color in text; rely on CSS .on to style if desired
      printf "☀"
      ;;
    *)
      printf "☀"
      ;;
  esac
}

cmd_on() {
  ensure_state
  if command -v hyprsunset >/dev/null 2>&1; then
    # If already running, use IPC to set temperature without restart/flicker
    if pgrep -x hyprsunset >/dev/null 2>&1 && hyprctl hyprsunset temperature "$TARGET_TEMP" >/dev/null 2>&1; then
      :
    else
      # Otherwise ensure any stale process is cleaned up and start fresh
      stop_hyprsunset
      nohup hyprsunset -t "$TARGET_TEMP" >/dev/null 2>&1 &
    fi
  fi
  echo on > "$STATE_FILE"
  notify-send -u low "Hyprsunset: Enabled" "${TARGET_TEMP}K" || true
  refresh_waybar
}

cmd_off() {
  ensure_state
  if command -v hyprsunset >/dev/null 2>&1; then
    if pgrep -x hyprsunset >/dev/null 2>&1; then
      # Reset CTM to identity via IPC so Hyprland restores normal screen colors
      if hyprctl hyprsunset identity >/dev/null 2>&1; then
        sleep 0.1
      else
        # Fallback if IPC failed: terminate and briefly run hyprsunset -i to apply identity
        stop_hyprsunset
        nohup hyprsunset -i >/dev/null 2>&1 &
        sleep 0.3
      fi
      stop_hyprsunset
    fi
  fi
  echo off > "$STATE_FILE"
  notify-send -u low "Hyprsunset: Disabled" || true
  refresh_waybar
}

cmd_toggle() {
  ensure_state
  read_state
  state="$STATE"

  if [[ "$state" == "on" ]]; then
    cmd_off
  else
    # If state file says off but process is running, turn it off
    if pgrep -x hyprsunset >/dev/null 2>&1; then
      cmd_off
    else
      cmd_on
    fi
  fi
}

cmd_status() {
  ensure_state
  read_state
  state="$STATE"

  # Active only when state file is on AND process is running
  if [[ "$state" == "on" ]] && pgrep -x hyprsunset >/dev/null 2>&1; then
    onoff="on"
  else
    onoff="off"
  fi

  # The emoji modes are enlarged; mono stays at the bar's font size.
  local big_on="<span size='18pt'>" big_off="<span size='16pt'>" end="</span>"
  if [[ "$ICON_MODE" == mono ]]; then big_on="" big_off="" end=""; fi

  if [[ "$onoff" == "on" ]]; then
    txt="${big_on}$(icon_on)${end}"
    cls="on"
    tip="Night light on @ ${TARGET_TEMP}K"
  else
    txt="${big_off}$(icon_off)${end}"
    cls="off"
    tip="Night light off"
  fi
  printf '{"text":"%s","class":"%s","tooltip":"%s"}\n' "$txt" "$cls" "$tip"
}

cmd_init() {
  ensure_state
  read_state
  state="$STATE"

  if [[ "$state" == "on" ]]; then
    if command -v hyprsunset >/dev/null 2>&1; then
      if pgrep -x hyprsunset >/dev/null 2>&1 && hyprctl hyprsunset temperature "$TARGET_TEMP" >/dev/null 2>&1; then
        :
      else
        stop_hyprsunset
        nohup hyprsunset -t "$TARGET_TEMP" >/dev/null 2>&1 &
      fi
    fi
  else
    # State is off; ensure no lingering hyprsunset process from a previous session
    if pgrep -x hyprsunset >/dev/null 2>&1; then
      hyprctl hyprsunset identity >/dev/null 2>&1 || true
      sleep 0.1
      stop_hyprsunset
    fi
  fi

  # A stale process may have been stopped above, so the shown state can change
  # at login even though the state file did not.
  refresh_waybar
}

case "${1:-}" in
  toggle) cmd_toggle ;;
  status) cmd_status ;;
  init) cmd_init ;;
  on) cmd_on ;;
  off) cmd_off ;;
  *) echo "usage: $0 [toggle|status|init|on|off]" >&2; exit 2 ;;
esac
