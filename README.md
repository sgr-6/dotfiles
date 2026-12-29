# Sagar's Fedora Hyprland Dotfiles

Personal Hyprland setup on Fedora 44, built on top of [KooL's Hyprland-Dots](https://github.com/LinuxBeginnings/Hyprland-Dots). The configuration is managed with GNU Stow and keeps GDM/GNOME available as a fallback.

> **Public and free to use:** this whole rice (Hyprland, Waybar, Rofi, Quickshell, kitty and the GNOME fallback) is public. Clone it, use it and adapt it under the [GPL-3.0 licence](LICENSE).
>
> **Voice control:** it hooks into [Fedora](https://github.com/sgr-6/fedora-assistant), the offline AI voice assistant I built and open-sourced under MIT. Say "Fedora" and a command, or press `SUPER + ALT + SPACE`. Without it installed, the hooks do nothing.

## Setup

| Component | Version / Details |
| --- | --- |
| OS | Fedora 44 (x86_64) |
| Kernel | 6.19.10-300.fc44.x86_64 |
| CPU | Intel Core 5 210H (8C/12T) |
| GPU | Intel Raptor Lake-P iGPU + NVIDIA RTX 3050 Laptop |
| NVIDIA driver | Proprietary 620.70.06 |
| Compositor | Hyprland 0.57.2 |
| Bar | Waybar 0.16.0 |
| Launcher | Rofi 2.0.0 |
| Terminal | kitty 0.49.2 |
| Shell | zsh 5.9 + Oh My Zsh (`agnosterzak`) |
| Wallpaper / colors | awww 0.12.1 + wallust 3.5.2 |
| Login manager | GDM (GNOME 50.6 fallback) |
| KooL dots | v2.3.28.3 |

The KooL NVIDIA installer option was skipped because the proprietary driver was already installed. SDDM was not installed; GDM remains enabled.

## Installation

This repository contains configuration files, not a full package installer. Install Hyprland and the KooL dependencies first, then stow these files over the generated configuration.

### 1. Install Fedora Hyprland

```bash
git clone --depth=1 https://github.com/LinuxBeginnings/Fedora-Hyprland.git ~/Fedora-Hyprland
cd ~/Fedora-Hyprland
chmod +x install.sh
./install.sh
```

Installation choices:

- Install the KooL Hyprland dotfiles.
- Enable zsh/Oh My Zsh.
- Enable GTK themes/icons.
- Add your user to the `input` group.
- Do **not** install SDDM if you want to keep GDM.
- Leave NVIDIA disabled if the proprietary driver is already working.

### 2. Stow this repository

```bash
git clone https://github.com/sgr-6/dotfiles.git ~/dotfiles
cd ~/dotfiles
chmod +x install.sh
./install.sh
```

`install.sh` backs up conflicting paths to `~/dotfiles-backup-<timestamp>`, then runs:

```bash
stow --no-folding -t "$HOME" hypr waybar wallust rofi kitty wallpaper \
  btop cava fastfetch starship opencode ghostty swaync quickshell yazi \
  wlogout swappy qt5ct qt6ct kvantum nwg-dock-hyprland waybar-weather zsh \
  git-autopush
```

When run in a terminal, `install.sh` asks whether to download the KooL Wallpaper-Bank (about 880 MB). Skip the prompt with `--with-wallpapers` or `--no-wallpapers`:

```bash
./install.sh --with-wallpapers   # or --no-wallpapers
```

Or clone it manually:

```bash
git clone --depth=1 https://github.com/LinuxBeginnings/Wallpaper-Bank.git ~/Pictures/wallpapers
```

### 3. Log in

Log out and choose **Hyprland** at the GDM login screen. GNOME remains available from the same login screen.

## Keybinds

Press `SUPER + H` for the hint window or `SUPER + SHIFT + K` for the searchable keybind list.

| Shortcut | Action |
| --- | --- |
| `SUPER + Return` | Open terminal |
| `SUPER + D` | App launcher |
| `SUPER + E` | File manager |
| `SUPER + B` | Browser |
| `SUPER + W` | Wallpaper selector |
| `SUPER + T` | Global theme switcher (wallust) |
| `SUPER + SHIFT + W` | Wallpaper effects |
| `CTRL + ALT + W` | Random wallpaper |
| `SUPER + A` | Desktop overview |
| `SUPER + H` | Help / cheat sheet |
| `SUPER + SHIFT + K` | Search keybinds |
| `SUPER + SHIFT + O` | Change Oh My Zsh theme |
| `SUPER + SHIFT + E` | Quick settings |
| `SUPER + SHIFT + N` | Notification panel |
| `SUPER + ALT + D` | Display profile menu |
| `SUPER + ALT + B` | Waybar layout menu |
| `SUPER + CTRL + B` | Waybar style menu |
| `SUPER + CTRL + ALT + B` | Toggle Waybar |
| `SUPER + ALT + R` | Refresh Waybar and menus |
| `SUPER + ALT + E` | Emoji menu |
| `SUPER + ALT + C` | Calculator |
| `SUPER + ALT + V` | Clipboard manager |
| `SUPER + S` | Web search |
| `SUPER + C` | SSH session manager |
| `SUPER + N` | Toggle night light |
| `SUPER + SHIFT + A` | Animations menu |
| `SUPER + SHIFT + G` | Game mode |
| `SUPER + Q` | Close active window |
| `SUPER + F` | Maximize window |
| `SUPER + SHIFT + F` | Fullscreen |
| `SUPER + SPACE` | Toggle floating |
| `SUPER + 1..0` | Switch workspace |
| `SUPER + SHIFT + 1..0` | Move window to workspace |
| `ALT + Tab` | Cycle windows |
| `SUPER + Print` | Screenshot |
| `ALT + SHIFT + S` | Region screenshot |
| `CTRL + ALT + L` | Lock screen |
| `CTRL + ALT + P` | Power menu |
| `CTRL + ALT + Delete` | Exit Hyprland |

## Repository Layout

| Stow package | Target |
| --- | --- |
| `hypr` | `~/.config/hypr` (Lua config, scripts, UserConfigs) |
| `waybar` | `~/.config/hypr/waybar` |
| `wallust` | `~/.config/hypr/wallust` |
| `rofi` | `~/.config/hypr/rofi` |
| `kitty` | `~/.config/hypr/UserConfigs/kitty.conf` and `kitty-themes` |
| `wallpaper` | `~/.config/hypr/scripts` wallpaper scripts |
| `btop`, `cava`, `fastfetch`, `starship` | `~/.config/*` |
| `ghostty`, `swaync`, `quickshell`, `yazi`, `wlogout` | `~/.config/*` |
| `quickshell/.config/quickshell/musiccard` | Bar music widget (ribbon visualiser, title or lyric line), its card, and the floating lyrics popup |
| `lyrics` | `~/.local/bin/lyrics-fetch`: the lyrics backend shared by the Hyprland widget and the GNOME extension (LRCLIB, then YouTube Music; English letters; cache in `~/.cache/musiccard/lyrics`) |
| `gnome-lyrics` | `~/.local/share/gnome-shell/extensions/lyrics@sagar.local`: GNOME "Lyrics Line" extension (enable with `gnome-extensions enable lyrics@sagar.local` while in GNOME) |
| `swappy`, `qt5ct`, `qt6ct`, `kvantum`, `nwg-dock-hyprland`, `waybar-weather` | `~/.config/*` |
| `opencode` | `~/.config/opencode/opencode.jsonc` |
| `zsh` | `~/.zshrc`, `~/.zprofile` |
| `git-autopush` | `~/.local/bin/dotfiles-push` (pushes unpushed `main` commits of `~/dotfiles`; never force-pushes, logs to `~/.local/state/dotfiles-push.log`) |
| `howdy` | Not stowed: face-unlock PAM stacks and their helper. Hyprland lock screen: `sudo howdy/install-pam.sh`; GDM login and GNOME lock screen: `sudo howdy/install-gdm.sh` (see `howdy/README.md`) |
| `gnome-face` | `~/.local/bin/gnome-face-notice` and its autostart entry: GNOME notification after a face login or unlock |
| `gnome/dconf.ini` | Optional GNOME settings export |
| `pkglist.txt` | Installed package reference |

## Customization

- Put personal Hyprland changes in `~/.config/hypr/UserConfigs/`.
- Put custom scripts in `~/.config/hypr/UserScripts/`.
- Wallpaper selection is handled by `SUPER + W`; wallust regenerates colors from the selected image.
- Wallust-generated palettes are included as a working baseline. Changing wallpapers updates them.
- Monitor layouts are stored in `~/.config/hypr/UserConfigs/monitors.lua` and managed with `SUPER + ALT + D`.
- Terminal themes are selected with `SUPER + CTRL + K` (kitty) and `SUPER + CTRL + G` (Ghostty).
- Rofi themes are selected with `SUPER + CTRL + R`.
- Logout themes are selected with `SUPER + CTRL + W`.

## GNOME Fallback

GDM and GNOME are intentionally left installed. The exported GNOME settings are in `gnome/dconf.ini`.

Update the export with `gnome/export-dconf.sh` (it leaves out location, recently used folders
and window state, since this repo is public; `--diff` previews it). Only load the export if you
want to reproduce the GNOME configuration:

```bash
dconf load / < ~/dotfiles/gnome/dconf.ini
```

`pkglist.txt` was generated with:

```bash
dnf repoquery --userinstalled --qf '%{name}\n' | sort -u
```

## Notes

- Wallpapers are not stored in this repository. Use `~/Pictures/wallpapers` or clone [Wallpaper-Bank](https://github.com/LinuxBeginnings/Wallpaper-Bank).
- Generated wallust palettes are tracked so the first Hyprland login has a complete theme. They will change when a new wallpaper is selected.
- The opencode package contains only `opencode.jsonc`; `node_modules` and local package files are ignored.
- The fastfetch default logo uses `~/.config/fastfetch/images/fedora.png`; that single image is included. Other distro logos are not.
- Secrets, caches, runtime wallpaper links, and large local assets are excluded by `.gitignore`.
- Lyrics: by default the bar's music widget shows the line being sung in place of the song title. Right-click the lyric line (or run `qs -c musiccard ipc call lyrics toggle`) to move them to a popup with the current and next lines. The popup stays above every window, fullscreen included; drag it anywhere. To bring the lyrics back to the bar, right-click the bar's text again, right-click the popup, or click its ×. Every login starts in the bar. Ctrl+scroll on the widget moves the timing by 0.25 s (saved per song). `qs -c musiccard ipc call lyrics mode off` (or `bar`) turns them off and on. Right-click elsewhere on the widget still plays or pauses. The music slot is wide (460 px) only while the bar shows lyric lines; otherwise it stays compact (290 px). The widget hides only for true fullscreen, not for maximized windows. Lyrics in other scripts (Hindi and other Indian scripts, Korean, Japanese kana, Russian, Greek) appear in English letters (romanized, not translated). LRCLIB versions already written that way are preferred, and the rest are converted on this machine. `lyrics-fetch` tries LRCLIB first, then YouTube Music's own lyrics, preferring time-synced. It sends only the title, artist, album and length, with no cookies or account data. Lyrics are cached in `~/.cache/musiccard/lyrics`, and the on/off choice and popup position in `~/.cache/musiccard/lyrics-mode`. Everything starts with the music widget (`qs -c musiccard -n` in `user_startup.lua`).
- Lyrics in GNOME: the "Lyrics Line" extension puts the line being sung in the top bar, on the left after the Now Playing Card's title. Clicking it opens a compact dropdown of the synced lyrics showing five lines: the current one bold in the middle, the two above and below fading with distance; click a line to seek, and use `−`/`+` to shift the timing (shared with Hyprland). Songs with only plain lyrics show an icon that opens them; with no lyrics, nothing is shown. Right-click the lyric line for a floating popup with the current and next lines; while it's open, the top bar shows the song title instead. It's just text with a soft shadow, and a smoked-glass panel with rounded corners, like GNOME's on-screen bubbles, fades in on hover and while dragging. Drag it anywhere and the position is remembered (`~/.cache/musiccard/gnome-lyrics-popup`). It stays above all windows, fullscreen included. Middle-click plays or pauses; right-click it, or right-click the lyric line again, to close it. It uses the same `lyrics-fetch`, cache and English-letter lyrics as Hyprland. While paused nothing runs; while playing, one timer per line, plus a position check every 10 s. Enable it once with `gnome-extensions enable lyrics@sagar.local` (after logging in to GNOME).

## Credits

- [KooL's Hyprland-Dots](https://github.com/LinuxBeginnings/Hyprland-Dots) and [Fedora-Hyprland](https://github.com/LinuxBeginnings/Fedora-Hyprland) by JaKooLit / LinuxBeginnings.
- [Wallpaper-Bank](https://github.com/LinuxBeginnings/Wallpaper-Bank).
- [Hyprland](https://hyprland.org/), [Waybar](https://github.com/Alexays/Waybar), [Rofi](https://github.com/davatorium/rofi), [kitty](https://sw.kovidgoyal.net/kitty/), [wallust](https://codeberg.org/explosion-mental/wallust), and [awww](https://codeberg.org/LGFae/awww).
- GTK themes/icons and Bibata cursor packages used by the KooL Fedora installer.
- Catppuccin and other theme authors whose palettes are included through KooL.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

The configuration is derived from KooL's GPLv3 Hyprland-Dots. Upstream files retain their original copyright and SPDX headers.
