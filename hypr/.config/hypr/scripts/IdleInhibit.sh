#!/usr/bin/env bash
# Waybar "stay awake" toggle.
#
# Waybar's built-in idle_inhibitor only blocks the Wayland idle timers, so the
# lid switch, power key and anything calling `systemctl suspend` still put the
# machine to sleep or power it off. This holds a logind inhibitor lock instead:
#
#   idle                  hypridle sees it and skips lock / screen-off timers
#   sleep                 suspend and hibernate are refused
#   handle-lid-switch     closing the lid does nothing
#   handle-power-key      pressing the power button does nothing
#   handle-suspend-key    the suspend key does nothing
#   handle-hibernate-key  the hibernate key does nothing
#
# The handle-* locks are honoured by logind regardless of
# *IgnoreInhibited= settings, so no system config change is needed.
# The lock lives in a transient user unit, so it survives Waybar restarts.
#
# Usage: IdleInhibit.sh {status|toggle|on|off}

UNIT="idle-inhibit.service"
WHAT="idle:sleep:handle-lid-switch:handle-power-key:handle-suspend-key:handle-hibernate-key"

is_on() {
  systemctl --user is-active --quiet "$UNIT"
}

turn_on() {
  is_on && return 0
  systemctl --user reset-failed "$UNIT" >/dev/null 2>&1
  systemd-run --user --quiet --collect --unit="$UNIT" \
    --description="Stay awake (Waybar idle inhibitor)" \
    systemd-inhibit --what="$WHAT" --who="Stay awake" \
    --why="Waybar idle inhibitor is on" --mode=block \
    sleep infinity
}

turn_off() {
  systemctl --user stop "$UNIT" >/dev/null 2>&1
}

case "${1:-}" in
  status)
    if is_on; then
      printf '%s\n' '{"text": "", "alt": "activated", "class": "activated", "tooltip": "Stay awake: ON\nNo screen off, sleep, lid or power-button action"}'
    else
      printf '%s\n' '{"text": "", "alt": "deactivated", "class": "deactivated", "tooltip": "Stay awake: OFF"}'
    fi
    ;;
  toggle) if is_on; then turn_off; else turn_on; fi; pkill -RTMIN+14 waybar ;;
  on) turn_on; pkill -RTMIN+14 waybar ;;
  off) turn_off; pkill -RTMIN+14 waybar ;;
  *)
    echo "Usage: $0 {status|toggle|on|off}" >&2
    exit 1
    ;;
esac
