#!/usr/bin/env bash
# ==================================================
#  KoolDots (2026)
#  Project URL: https://github.com/LinuxBeginnings
#  License: GNU GPLv3
#  SPDX-License-Identifier: GPL-3.0-or-later
# ==================================================
# nwg-dock-hyprland launcher and toggle script

SCRIPTSDIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/scripts"
DOCK_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/nwg-dock-hyprland"

# Changed: the dock is now Quickshell (~/.config/quickshell/dock), which can
# minimize the app in front when its icon is clicked (nwg-dock cannot).
# nwg-dock-hyprland is still installed; the old version of this script is in git.

# Is the Quickshell dock running?
is_dock_running() {
  qs -c dock ipc show >/dev/null 2>&1
}

kill_dock() {
  qs -c dock kill >/dev/null 2>&1 || true
  pkill -f "nwg-dock-hyprland" 2>/dev/null || true
}

start_dock() {
  pkill -f "nwg-dock-hyprland" 2>/dev/null || true
  setsid -f qs -c dock -n >/dev/null 2>&1 </dev/null
  for _ in $(seq 1 20); do
    sleep 0.15
    is_dock_running && return 0
  done
  return 1
}

case "${1:-toggle}" in
--restart | restart)
  kill_dock
  sleep 0.2
  start_dock && qs -c dock ipc call dock open >/dev/null 2>&1
  ;;
--start | start | activate)
  is_dock_running || start_dock
  qs -c dock ipc call dock open >/dev/null 2>&1
  ;;
--stop | stop | deactivate)
  kill_dock
  ;;
--toggle | toggle | *)
  if is_dock_running; then
    qs -c dock ipc call dock toggle >/dev/null 2>&1
  else
    start_dock && qs -c dock ipc call dock open >/dev/null 2>&1
  fi
  ;;
esac

exit 0
