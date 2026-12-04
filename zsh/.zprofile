# Login shell (GDM starts GNOME and Hyprland through this), so the desktop
# session gets the same user command folders ~/.bashrc used to add.
typeset -U path PATH
[ -d "$HOME/bin" ] && path=("$HOME/bin" $path)
[ -d "$HOME/.opencode/bin" ] && path=("$HOME/.opencode/bin" $path)
path=("$HOME/.local/bin" $path)
export PATH

#if [ -z "${DISPLAY}" ] && [ "${XDG_VTNR}" -eq 1 ]; then
#       Hyprland
#fi
