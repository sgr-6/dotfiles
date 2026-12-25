#!/usr/bin/env bash
# Live device screensaver for Hyprland. Settings > power & idle sets its timer and style.
#
#   Screensaver.sh start          hypridle, after the screensaver timer (not while locked)
#   Screensaver.sh preview [STYLE] show it now (settings menu); STYLE tries one without saving it
#   Screensaver.sh stop [--keep-dim]  close it; --keep-dim (the lock) leaves the screen dimmed
#                                 until you come back or unlock
#   Screensaver.sh resume         hypridle's on-resume: close it and bring the brightness back,
#                                 unless it is only the window (< 3 s) or the lock (< 5 s) opening
#   Screensaver.sh exit ACTION    lock | logout: the dashboard for 2 s first; reboot | poweroff:
#                                 the shutdown log for 3 s (Esc cancels either); at once when
#                                 the exit screen is off. Super+L does not come here: it locks at once
#
# Styles (UserConfigs/user_screensaver.conf): dashboard, session, cipher, btop, log, tree, rotate.
# session runs at font size 16 to be readable; rotate lets sysdash switch kitty's font size
# for it over a private remote-control socket in $RUN (socket-only, this user only).
#
# Closing it: in Hyprland, opening any window counts as activity, so hypridle reports
# "resumed" ~0.1 s after the screensaver opens and its own on-resume cannot close it.
# Each run starts a private hypridle (screensaver-idle.conf, 1 s) once the window is up:
# the first real key, click or mouse movement after that closes it. The sysdash views
# also close on any key or mouse movement over them, and swallow that key.
H="$HOME/.config/hypr"
US="$H/UserScripts"
CONF="$H/UserConfigs/user_screensaver.conf"
RUN="${XDG_RUNTIME_DIR:-/tmp}/hyprset-screensaver"
CLASS=hyprset.screensaver
KITTY=(-o window_padding_width=14 -o confirm_os_window_close=0 -o cursor_blink_interval=0
       -o mouse_hide_wait=0.5 -o font_size=11 -o background_opacity=1 --start-as fullscreen)
SYSDASH=(/usr/bin/python3 -I "$US/sysdash.py")
BL="$US/backlight.py"   # smooth dimming: the "dim" setting, saved brightness, one fade at a time

theme() { # the wallust palette's background and text, read fresh at every start (new wallpaper,
          # new theme); sysdash.py takes its accent colours from the same palette
  local bg fg
  read -r bg fg < <("${SYSDASH[@]}" theme 2>/dev/null)
  KITTY+=(-o "background=${bg:-#16121C}" -o "foreground=${fg:-#E6E1EE}")
}

setting() { sed -n "s/^$1=\([a-z]*\).*/\1/p" "$CONF" 2>/dev/null | head -1; }
running() { [ -f "$RUN/kitty.pid" ] && kill -0 "$(cat "$RUN/kitty.pid")" 2>/dev/null; }

btop_conf() { # btop as a screensaver: theme colours, never the NVIDIA GPU, saves nothing
  # (btop only takes themes from a themes folder, hence --themes-dir "$RUN" below)
  mkdir -p "$RUN/themes"
  "${SYSDASH[@]}" theme btop "$RUN/themes/hyprset.theme" 2>/dev/null
  sed -e 's|^color_theme = .*|color_theme = "hyprset"|' \
      -e 's|^theme_background = .*|theme_background = false|' \
      -e 's|^save_config_on_exit = .*|save_config_on_exit = false|' \
      -e 's|^shown_gpus = .*|shown_gpus = "intel"|' \
      -e 's|^shown_boxes = .*|shown_boxes = "cpu mem net proc"|' \
      "$HOME/.config/btop/btop.conf" > "$RUN/btop.conf"
  printf '%s' "$RUN/btop.conf"
}

supervise() { # runs detached: the window, then the watcher, then the clean-up
  local style="${1:-$(setting style)}" cmd k w=""
  mkdir -p "$RUN"
  case "$style" in
    btop) cmd=(btop -c "$(btop_conf)" --themes-dir "$RUN/themes" --force-utf) ;;
    session) cmd=("${SYSDASH[@]}" session); KITTY+=(-o font_size=16) ;;
    rotate) cmd=("${SYSDASH[@]}" rotate); rm -f "$RUN/kitty.sock"
            KITTY+=(-o allow_remote_control=socket-only --listen-on "unix:$RUN/kitty.sock") ;;
    log|tree|cipher) cmd=("${SYSDASH[@]}" "$style") ;;
    *) cmd=("${SYSDASH[@]}" dashboard) ;;
  esac
  theme
  date +%s > "$RUN/started"
  kitty --class "$CLASS" "${KITTY[@]}" nice -n 10 "${cmd[@]}" >/dev/null 2>&1 &
  k=$!
  echo "$k" > "$RUN/kitty.pid"
  sleep 1.5
  if kill -0 "$k" 2>/dev/null; then
    hypridle -c "$H/screensaver-idle.conf" >/dev/null 2>&1 &
    w=$!
    echo "$w" > "$RUN/watch.pid"
    "$BL" screensaver >/dev/null 2>&1 &
  fi
  wait "$k"
  [ -e "$RUN/keepdim" ] || "$BL" restore 0.35 >/dev/null 2>&1 &
  [ -n "$w" ] && kill "$w" 2>/dev/null
  rm -f "$RUN/kitty.pid" "$RUN/watch.pid" "$RUN/started" "$RUN/kitty.sock"
}

start() { running || setsid -f "$0" _supervise "$@" >/dev/null 2>&1; }

stop() {
  local p
  for p in kitty watch; do
    [ -f "$RUN/$p.pid" ] && kill "$(cat "$RUN/$p.pid")" 2>/dev/null
  done
  return 0
}

act() {
  if [ -n "${SCREENSAVER_DRY:-}" ]; then echo "would $1"; return 0; fi   # tests
  case "$1" in
    lock) "$H/scripts/LockScreen.sh" ;;
    logout) "$H/scripts/Logout.sh" ;;
    reboot) awww kill >/dev/null 2>&1; systemctl reboot ;;
    poweroff) awww kill >/dev/null 2>&1; systemctl poweroff ;;
  esac
}

exit_screen() { # exit_screen <action>: the dashboard for 2 s first, unless it is switched off
  local res="$RUN/exit.result"
  if [ "$(setting exit_screen)" != off ]; then
    stop
    mkdir -p "$RUN"
    rm -f "$res"
    # if the window cannot open, the action still runs: a lock must never wait on this
    theme
    local secs=2 more=()
    case "$1" in reboot|poweroff) secs=3; more=(-o font_size=13) ;; esac   # the shutdown log
    timeout 10 kitty --class hyprset.exit "${KITTY[@]}" "${more[@]}" "${SYSDASH[@]}" exit "$1" "$secs" "$res" >/dev/null 2>&1
    if [ "$(cat "$res" 2>/dev/null)" = cancel ]; then
      rm -f "$res"
      return 0
    fi
  fi
  act "$1"
}

resume() { # input after an idle timer: you are back
  local now; now=$(date +%s)
  [ $(( now - $(cat "$RUN/started" 2>/dev/null || echo 0) )) -lt 3 ] && return 0   # only the window opening
  [ $(( now - $(cat "$RUN/keepdim" 2>/dev/null || echo 0) )) -lt 5 ] && return 0   # only the lock opening
  rm -f "$RUN/keepdim"
  stop
  "$BL" restore 0.35 >/dev/null 2>&1 &
}

case "${1:-}" in
  start) if pgrep -x hyprlock >/dev/null; then "$BL" screensaver >/dev/null 2>&1 &   # locked: just dim
         else start; fi ;;
  preview) case "${2:-}" in ""|dashboard|session|cipher|btop|log|tree|rotate) start ${2:+"$2"} ;;
             *) echo "styles: dashboard session cipher btop log tree rotate" >&2; exit 1 ;; esac ;;
  stop) if [ "${2:-}" = --keep-dim ]; then   # the lock: stay dimmed, brighten again on unlock
          mkdir -p "$RUN"; date +%s > "$RUN/keepdim"
          setsid -f "$0" _unlocked >/dev/null 2>&1
        fi
        stop ;;
  resume) resume ;;
  _unlocked) # wait for the lock to show (5 s at most) and to go away, then the brightness returns
     for _ in $(seq 50); do pgrep -x hyprlock >/dev/null && break; sleep 0.1; done
     while pgrep -x hyprlock >/dev/null; do sleep 1; done
     rm -f "$RUN/keepdim"; "$BL" restore 0.4 >/dev/null 2>&1 ;;
  exit) case "${2:-}" in lock|logout|reboot|poweroff) exit_screen "$2" ;;
          *) echo "usage: $0 exit lock|logout|reboot|poweroff" >&2; exit 1 ;; esac ;;
  _supervise) supervise "${2:-}" ;;
  *) sed -n '2,10p' "$0" >&2; exit 1 ;;
esac
