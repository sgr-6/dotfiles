#!/usr/bin/env bash
# One-time system part of pad-remote (the controller desktop remote).
#   sudo ~/dotfiles/gamepad-remote/install-system.sh
# Installs python3-evdev and a udev rule that gives the logged-in user
# access to /dev/uinput. Undo: sudo rm /etc/udev/rules.d/60-pad-remote-uinput.rules
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run it with sudo." >&2; exit 1; }
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

rpm -q python3-evdev >/dev/null 2>&1 || dnf install -y python3-evdev
install -m 0644 "$here/system/60-pad-remote-uinput.rules" /etc/udev/rules.d/60-pad-remote-uinput.rules
modprobe uinput
udevadm control --reload
udevadm trigger --action=change /sys/devices/virtual/misc/uinput
udevadm settle
echo "Done. /dev/uinput access:"
getfacl -p /dev/uinput 2>/dev/null | grep -E '^user:' || ls -l /dev/uinput
