# gamepad-remote

Use a game controller (EvoFox Elite X2, or any Xbox-style pad) as a mouse and
media remote on the desktop: GNOME and Hyprland, both on Wayland.

| Control | Does |
|---|---|
| Left stick | move the pointer |
| LT (hold) | slow, precise pointer |
| Right stick | scroll (up/down, sideways) |
| A | left click (hold to drag) |
| B | right click |
| X | Enter |
| Y | apps: GNOME overview / Hyprland app launcher (Super+D) |
| D-pad | arrow keys |
| LB / RB | volume down / up |
| RT | back (Alt+Left) |
| View (Back) | Esc |
| Menu (Start) | play / pause |
| L3 (press left stick) | middle click |
| R3 (press right stick) | F (fullscreen in YouTube, mpv) |
| Guide (logo) | turn the remote off / on. One buzz = off, two buzzes = on |

Turn it off with Guide before playing a game, or the sticks move the mouse too.

## Pieces

- `.local/bin/pad-remote`: the daemon (Python, evdev + uinput). It sleeps
  until something happens, and notices the controller when it is plugged in.
  Speeds and the mapping are at the top of the file.
- `.config/systemd/user/pad-remote.service`: starts it with each graphical
  session (GNOME or Hyprland).
- `system/60-pad-remote-uinput.rules` + `install-system.sh`: the one-time
  system part (python3-evdev, and access to `/dev/uinput` for the user at
  the seat, the same access Steam Input uses).

## Install

```bash
cd ~/dotfiles && stow gamepad-remote
sudo ~/dotfiles/gamepad-remote/install-system.sh
systemctl --user enable --now pad-remote.service
```

Logs: `journalctl --user -u pad-remote -f`. After changing the script:
`systemctl --user restart pad-remote`.

Test (fake controller; its clicks and keys never reach the desktop):

```bash
cd ~/dotfiles/gamepad-remote && timeout 90 bash -c 'ulimit -v 1500000; python3 -I tests/test_pad_remote.py'
```

## Remove

```bash
systemctl --user disable --now pad-remote.service
cd ~/dotfiles && stow -D gamepad-remote
sudo rm /etc/udev/rules.d/60-pad-remote-uinput.rules
```
