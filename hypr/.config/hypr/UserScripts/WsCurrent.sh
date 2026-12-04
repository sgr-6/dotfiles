#!/usr/bin/env bash
# Waybar: the active workspace number, updated on every switch (Hyprland socket2).
# Hover the number to see all workspaces; scroll on it to switch.
sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"

show() {
  id=$(hyprctl activeworkspace -j 2>/dev/null | jq -r '.id // empty')
  [ -n "$id" ] && printf '{"text":"%s","tooltip":"Workspace %s\\nHover to see all, scroll to switch"}\n' "$id" "$id"
}

show
socat -U - "UNIX-CONNECT:$sock" | while read -r line; do
  case "$line" in
    workspace\>\>*|focusedmon\>\>*|createworkspace\>\>*|destroyworkspace\>\>*) show ;;
  esac
done
