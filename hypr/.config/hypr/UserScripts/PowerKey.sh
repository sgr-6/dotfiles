#!/usr/bin/env bash
# The laptop's power button under Hyprland.
#
# logind's default for the power key is "poweroff", and GNOME only stops that
# while GNOME runs. So under Hyprland one short press turned the laptop off. Now:
#   PowerKey.sh hold    (Hyprland startup) tells logind to leave the key alone
#                       while this Hyprland session runs
#   PowerKey.sh press   (Hyprland bind on XF86PowerOff) does what the setting says
#
# The setting is GNOME's own (Settings > power & idle > power button here, Power >
# Power Button Behaviour in GNOME), so the button does the same on both desktops:
#   suspend | interactive (the power menu) | nothing
# Holding the button for ~4 s still forces the laptop off (firmware, not this script).
scripts="$HOME/.config/hypr"
KEY=(org.gnome.settings-daemon.plugins.power power-button-action)

case "${1:-}" in
  hold)
    sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock"
    [ -n "$HYPRLAND_INSTANCE_SIGNATURE" ] || exit 1
    pgrep -f -- "--who=Hyprland power key" >/dev/null && exit 0
    # ends by itself once this Hyprland session is gone
    exec systemd-inhibit --what=handle-power-key --mode=block --who="Hyprland power key" \
      --why="Hyprland handles the power button (UserScripts/PowerKey.sh)" \
      sh -c "while [ -S '$sock' ]; do sleep 10; done"
    ;;
  press)
    if systemctl --user is-active --quiet idle-inhibit.service; then
      notify-send -u low -a power "power button" "stay awake is on: nothing done"
      exit 0
    fi
    case "$(gsettings get "${KEY[@]}")" in
      "'interactive'") "$scripts/UserScripts/RofiPower.sh" ;;
      "'nothing'") ;;
      *) systemctl suspend ;;   # 'suspend', and 'hibernate', which this laptop cannot do (zram swap only)
    esac
    ;;
  *) echo "usage: $0 hold|press" >&2; exit 1 ;;
esac
