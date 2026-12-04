#!/usr/bin/env bash
set -Eeuo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="${HOME}/dotfiles-backup-$(date +%Y%m%d-%H%M%S)"
backup_created="no"
WALLPAPER_DIR="${HOME}/Pictures/wallpapers"
WALLPAPER_REPO="https://github.com/LinuxBeginnings/Wallpaper-Bank.git"

PACKAGES=(
  hypr waybar wallust rofi kitty wallpaper btop cava fastfetch starship
  opencode ghostty swaync quickshell yazi wlogout swappy qt5ct qt6ct
  kvantum nwg-dock-hyprland waybar-weather zsh git-autopush
)

TARGETS=(
  "$HOME/.config/hypr"
  "$HOME/.config/btop"
  "$HOME/.config/cava"
  "$HOME/.config/fastfetch"
  "$HOME/.config/ghostty"
  "$HOME/.config/opencode"
  "$HOME/.config/quickshell"
  "$HOME/.config/swaync"
  "$HOME/.config/wlogout"
  "$HOME/.config/swappy"
  "$HOME/.config/qt5ct"
  "$HOME/.config/qt6ct"
  "$HOME/.config/Kvantum"
  "$HOME/.config/nwg-dock-hyprland"
  "$HOME/.config/waybar-weather"
  "$HOME/.config/starship"
  "$HOME/.config/yazi"
  "$HOME/.zshrc"
  "$HOME/.zprofile"
)

say() {
  printf '\033[1;34m==>\033[0m %s\n' "$*"
}

warn() {
  printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2
}

die() {
  printf '\033[1;31merror:\033[0m %s\n' "$*" >&2
  exit 1
}

require() {
  command -v "$1" >/dev/null 2>&1 || die "Missing $1. Install it first: sudo dnf install -y $2"
}

is_stowed() {
  [[ -L "$HOME/.zshrc" ]] || return 1
  [[ -L "$HOME/.config/hypr/hyprland.lua" ]] || return 1
  [[ "$(readlink -f "$HOME/.zshrc" 2>/dev/null || true)" == "$REPO_DIR/zsh/.zshrc" ]] || return 1
  [[ "$(readlink -f "$HOME/.config/hypr/hyprland.lua" 2>/dev/null || true)" == "$REPO_DIR/hypr/.config/hypr/hyprland.lua" ]]
}

backup_targets() {
  local target dest
  for target in "${TARGETS[@]}"; do
    if [[ -e "$target" || -L "$target" ]]; then
      dest="${BACKUP_DIR}/${target#"$HOME"/}"
      mkdir -p "$(dirname "$dest")"
      mv -- "$target" "$dest"
      backup_created="yes"
      say "Backed up $target"
    fi
  done
}

clone_wallpapers() {
  if [[ -d "$WALLPAPER_DIR" && -n "$(ls -A "$WALLPAPER_DIR" 2>/dev/null || true)" ]]; then
    say "Keeping existing wallpapers in $WALLPAPER_DIR"
    return
  fi
  mkdir -p "$(dirname "$WALLPAPER_DIR")"
  say "Cloning Wallpaper-Bank into $WALLPAPER_DIR"
  git clone --depth=1 "$WALLPAPER_REPO" "$WALLPAPER_DIR"
}

generate_colors() {
  command -v wallust >/dev/null 2>&1 || return 0
  local wallpaper
  wallpaper="$(find "$WALLPAPER_DIR" -maxdepth 1 -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) -print -quit 2>/dev/null || true)"
  [[ -n "$wallpaper" ]] || return 0
  say "Generating colors from $wallpaper"
  wallust run -c "$HOME/.config/hypr/wallust/wallust.toml" "$wallpaper" >/dev/null 2>&1 || warn "wallust main palette failed"
  if [[ -f "$HOME/.config/hypr/wallust/wallust-kitty.toml" ]]; then
    wallust run -c "$HOME/.config/hypr/wallust/wallust-kitty.toml" "$wallpaper" >/dev/null 2>&1 || warn "wallust kitty palette failed"
  fi
}

download_wallpapers="ask"
for arg in "$@"; do
  case "$arg" in
    --with-wallpapers) download_wallpapers="yes" ;;
    --no-wallpapers) download_wallpapers="no" ;;
    -h|--help)
      printf 'Usage: %s [--with-wallpapers|--no-wallpapers]\n' "$0"
      exit 0
      ;;
    *) die "Unknown option: $arg" ;;
  esac
done

require stow stow
require git git

if [[ "$download_wallpapers" == "ask" ]]; then
  download_wallpapers="no"
  if [[ -t 0 ]]; then
    read -r -p "Download Wallpaper-Bank (~880 MB) to ${WALLPAPER_DIR}? [y/N] " answer
    [[ "$answer" =~ ^[Yy]$ ]] && download_wallpapers="yes"
  fi
fi

trap 'if [[ "$backup_created" == "yes" ]]; then warn "Install did not finish. Existing files are in ${BACKUP_DIR}"; fi' ERR

if is_stowed; then
  say "Existing stow links detected; skipping backup"
else
  say "Backing up conflicting paths to $BACKUP_DIR"
  backup_targets
fi

say "Stowing packages from $REPO_DIR"
cd "$REPO_DIR"
stow --no-folding -t "$HOME" "${PACKAGES[@]}"

# Auto-push of this repo: hook after each commit + hourly timer (git-autopush)
if [ -d "$HOME/dotfiles/.git" ] && [ ! -e "$HOME/dotfiles/.git/hooks/post-commit" ]; then
  printf '#!/bin/sh\n[ -x "$HOME/.local/bin/dotfiles-push" ] && setsid -f "$HOME/.local/bin/dotfiles-push" >/dev/null 2>&1 </dev/null\nexit 0\n' > "$HOME/dotfiles/.git/hooks/post-commit"
  chmod 755 "$HOME/dotfiles/.git/hooks/post-commit"
fi
systemctl --user daemon-reload 2>/dev/null && systemctl --user enable --now dotfiles-push.timer 2>/dev/null || true

if [[ "$download_wallpapers" == "yes" ]]; then
  clone_wallpapers
fi

generate_colors

say "Done"
if [[ "$backup_created" == "yes" ]]; then
  say "Backup: $BACKUP_DIR"
fi
say "Log out and choose Hyprland at the GDM login screen."
say "Press SUPER+H inside Hyprland for the keybind cheat sheet."
