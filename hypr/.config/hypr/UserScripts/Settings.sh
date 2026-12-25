#!/usr/bin/env bash
# Raw settings for Hyprland: rofi pages, terminal tools for the deep end.
#
#   Settings.sh            main page              Settings.sh <page>   open one page
#   pages: wifi bluetooth sound display power nightlight touchpad keyboard windows
#          appearance accessibility notifications sharing apps printers privacy
#          users datetime region system about
#
# Every page is native: no GNOME window opens from here. Settings both desktops
# share (dark style, power mode, power button, clock format, text and cursor size,
# default apps, language, sharing) are written where GNOME reads them too.
#
# Nothing here keeps its own copy of a setting. Every row shows the live value
# (Hyprland, NetworkManager, BlueZ, PipeWire, logind, hypridle) and every change
# goes to the real place: the Hyprland config files under ~/.config/hypr (saved
# files are applied by LuaConfigWatch.sh), hypridle.conf, or the service itself.
# So the bar, this menu, a hand-edited file and GNOME (for the settings both
# desktops share: dark style, power mode, power button) always agree.

H="$HOME/.config/hypr"
SCRIPTS="$H/scripts"
US="$H/UserScripts"
CONF_INPUT="$H/UserConfigs/user_settings.lua"
CONF_LOOK="$H/UserConfigs/user_decorations.lua"
CONF_MON="$H/UserConfigs/monitors.lua"
THEME="$H/rofi/raw-menu.rasi"
EDIT() { /usr/bin/python3 -I "$US/settings-edit.py" "$@"; }
PP=(net.hadess.PowerProfiles /net/hadess/PowerProfiles net.hadess.PowerProfiles)
POWER_KEY=(org.gnome.settings-daemon.plugins.power power-button-action)

# ---- plumbing ----------------------------------------------------------------
ROW=()      # the keys of the rows on screen, in order
LINES=()    # the text of those rows
row() { ROW+=("$1"); LINES+=("$(printf '%-2s %-22s %s' "$2" "$3" "$4")"); }
clear_rows() { ROW=(); LINES=(); }

# menu <prompt> [selected-row] -> sets KEY (the chosen row's key) and SEL (its row); non-zero on Esc.
# Called directly, never in $(...): a subshell would lose SEL, the row to come back to.
menu() {
  if [ -n "${SETTINGS_DRY:-}" ]; then printf '[%s]\n' "$1" >&2; printf '  %s\n' "${LINES[@]}" >&2; return 1; fi
  local i
  i=$(printf '%s\n' "${LINES[@]}" | rofi -dmenu -i -no-custom -format i \
      -hover-select -me-select-entry '' -me-accept-entry MousePrimary \
      -selected-row "${2:-0}" -p "$1" -theme "$THEME" -m "$MON" \
      -theme-str 'window {width: 560px;} listview {lines: 21;}') || return 1
  [ -n "$i" ] || return 1
  SEL=$i KEY=${ROW[$i]}
}

# pick <prompt> <current> <option>... -> prints the chosen option (rows: "value  label")
pick() {
  local prompt=$1 cur=$2 sel=0 n=0 o; shift 2
  clear_rows
  for o in "$@"; do
    [ "${o%%|*}" = "$cur" ] && sel=$n
    row "${o%%|*}" "$([ "${o%%|*}" = "$cur" ] && echo 󰄬 || echo ' ')" "${o#*|}" ""
    n=$((n + 1))
  done
  menu "$prompt" "$sel" || return 1
  printf '%s' "$KEY"
}

term() { # a terminal tool in a floating window (window rule: class hyprset.tui)
  setsid -f kitty --class hyprset.tui --title "$1" "$@" >/dev/null 2>&1
}
about() { setsid -f kitty --class hyprset.tui --title about --hold fastfetch >/dev/null 2>&1; }
note() { notify-send -u low -a settings "$1" "${2:-}"; }
opt() { # the live value of a Hyprland option
  hyprctl -j getoption "$1" 2>/dev/null |
    jq -r 'if has("bool") then .bool elif has("int") then .int elif has("float") then .float
           else (.str // .css // .custom // .vec2 // empty) end' 2>/dev/null
}
onoff() { case "$1" in 1|true|yes|on) echo on ;; *) echo off ;; esac; }
flip() { case "$1" in 1|true|yes|on) echo false ;; *) echo true ;; esac; }
mins() { [ "${1:-0}" -gt 0 ] 2>/dev/null && { [ "$1" -lt 60 ] && echo "${1} s" || echo "$(( $1 / 60 )) min"; } || echo never; }
lua_str() { printf '"%s"' "$1"; }
stay_awake() { systemctl --user is-active --quiet idle-inhibit.service; }

# ---- wi-fi -------------------------------------------------------------------
wifi_now() { # the network the wi-fi card is on, without the scan "nmcli dev wifi" starts (up to 5 s)
  local dev con
  dev=$(nmcli -t -f DEVICE,TYPE dev 2>/dev/null | awk -F: '$2=="wifi"{print $1; exit}')
  con=$(nmcli -t -g GENERAL.CONNECTION dev show "$dev" 2>/dev/null)
  [ -n "$con" ] && nmcli -t -g 802-11-wireless.ssid con show "$con" 2>/dev/null
}
page_wifi() {
  local sel=0 k ssid
  while :; do
    clear_rows
    local radio; radio=$(nmcli radio wifi)
    row radio 󰖩 "wi-fi" "$([ "$radio" = enabled ] && echo on || echo off)"
    row airplane 󰀝 "airplane mode" "$(rfkill list wlan 2>/dev/null | grep -q 'Soft blocked: yes' && echo on || echo off)"
    if nmcli -t -f NAME con show | grep -qx Hotspot; then
      row hotspot 󰀂 "hotspot" "$(nmcli -t -f NAME con show --active | grep -qx Hotspot && echo on || echo off)"
    fi
    if [ "$radio" = enabled ]; then
      row rescan 󰑐 "scan again" ""
      local cur; cur=$(wifi_now)
      while IFS=: read -r use s sig sec; do
        [ -n "$s" ] || continue
        row "net:$s" "$([ "$use" = '*' ] && echo 󰄬 || echo 󰤨)" "$s" "$sig%${sec:+  ${sec,,}}"
      done < <(nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY dev wifi list --rescan no 2>/dev/null | awk -F: '!seen[$2]++')
    fi
    row nmtui 󰆍 "wired, vpn, proxy" "nmtui ›"
    menu "wi-fi" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      radio) nmcli radio wifi "$([ "$radio" = enabled ] && echo off || echo on)" ;;
      airplane) SWAYNC_TOGGLE_STATE=$("$US/QuickSettings.sh" get airplane | grep -q true && echo false || echo true) \
                  "$US/QuickSettings.sh" toggle airplane ;;
      hotspot) nmcli -t -f NAME con show --active | grep -qx Hotspot && nmcli con down Hotspot >/dev/null || nmcli con up Hotspot >/dev/null ;;
      rescan) nmcli dev wifi rescan 2>/dev/null; sleep 2 ;;
      nmtui) "$US/Tool.sh" wifi; exit 0 ;;
      net:*) ssid=${k#net:}
        if [ "$ssid" = "$(wifi_now)" ]; then
          case $(pick "$ssid" "" "disconnect|disconnect" "forget|forget this network") in
            disconnect) nmcli con down id "$ssid" >/dev/null 2>&1 ;;
            forget) nmcli con delete id "$ssid" >/dev/null 2>&1 && note "wi-fi" "forgot $ssid" ;;
          esac
        elif nmcli -t -f NAME con show | grep -qxF "$ssid"; then
          nmcli con up id "$ssid" >/dev/null 2>&1 && note "wi-fi" "connected to $ssid" || note "wi-fi" "could not connect to $ssid"
        else  # new network: the password is typed in nmtui, never passes through here
          term nmtui-connect "$ssid"; exit 0
        fi ;;
    esac
  done
}

# ---- bluetooth ---------------------------------------------------------------
bt_on() { bluetoothctl show 2>/dev/null | grep -q 'Powered: yes'; }
page_bluetooth() {
  local sel=0 k mac
  while :; do
    clear_rows
    row power 󰂯 "bluetooth" "$(bt_on && echo on || echo off)"
    if bt_on; then
      while read -r _ mac name; do
        local c; c=$(bluetoothctl info "$mac" 2>/dev/null | grep -q 'Connected: yes' && echo connected || echo '—')
        row "dev:$mac" "$([ "$c" = connected ] && echo 󰂱 || echo 󰂲)" "$name" "$c"
      done < <(bluetoothctl devices Paired 2>/dev/null)
      row scan 󰂰 "add a device" "scan 8 s ›"
    fi
    row tui 󰆍 "bluetoothctl" "terminal ›"
    menu "bluetooth" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      power) SWAYNC_TOGGLE_STATE=$(bt_on && echo false || echo true) "$US/QuickSettings.sh" toggle bluetooth ;;
      tui) term bluetoothctl; exit 0 ;;
      dev:*) mac=${k#dev:}
        case $(pick "$(bluetoothctl info "$mac" | sed -n 's/^\s*Name: //p')" "" "toggle|connect / disconnect" "remove|remove device") in
          toggle) if bluetoothctl info "$mac" | grep -q 'Connected: yes'; then bluetoothctl disconnect "$mac" >/dev/null
                  else bluetoothctl connect "$mac" >/dev/null || note bluetooth "could not connect"; fi ;;
          remove) bluetoothctl remove "$mac" >/dev/null ;;
        esac ;;
      scan) note bluetooth "scanning for 8 s"
        bluetoothctl --timeout 8 scan on >/dev/null 2>&1
        local opts=() m n
        while read -r _ m n; do
          bluetoothctl info "$m" | grep -q 'Paired: yes' && continue
          [ "$n" = "${m//:/-}" ] && continue   # nameless beacons
          opts+=("$m|$n")
        done < <(bluetoothctl devices 2>/dev/null)
        [ ${#opts[@]} -eq 0 ] && { note bluetooth "no new devices found"; continue; }
        mac=$(pick "pair" "" "${opts[@]}") || continue
        if bluetoothctl pair "$mac" >/dev/null 2>&1 && bluetoothctl trust "$mac" >/dev/null && bluetoothctl connect "$mac" >/dev/null 2>&1; then
          note bluetooth "paired"
        else  # devices that show a PIN need the interactive agent
          note bluetooth "this device needs a PIN: pair it in the terminal (pair $mac)"; term bluetoothctl; exit 0
        fi ;;
    esac
  done
}

# ---- sound -------------------------------------------------------------------
vol() { wpctl get-volume "$1" 2>/dev/null | awk '{v=int($2*100+0.5); m=($3=="[MUTED]")?" muted":""; print v "%" m}'; }
dev_name() { pactl -f json list "$1" 2>/dev/null | jq -r --arg n "$(pactl "get-default-${1%s}")" '.[] | select(.name==$n) | .description'; }
page_sound() {
  local sel=0 k v
  while :; do
    clear_rows
    row outvol 󰕾 "output volume" "$(vol @DEFAULT_AUDIO_SINK@)"
    row outdev 󰓃 "output device" "$(dev_name sinks) ›"
    row invol 󰍬 "input volume" "$(vol @DEFAULT_AUDIO_SOURCE@)"
    row indev 󰍮 "input device" "$(dev_name sources) ›"
    row mixer 󰆍 "wiremix" "mixer, apps ›"
    row pavu 󰕾 "volume control" "pavucontrol ›"
    menu "sound" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      outvol|invol)
        local t=@DEFAULT_AUDIO_SINK@; [ "$k" = invol ] && t=@DEFAULT_AUDIO_SOURCE@
        local cur; cur=$(vol "$t"); cur=${cur%%%*}
        v=$(pick "${k%vol} volume" "$cur" "mute|mute / unmute" 0\|0% 10\|10% 25\|25% 40\|40% 50\|50% 60\|60% 70\|70% 80\|80% 90\|90% 100\|100%) || continue
        if [ "$v" = mute ]; then wpctl set-mute "$t" toggle; else wpctl set-mute "$t" 0; wpctl set-volume "$t" "$v%"; fi ;;
      outdev|indev)
        local kind=sinks; [ "$k" = indev ] && kind=sources
        local opts=() name desc
        while IFS=$'\t' read -r name desc; do opts+=("$name|$desc"); done < <(pactl -f json list "$kind" |
          jq -r '.[] | select(.name | test("\\.monitor$") | not) | [.name, .description] | @tsv')
        v=$(pick "${kind%s}" "$(pactl "get-default-${kind%s}")" "${opts[@]}") || continue
        pactl "set-default-${kind%s}" "$v" ;;
      mixer) "$US/Tool.sh" mixer; exit 0 ;;
      pavu) setsid -f pavucontrol >/dev/null 2>&1; exit 0 ;;
    esac
  done
}

# ---- display -----------------------------------------------------------------
mon_json() { hyprctl -j monitors | jq -c '.[0]'; }
apply_display() { # apply_display <lua-key> <value> <label>: write, apply, keep or revert after 15 s
  local old; old=$(EDIT lua-get "$CONF_MON" "monitor.$1")
  EDIT lua-set "$CONF_MON" "monitor.$1" "$2" || return
  sleep 1.5
  local a; a=$(printf '%s\n' "󰄬  keep this setting" "󰜺  revert (automatic in 15 s)" |
    timeout 15 rofi -dmenu -i -no-custom -p "$3?" -theme "$THEME" -m "$MON" -theme-str 'window {width: 380px;}')
  if [[ "$a" != *keep* ]]; then EDIT lua-set "$CONF_MON" "monitor.$1" "$old"; note display "reverted"; fi
}
page_display() {
  local sel=0 k v m
  while :; do
    m=$(mon_json)
    local w h r s name
    read -r name w h r s < <(jq -r '"\(.name) \(.width) \(.height) \(.refreshRate|round) \(.scale)"' <<<"$m")
    clear_rows
    row bright 󰃟 "brightness" "$(brightnessctl -m | cut -d, -f4)"
    row res 󰍹 "resolution" "${w}x$h ›"
    row rate 󰑓 "refresh rate" "$r Hz ›"
    row scale 󰁌 "scale" "$s ›"
    row night 󰖔 "night light" "$("$SCRIPTS/Hyprsunset.sh" status | grep -q '"class":"on"' && echo on || echo off) ›"
    row arrange 󰍺 "arrange screens" "nwg-displays ›"
    menu "display  ($name)" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      bright) v=$(pick "brightness" "" 5\|5% 10\|10% 15\|15% 25\|25% 40\|40% 50\|50% 60\|60% 75\|75% 90\|90% 100\|100%) && brightnessctl -q set "$v%" ;;
      res)
        local opts=() x
        for x in $(jq -r '.availableModes[] | sub("@.*"; "")' <<<"$m" | awk '!seen[$0]++'); do opts+=("$x|$x"); done
        v=$(pick "resolution" "${w}x$h" "${opts[@]}") || continue
        [ "$v" = "${w}x$h" ] && continue
        local best; best=$(jq -r --arg r "$v" '[.availableModes[] | select(startswith($r + "@")) | sub(".*@"; "") | sub("Hz"; "") | tonumber] | max' <<<"$m")
        apply_display mode "$(lua_str "$v@$best")" "keep ${v}" ;;
      rate)
        local opts=() x
        for x in $(jq -r --arg r "${w}x$h" '.availableModes[] | select(startswith($r + "@")) | sub(".*@"; "") | sub("Hz"; "")' <<<"$m"); do opts+=("$x|$(printf '%.0f Hz' "$x")"); done
        v=$(pick "refresh rate" "" "${opts[@]}") || continue
        apply_display mode "$(lua_str "${w}x$h@$v")" "keep $(printf '%.0f' "$v") Hz" ;;
      scale)
        v=$(pick "scale" "$s" 1\|100% 1.25\|125% 1.5\|150% 1.666667\|167% 2\|200%) || continue
        apply_display scale "$(lua_str "$v")" "keep scale $v" ;;
      night) page_nightlight ;;
      arrange) setsid -f nwg-displays >/dev/null 2>&1; exit 0 ;;
    esac
  done
}

# screensaver style and the exit screen: UserConfigs/user_screensaver.conf (Screensaver.sh)
SS_CONF="$H/UserConfigs/user_screensaver.conf"
ss_get() { sed -n "s/^$1=\([a-z]*\).*/\1/p" "$SS_CONF" 2>/dev/null | head -1; }
ss_put() { sed --follow-symlinks -i "s/^$1=.*/$1=$2/" "$SS_CONF"; }
ss_label() { case "$(ss_get style)" in btop) echo btop ;; log) echo "live system log" ;; tree) echo "process tree" ;;
  session) echo "hacking session" ;; cipher) echo "encryption" ;; rotate) echo "rotating views" ;; *) echo "live dashboard" ;; esac; }

# ---- power & idle ------------------------------------------------------------
restart_idle() { systemctl --user restart hypridle.service 2>/dev/null || "$SCRIPTS/HypridleStartup.sh" >/dev/null 2>&1 & }
page_power() {
  local sel=0 k v t
  while :; do
    t=$(EDIT idle-get)
    local ss lock off susp paused=""
    read -r ss lock off susp < <(jq -r '"\(.screensaver) \(.lock) \(."screen-off") \(.suspend)"' <<<"$t")
    stay_awake && paused="  (paused)"
    clear_rows
    row awake 󰈈 "stay awake" "$(stay_awake && echo on || echo off)"
    row mode 󰾅 "power mode" "$(busctl get-property "${PP[@]}" ActiveProfile | cut -d'"' -f2)"
    row ss 󰔎 "screensaver" "$(mins "$ss")$paused"
    row style 󰍹 "screensaver style" "$(ss_label) ›"
    row dim 󰃞 "dim when idle" "$(case "$(ss_get dim)" in off) echo off ;; light) echo "a little (70%)" ;; low) echo "a lot (30%)" ;; *) echo "half (50%)" ;; esac)"
    row exitscr 󰐥 "before lock / power" "$([ "$(ss_get exit_screen)" = off ] && echo instant || echo "dashboard · shutdown log")"
    row lock 󰌾 "lock screen" "$(mins "$lock")$paused"
    row off 󰶐 "screen off" "$(mins "$off")$paused"
    row susp 󰤄 "automatic suspend" "$(mins "$susp")$paused"
    row key 󰐥 "power button" "$(gsettings get "${POWER_KEY[@]}" | tr -d "'" | sed 's/interactive/power menu/')"
    row batt 󰁹 "battery" "$(upower -i "$(upower -e | grep -m1 BAT)" | awk '/percentage/{p=$2} /state/{s=$2} END{sub("pending-charge","plugged in, not charging",s); sub("fully-charged","full",s); print p" · "s}') ›"
    menu "power & idle" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      awake) "$SCRIPTS/IdleInhibit.sh" toggle ;;
      mode) v=$(pick "power mode" "$(busctl get-property "${PP[@]}" ActiveProfile | cut -d'"' -f2)" \
                 "power-saver|power saver" "balanced|balanced" "performance|performance") &&
              busctl set-property "${PP[@]}" ActiveProfile s "$v" ;;
      ss) v=$(pick "screensaver after" "$ss" 0\|off 60\|1\ min 120\|2\ min 300\|5\ min 540\|9\ min 900\|15\ min 1800\|30\ min "preview|preview now") || continue
          if [ "$v" = preview ]; then "$US/Screensaver.sh" preview; exit 0; fi
          EDIT idle-set screensaver "$v" && restart_idle
          [ "$v" -gt 0 ] && [ "$lock" -gt 0 ] && [ "$v" -ge "$lock" ] && note "screensaver" "it comes after the lock ($(mins "$lock")), so you will not see it" ;;
      style) v=$(pick "screensaver style" "$(ss_get style)" "dashboard|live dashboard" "session|hacking session (real commands typed live)" "cipher|encryption (live chacha20 · sha256)" "btop|btop" "log|live system log" \
                 "tree|process tree" "rotate|rotating views (20 s each)" "preview|preview now") || continue
             if [ "$v" = preview ]; then "$US/Screensaver.sh" preview; exit 0; fi
             ss_put style "$v" ;;
      dim) v=$(pick "dim when idle (screensaver, lock screen, before screen off)" "$(ss_get dim)" "light|a little (70%)" "half|half (50%)" \
               "low|a lot (30%)" "off|off (only the fade to black at screen off)") || continue
           if grep -q "^dim=" "$SS_CONF"; then ss_put dim "$v"; else echo "dim=$v" >> "$SS_CONF"; fi ;;
      exitscr) ss_put exit_screen "$([ "$(ss_get exit_screen)" = off ] && echo on || echo off)" ;;
      lock) v=$(pick "lock screen after" "$lock" 60\|1\ min 120\|2\ min 300\|5\ min 600\|10\ min 900\|15\ min 1800\|30\ min 0\|never) && EDIT idle-set lock "$v" && restart_idle ;;
      off)  v=$(pick "screen off after" "$off" 60\|1\ min 120\|2\ min 300\|5\ min 600\|10\ min 720\|12\ min 900\|15\ min 1800\|30\ min 0\|never) && EDIT idle-set screen-off "$v" && restart_idle ;;
      susp) v=$(pick "suspend after" "$susp" 0\|never 900\|15\ min 1200\|20\ min 1800\|30\ min 2700\|45\ min 3600\|1\ hour) && EDIT idle-set suspend "$v" && restart_idle ;;
      key) v=$(pick "power button" "$(gsettings get "${POWER_KEY[@]}" | tr -d "'")" \
                "suspend|suspend" "interactive|power menu" "nothing|nothing") && gsettings set "${POWER_KEY[@]}" "$v" ;;
      batt) "$US/BatteryInfo.sh" ;;
    esac
  done
}

# ---- night light -------------------------------------------------------------
page_nightlight() {
  local sel=0 k v
  while :; do
    local temp; temp=$(cat "$HOME/.cache/.hyprsunset_temp" 2>/dev/null || echo 4500)
    clear_rows
    row on 󰖔 "night light" "$("$SCRIPTS/Hyprsunset.sh" status | grep -q '"class":"on"' && echo on || echo off)"
    row temp 󰔄 "warmth" "${temp} K ›"
    menu "night light" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      on) "$SCRIPTS/Hyprsunset.sh" toggle >/dev/null ;;
      temp) v=$(pick "warmth" "$temp" "2700|2700 K  warmest" "3500|3500 K" "4000|4000 K" "4500|4500 K" "5000|5000 K" "5500|5500 K  mildest") || continue
            echo "$v" > "$HOME/.cache/.hyprsunset_temp"
            "$SCRIPTS/Hyprsunset.sh" status | grep -q '"class":"on"' && "$SCRIPTS/Hyprsunset.sh" on >/dev/null ;;
    esac
  done
}

# ---- touchpad & mouse --------------------------------------------------------
toggle_input() { # toggle_input <hyprctl option> <lua path>
  EDIT lua-set "$CONF_INPUT" "$2" "$(flip "$(opt "$1")")"
}
page_touchpad() {
  local sel=0 k v
  while :; do
    clear_rows
    row tap 󰟸 "tap to click" "$(onoff "$(opt input:touchpad:tap-to-click)")"
    row nat 󰹹 "natural scrolling" "$(onoff "$(opt input:touchpad:natural_scroll)")"
    row dwt 󰌌 "off while typing" "$(onoff "$(opt input:touchpad:disable_while_typing)")"
    row cf 󰍽 "2-finger right click" "$(onoff "$(opt input:touchpad:clickfinger_behavior)")"
    row speed 󰇀 "pointer speed" "$(opt input:sensitivity | awk '{printf "%+.2f", $1}') ›"
    row mnat 󰍽 "mouse natural scroll" "$(onoff "$(opt input:natural_scroll)")"
    row left 󰍽 "left-handed" "$(onoff "$(opt input:left_handed)")"
    menu "touchpad & mouse" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      tap) toggle_input input:touchpad:tap-to-click config.input.touchpad.tap_to_click ;;
      nat) toggle_input input:touchpad:natural_scroll config.input.touchpad.natural_scroll ;;
      dwt) toggle_input input:touchpad:disable_while_typing config.input.touchpad.disable_while_typing ;;
      cf) toggle_input input:touchpad:clickfinger_behavior config.input.touchpad.clickfinger_behavior ;;
      mnat) toggle_input input:natural_scroll config.input.natural_scroll ;;
      left) toggle_input input:left_handed config.input.left_handed ;;
      speed) v=$(pick "pointer speed" "" "-0.5|slow" "-0.25|slower" "0|default" "0.25|faster" "0.5|fast" "0.75|fastest") &&
             EDIT lua-set "$CONF_INPUT" config.input.sensitivity "$v" ;;
    esac
  done
}

# ---- keyboard ----------------------------------------------------------------
page_keyboard() {
  local sel=0 k v
  while :; do
    local layouts opts_now; layouts=$(opt input:kb_layout); opts_now=$(opt input:kb_options)
    clear_rows
    row layouts 󰌌 "layouts" "${layouts//,/, } ›"
    [[ "$layouts" == *,* ]] && row next 󰑓 "switch layout" "$(hyprctl -j devices | jq -r '[.keyboards[] | select(.main)][0].active_keymap // empty')"
    row delay 󰔛 "repeat delay" "$(opt input:repeat_delay) ms ›"
    row rate 󰑓 "repeat rate" "$(opt input:repeat_rate)/s ›"
    row caps 󰘲 "caps lock = escape" "$([[ "$opts_now" == *caps:escape* ]] && echo on || echo off)"
    row num 󰎠 "num lock at login" "$(onoff "$(opt input:numlock_by_default)")"
    row keys 󰌓 "shortcuts" "›"
    menu "keyboard" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      layouts)
        local cur=() o l; IFS=, read -ra cur <<<"$layouts"
        o=("add|add a layout ›"); for l in "${cur[@]}"; do [ ${#cur[@]} -gt 1 ] && o+=("rm:$l|remove $l"); done
        v=$(pick "layouts: ${layouts//,/, }" "" "${o[@]}") || continue
        if [ "$v" = add ]; then
          l=$(localectl list-x11-keymap-layouts 2>/dev/null | rofi -dmenu -i -p "add layout" -theme "$THEME" -m "$MON" -theme-str 'window {width: 320px;} listview {lines: 12;}') || continue
          [[ ",$layouts," == *",$l,"* ]] || EDIT lua-set "$CONF_INPUT" config.input.kb_layout "$(lua_str "$layouts,$l")"
          note keyboard "added $l: switch with the bar's layout button or here"
        else
          l=${v#rm:}; v=$(tr ',' '\n' <<<"$layouts" | grep -vx "$l" | paste -sd,)
          EDIT lua-set "$CONF_INPUT" config.input.kb_layout "$(lua_str "$v")"
        fi ;;
      next) "$SCRIPTS/KeyboardLayout.sh" switch >/dev/null 2>&1 ;;
      delay) v=$(pick "repeat delay" "$(opt input:repeat_delay)" 200\|200\ ms 250\|250\ ms 300\|300\ ms 400\|400\ ms 500\|500\ ms 600\|600\ ms) && EDIT lua-set "$CONF_INPUT" config.input.repeat_delay "$v" ;;
      rate) v=$(pick "repeat rate" "$(opt input:repeat_rate)" 25\|25/s 35\|35/s 50\|50/s 65\|65/s 80\|80/s) && EDIT lua-set "$CONF_INPUT" config.input.repeat_rate "$v" ;;
      caps) if [[ "$opts_now" == *caps:escape* ]]; then v=$(tr ',' '\n' <<<"$opts_now" | grep -vx caps:escape | paste -sd,)
            else v=${opts_now:+$opts_now,}caps:escape; fi
            EDIT lua-set "$CONF_INPUT" config.input.kb_options "$(lua_str "$v")" ;;
      num) toggle_input input:numlock_by_default config.input.numlock_by_default ;;
      keys) "$SCRIPTS/KeyBinds.sh" & exit 0 ;;
    esac
  done
}

# ---- appearance --------------------------------------------------------------
page_appearance() {
  local sel=0 k v
  while :; do
    local gi go; gi=$(opt general:gaps_in | awk '{print $1}'); go=$(opt general:gaps_out | awk '{print $1}')
    clear_rows
    row style 󰔎 "style" "$([ "$(gsettings get org.gnome.desktop.interface color-scheme)" = "'prefer-dark'" ] && echo dark || echo light)"
    row wall 󰸉 "wallpaper" "›"
    row gaps 󰕰 "gaps" "$gi / $go px ›"
    row border 󰢡 "border" "$(opt general:border_size) px ›"
    row blur 󰂵 "blur" "$(onoff "$(opt decoration:blur:enabled)")"
    row dim 󰃞 "dim inactive windows" "$(onoff "$(opt decoration:dim_inactive)")"
    row anim 󰕮 "animations" "$(onoff "$(opt animations:enabled)")"
    row clock 󰥔 "clock format" "$(clock_12h && echo "12 h" || echo "24 h")"
    row gtk 󰏘 "gtk theme & icons" "nwg-look ›"
    row qt6 󰏘 "qt6 apps" "qt6ct ›"
    row qt5 󰏘 "qt5 apps" "qt5ct ›"
    row kv 󰏘 "kvantum theme" "kvantummanager ›"
    menu "appearance" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      style) SWAYNC_TOGGLE_STATE=$([ "$(gsettings get org.gnome.desktop.interface color-scheme)" = "'prefer-dark'" ] && echo false || echo true) "$US/QuickSettings.sh" toggle dark ;;
      wall) "$SCRIPTS/WallpaperSelect.sh" & exit 0 ;;
      gaps) v=$(pick "gaps (inner / outer)" "$gi:$go" "0:0|none" "2:4|2 / 4 px" "4:6|4 / 6 px" "6:10|6 / 10 px" "10:16|10 / 16 px") || continue
            EDIT lua-set "$CONF_LOOK" config.general.gaps_in "${v%:*}" && EDIT lua-set "$CONF_LOOK" config.general.gaps_out "${v#*:}" ;;
      border) v=$(pick "border" "$(opt general:border_size)" 0\|none 1\|1\ px 2\|2\ px 3\|3\ px) && EDIT lua-set "$CONF_LOOK" config.general.border_size "$v" ;;
      blur) EDIT lua-set "$CONF_LOOK" config.decoration.blur.enabled "$(flip "$(opt decoration:blur:enabled)")" ;;
      dim) EDIT lua-set "$CONF_LOOK" config.decoration.dim_inactive "$(flip "$(opt decoration:dim_inactive)")" ;;
      anim) EDIT lua-set "$CONF_INPUT" config.animations.enabled "$(flip "$(opt animations:enabled)")" ;;
      clock) clock_toggle ;;
      gtk) setsid -f nwg-look >/dev/null 2>&1; exit 0 ;;
      qt6) setsid -f qt6ct >/dev/null 2>&1; exit 0 ;;
      qt5) setsid -f qt5ct >/dev/null 2>&1; exit 0 ;;
      kv) setsid -f kvantummanager >/dev/null 2>&1; exit 0 ;;
    esac
  done
}

# ---- windows & workspaces (GNOME: multitasking) ------------------------------
page_windows() {
  local sel=0 k v
  while :; do
    clear_rows
    row layout 󰕰 "layout" "$(opt general:layout) ›"
    row follow 󰇀 "focus follows mouse" "$([ "$(opt input:follow_mouse)" = 0 ] && echo off || echo on)"
    row warp 󰆾 "cursor jumps to focus" "$([ "$(opt cursor:no_warps)" = true ] && echo off || echo on)"
    row hide 󰇀 "hide cursor on typing" "$(onoff "$(opt cursor:hide_on_key_press)")"
    row border 󰩨 "resize from borders" "$(onoff "$(opt general:resize_on_border)")"
    row activate 󰁔 "focus apps that ask" "$(onoff "$(opt misc:focus_on_activate)")"
    row swipe 󰆾 "3-finger swipe" "$([ "$(opt gestures:workspace_swipe_invert)" = true ] && echo natural || echo inverted)"
    row create 󰐕 "swipe makes workspace" "$(onoff "$(opt gestures:workspace_swipe_create_new)")"
    menu "windows & workspaces" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      layout) "$SCRIPTS/HyprLayoutModule.sh" menu >/dev/null 2>&1 & exit 0 ;;
      follow) EDIT lua-set "$CONF_INPUT" config.input.follow_mouse "$([ "$(opt input:follow_mouse)" = 0 ] && echo 1 || echo 0)" ;;
      warp) EDIT lua-set "$CONF_INPUT" config.cursor.no_warps "$(flip "$(opt cursor:no_warps)")" ;;
      hide) EDIT lua-set "$CONF_INPUT" config.cursor.hide_on_key_press "$(flip "$(opt cursor:hide_on_key_press)")" ;;
      border) EDIT lua-set "$CONF_INPUT" config.general.resize_on_border "$(flip "$(opt general:resize_on_border)")" ;;
      activate) EDIT lua-set "$CONF_INPUT" config.misc.focus_on_activate "$(flip "$(opt misc:focus_on_activate)")" ;;
      swipe) EDIT lua-set "$CONF_INPUT" config.gestures.workspace_swipe_invert "$(flip "$(opt gestures:workspace_swipe_invert)")" ;;
      create) EDIT lua-set "$CONF_INPUT" config.gestures.workspace_swipe_create_new "$(flip "$(opt gestures:workspace_swipe_create_new)")" ;;
    esac
  done
}

# ---- accessibility -----------------------------------------------------------
cursor_size() { # GNOME's value (GTK apps), Hyprland's now, and user_env.lua for the next login
  local theme; theme=$(gsettings get org.gnome.desktop.interface cursor-theme | tr -d "'")
  gsettings set org.gnome.desktop.interface cursor-size "$1"
  hyprctl setcursor "$theme" "$1" >/dev/null
  sed --follow-symlinks -i -E "s/^(hl\.env\(\"(XCURSOR|HYPRCURSOR)_SIZE\", \")[0-9]+(\"\) -- settings: cursor size)$/\1$1\3/" "$H/UserConfigs/user_env.lua"
}
page_accessibility() {
  local sel=0 k v
  while :; do
    local text zoom; text=$(gsettings get org.gnome.desktop.interface text-scaling-factor); zoom=$(opt cursor:zoom_factor)
    clear_rows
    row text 󰬴 "text size (apps)" "$(awk -v t="$text" 'BEGIN{printf "%d%%", t*100}') ›"
    row zoom 󰍉 "magnifier" "$(awk -v z="${zoom:-1}" 'BEGIN{printf (z>1 ? "%.1fx" : "off"), z}') ›"
    row cursor 󰇀 "cursor size" "$(gsettings get org.gnome.desktop.interface cursor-size) px ›"
    row contrast 󰔎 "high contrast" "$(onoff "$(gsettings get org.gnome.desktop.a11y.interface high-contrast)")"
    row reader 󰗋 "screen reader (orca)" "$(pgrep -x orca >/dev/null && echo on || echo off)"
    row anim 󰕮 "animations" "$(onoff "$(opt animations:enabled)")"
    menu "accessibility" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      text) v=$(pick "text size (gtk apps, both desktops)" "$text" 1.0\|100% 1.1\|110% 1.25\|125% 1.5\|150% 1.75\|175%) &&
            gsettings set org.gnome.desktop.interface text-scaling-factor "$v" ;;
      zoom) v=$(pick "magnifier (also: Super + scroll)" "" 1\|off 1.5\|1.5x 2\|2x 3\|3x 4\|4x) &&
            hyprctl eval "hl.config({ cursor = { zoom_factor = $v } })" >/dev/null ;;
      cursor) v=$(pick "cursor size (both desktops)" "$(gsettings get org.gnome.desktop.interface cursor-size)" 24\|24\ px 32\|32\ px 48\|48\ px 64\|64\ px 96\|96\ px) && cursor_size "$v" ;;
      contrast) gsettings set org.gnome.desktop.a11y.interface high-contrast "$(flip "$(gsettings get org.gnome.desktop.a11y.interface high-contrast)")" ;;
      reader) if pgrep -x orca >/dev/null; then pkill -x orca; else setsid -f orca >/dev/null 2>&1; fi; sleep 0.3 ;;
      anim) EDIT lua-set "$CONF_INPUT" config.animations.enabled "$(flip "$(opt animations:enabled)")" ;;
    esac
  done
}

# ---- system ------------------------------------------------------------------
page_system() {
  local sel=0 k v
  while :; do
    clear_rows
    row name 󰌢 "device name" "$(hostname) ›"
    row monitor 󰓅 "processes & memory" "btop ›"
    row disk 󰋊 "disk usage" "gdu ›"
    row logs 󰌱 "system log" "journalctl, this boot ›"
    row nvtop 󰢮 "gpu monitor" "nvtop · wakes the nvidia gpu ›"
    row nvidia 󰢮 "nvidia settings" "wakes the nvidia gpu ›"
    row about 󰋼 "about" "fastfetch ›"
    menu "system" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      name) v=$(ask "device name (network, bluetooth)" "$(hostname)") && run hostnamectl set-hostname "$v" ;;
      monitor) "$US/Tool.sh" monitor; exit 0 ;;
      disk) "$US/Tool.sh" disk; exit 0 ;;
      logs) term journalctl -b -e; exit 0 ;;
      nvtop) term nvtop; exit 0 ;;
      nvidia) setsid -f nvidia-settings >/dev/null 2>&1; exit 0 ;;
      about) about; exit 0 ;;
    esac
  done
}

# ---- notifications -----------------------------------------------------------
page_notifications() {
  local sel=0 k
  while :; do
    clear_rows
    row dnd 󰂛 "do not disturb" "$([ "$(swaync-client -D 2>/dev/null)" = true ] && echo on || echo off)"
    row clear 󰎟 "clear all" "$(swaync-client -c 2>/dev/null) waiting"
    row panel 󰂚 "open the panel" "›"
    menu "notifications" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      dnd) swaync-client -d >/dev/null ;;
      clear) swaync-client -C >/dev/null ;;
      panel) swaync-client -t -sw >/dev/null; exit 0 ;;
    esac
  done
}

# ---- input helpers -------------------------------------------------------------
ask() { # ask <prompt> [prefill] -> prints what was typed; non-zero on Esc or nothing typed
  [ -n "${SETTINGS_DRY:-}" ] && return 1
  local a; a=$(rofi -dmenu -p "$1" -filter "${2:-}" -theme "$THEME" -m "$MON" \
      -theme-str 'window {width: 560px;} listview {lines: 0;}' </dev/null) || return 1
  [ -n "$a" ] && printf '%s' "$a"
}
choose() { # choose <prompt> <current> (list on stdin) -> prints the chosen line; type to filter
  [ -n "${SETTINGS_DRY:-}" ] && return 1
  rofi -dmenu -i -no-custom -p "$1" -select "$2" -theme "$THEME" -m "$MON" \
    -theme-str 'window {width: 560px;} listview {lines: 14;}'
}
confirm() { local v; v=$(pick "$1" no "no|no, go back" "yes|yes") && [ "$v" = yes ]; }
run() { # run a command; if it fails (or the password prompt is cancelled) say why
  local out; out=$("$@" 2>&1) || { note "not changed" "$(printf '%s' "$out" | tail -1)"; return 1; }
}

# ---- users (AccountsService: what the login screen and both desktops use) -------
ACC=(org.freedesktop.Accounts "/org/freedesktop/Accounts/User$(id -u)" org.freedesktop.Accounts.User)
acc_get() { busctl get-property "${ACC[@]}" "$1" 2>/dev/null | sed -E 's/^[a-z]+ //; s/^"(.*)"$/\1/'; }
acc_call() { run busctl call --allow-interactive-authorization=yes "${ACC[@]}" "$@"; }
other_users() { # login:uid of the other people on this laptop
  awk -F: -v me="$USER" '$3>=1000 && $3<60000 && $1!=me && $7 !~ /(nologin|false)$/ {print $1":"$3}' /etc/passwd
}
page_users() {
  local sel=0 k v
  while :; do
    local name auto
    name=$(acc_get RealName); auto=$(acc_get AutomaticLogin)
    clear_rows
    row name 󰀄 "name" "${name:-$USER} ›"
    row pass 󰌾 "password" "passwd ›"
    row pic 󰋩 "picture" "$([ -s "$(acc_get IconFile)" ] && echo set || echo none) ›"
    row auto 󰍁 "automatic login" "$(onoff "$auto")"
    row type 󰒃 "account type" "$([ "$(acc_get AccountType)" = 1 ] && echo administrator || echo standard)"
    row others 󰀉 "other users" "$(other_users | wc -l) ›"
    menu "users  ($USER)" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      name) v=$(ask "your name" "$name") && acc_call SetRealName s "$v" ;;
      pass) setsid -f kitty --class hyprset.tui --title password --hold passwd >/dev/null 2>&1; exit 0 ;;
      pic) v=$(find "$HOME/Pictures" -maxdepth 3 -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' \) 2>/dev/null |
               sort | choose "picture (login screen too)" "") && acc_call SetIconFile s "$v" ;;
      auto) acc_call SetAutomaticLogin b "$([ "$auto" = true ] && echo false || echo true)" ;;
      type) note "account type" "only another administrator can change it" ;;
      others) page_other_users ;;
    esac
  done
}
page_other_users() {
  local sel=0 k u uid login full
  while :; do
    clear_rows
    while IFS=: read -r u uid; do row "$u:$uid" 󰀄 "$u" "remove ›"; done < <(other_users)
    row add 󰐕 "add user" "›"
    menu "other users" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      add) login=$(ask "login name (lowercase, no spaces)") || continue
           full=$(ask "full name" "$login") || continue
           run busctl call --allow-interactive-authorization=yes org.freedesktop.Accounts /org/freedesktop/Accounts \
             org.freedesktop.Accounts CreateUser ssi "$login" "$full" 0 || continue
           setsid -f kitty --class hyprset.tui --title "password for $login" --hold sudo passwd "$login" >/dev/null 2>&1; exit 0 ;;
      *) u=${k%%:*}; uid=${k#*:}
         confirm "remove $u? (their files are kept)" &&
           run busctl call --allow-interactive-authorization=yes org.freedesktop.Accounts /org/freedesktop/Accounts \
             org.freedesktop.Accounts DeleteUser xb "$uid" false ;;
    esac
  done
}

# ---- date & time (timedatectl; the clock format is shared with GNOME) ------------
clock_12h() { grep -qE '^\s*"format": "\{:%I:%M %p\}"' "$H/waybar/UserModules"; }
clock_toggle() { # the bar clock, and GNOME's clock-format so both desktops match
  "$SCRIPTS/ToggleWaybarTime.sh" >/dev/null 2>&1
  gsettings set org.gnome.desktop.interface clock-format "$(clock_12h && echo 12h || echo 24h)"
}
tz_now() { readlink /etc/localtime | sed 's|.*zoneinfo/||'; }
page_datetime() {
  local sel=0 k v
  while :; do
    local ntp; ntp=$(timedatectl show -p NTP --value)
    clear_rows
    row now 󰥔 "date & time" "$(date "+%a %d %b %Y  $(clock_12h && echo '%I:%M %p' || echo '%H:%M')")$([ "$ntp" = yes ] || echo ' ›')"
    row ntp 󰖩 "automatic time" "$(onoff "$ntp")$([ "$ntp" = yes ] && [ "$(timedatectl show -p NTPSynchronized --value)" = yes ] && echo ' · synced')"
    row tz 󰥔 "time zone" "$(tz_now) ›"
    row fmt 󰥔 "clock format" "$(clock_12h && echo "12 h" || echo "24 h")"
    menu "date & time" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      now) if [ "$ntp" = yes ]; then note "date & time" "automatic time is on: turn it off to set the time by hand"
           else v=$(ask "set the time (YYYY-MM-DD HH:MM)" "$(date '+%Y-%m-%d %H:%M')") && run timedatectl set-time "$v"; fi ;;
      ntp) run timedatectl set-ntp "$([ "$ntp" = yes ] && echo false || echo true)" ;;
      tz) v=$(timedatectl list-timezones | choose "time zone" "$(tz_now)") && run timedatectl set-timezone "$v" ;;
      fmt) clock_toggle ;;
    esac
  done
}

# ---- region & language -----------------------------------------------------------
# language: AccountsService (login screen and both desktops, from the next login)
# formats:  LC_* lines in user_env.lua for Hyprland, and GNOME's region key
FORMATS=(LC_TIME LC_NUMERIC LC_MONETARY LC_MEASUREMENT LC_PAPER)
formats_now() { grep -oP '^hl\.env\("LC_TIME", "\K[^"]+(?="\) -- settings: formats$)' "$H/UserConfigs/user_env.lua"; }
set_formats() { # set_formats <locale or "">
  local f="$H/UserConfigs/user_env.lua" c
  sed --follow-symlinks -i '/ -- settings: formats$/d' "$f"
  for c in "${FORMATS[@]}"; do [ -n "$1" ] && printf 'hl.env("%s", "%s") -- settings: formats\n' "$c" "$1" >> "$f"; done
  gsettings set org.gnome.system.locale region "$1"
}
page_region() {
  local sel=0 k v
  while :; do
    local lang fmt sys
    sys=$(sed -n 's/^LANG=//p' /etc/locale.conf | tr -d '"'); lang=$(acc_get Language); fmt=$(formats_now)
    clear_rows
    row lang 󰗊 "language" "${lang:-$sys} ›"
    row fmt 󰔰 "formats" "${fmt:-same as language} ›"
    row sys 󰍹 "login screen language" "$sys ›"
    menu "region & language" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      lang) v=$(localectl list-locales | choose "language (from the next login)" "${lang:-$sys}") &&
            acc_call SetLanguage s "$v" && note "language" "$v from your next login" ;;
      fmt) v=$({ echo "same as language"; localectl list-locales; } | choose "formats: dates, numbers, money, units" "${fmt:-same as language}") || continue
           [ "$v" = "same as language" ] && v=""
           set_formats "$v"; note "formats" "${v:-same as language} from your next login" ;;
      sys) v=$(localectl list-locales | choose "login screen and system language" "$sys") && run localectl set-locale "LANG=$v" ;;
    esac
  done
}

# ---- default apps ----------------------------------------------------------------
# Most go to ~/.config/mimeapps.list, which GNOME uses too. The file manager and the
# archive app go to ~/.config/hyprland-mimeapps.list, read only under Hyprland (it
# wins over the shared list there): Thunar and xarchiver here, Nautilus in GNOME.
MIME_HYPR="$HOME/.config/hyprland-mimeapps.list"
mime_own() { case "$1" in files|archives) return 0 ;; *) return 1 ;; esac; }
mime_group() {
  case "$1" in
    web) echo "x-scheme-handler/https x-scheme-handler/http text/html application/xhtml+xml" ;;
    mail) echo "x-scheme-handler/mailto" ;;
    calendar) echo "text/calendar" ;;
    music) echo "audio/mpeg audio/flac audio/x-vorbis+ogg audio/ogg audio/mp4 audio/x-wav audio/opus" ;;
    video) echo "video/mp4 video/x-matroska video/webm video/quicktime video/x-msvideo video/mpeg" ;;
    photos) echo "image/jpeg image/png image/gif image/webp image/bmp image/tiff" ;;
    files) echo "inode/directory" ;;
    text) echo "text/plain" ;;
    pdf) echo "application/pdf" ;;
    archives) echo "application/zip application/x-tar application/x-7z-compressed application/gzip application/x-compressed-tar application/x-xz-compressed-tar application/x-bzip2-compressed-tar application/vnd.rar application/x-rar application/x-xz application/x-bzip2 application/zstd" ;;
  esac
}
mime_icon() { case "$1" in web) echo 󰖟 ;; mail) echo 󰇮 ;; calendar) echo 󰃭 ;; music) echo 󰝚 ;; video) echo 󰕧 ;;
  photos) echo 󰋩 ;; files) echo 󰉋 ;; text) echo 󰈙 ;; pdf) echo 󰈦 ;; *) echo 󰀼 ;; esac; }
mime_default() { gio mime "$1" 2>/dev/null | sed -n '1s/^Default application for .*: //p'; }
mime_apps() { gio mime "$1" 2>/dev/null | awk '/^Registered applications:/{r=1; next} /^Recommended applications:/{r=0} r && NF {print $1}'; }
app_name() { # desktop file -> its name
  local d
  for d in "$HOME/.local/share/applications" /usr/share/applications /var/lib/flatpak/exports/share/applications; do
    [ -f "$d/$1" ] && { sed -n 's/^Name=//p' "$d/$1" | head -1; return; }
  done
  echo "${1%.desktop}"
}
page_apps() {
  local sel=0 k v g t a cur
  while :; do
    clear_rows
    for g in web mail calendar music video photos files text pdf archives; do
      t=$(mime_group "$g"); cur=$(mime_default "${t%% *}")
      row "$g" "$(mime_icon "$g")" "$g" "$([ -n "$cur" ] && app_name "$cur" || echo none) ›"
    done
    menu "default apps" "$sel" || return; k=$KEY sel=$SEL
    t=$(mime_group "$k"); cur=$(mime_default "${t%% *}")
    local opts=()
    for a in $( { [ -n "$cur" ] && echo "$cur"; mime_apps "${t%% *}"; } | awk '!seen[$0]++'); do opts+=("$a|$(app_name "$a")"); done
    [ ${#opts[@]} -gt 0 ] || { note "default apps" "no installed app opens $k"; continue; }
    v=$(pick "$k$(mime_own "$k" && echo '  (hyprland only)')" "$cur" "${opts[@]}") || continue
    local first=${t%% *} todo=()   # the type the row shows; the rest only where the app opens them
    for t in $(mime_group "$k"); do
      { [ "$t" = "$first" ] || mime_apps "$t" | grep -qxF "$v"; } && todo+=("$t")
    done
    if mime_own "$k"; then EDIT mime-default "$MIME_HYPR" "$v" "${todo[@]}"
    else for t in "${todo[@]}"; do gio mime "$t" "$v" >/dev/null 2>&1; done; fi
  done
}

# ---- printers (CUPS; network printers show up by themselves) ---------------------
printer_default() { lpstat -d 2>/dev/null | sed -n 's/.*destination: //p'; }
page_printers() {
  local sel=0 k v p def
  while :; do
    def=$(printer_default)
    clear_rows
    while read -r p; do
      [ -n "$p" ] && row "p:$p" 󰐪 "$p" "$([ "$p" = "$def" ] && echo "default ")›"
    done < <(timeout 10 lpstat -e 2>/dev/null)
    row add 󰐕 "add by address" "ipp://… ›"
    row cups 󰖟 "cups web page" "localhost:631 ›"
    menu "printers" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      p:*) page_printer "${k#p:}" ;;
      add) v=$(ask "printer address (ipp://host/ipp/print)") || continue
           p=$(ask "name for it" "$(printf '%s' "$v" | sed -E 's|^[a-z]+://||; s|[/:.]+|_|g' | cut -c1-24)") || continue
           run pkexec lpadmin -p "$p" -E -v "$v" -m everywhere && note "printers" "$p added" ;;
      cups) xdg-open http://localhost:631/ >/dev/null 2>&1 & exit 0 ;;
    esac
  done
}
page_printer() {
  local sel=0 k p=$1 jobs perm
  while :; do
    jobs=$(lpstat -o "$p" 2>/dev/null | wc -l)
    perm=$(lpstat -p "$p" >/dev/null 2>&1 && echo yes)
    clear_rows
    row default 󰄬 "default printer" "$([ "$(printer_default)" = "$p" ] && echo yes || echo no)"
    row test 󰐪 "print a test page" "›"
    row jobs 󰐪 "jobs waiting" "$jobs$([ "$jobs" -gt 0 ] && echo ' · cancel all ›')"
    [ -n "$perm" ] && row remove 󰆴 "remove printer" "›"
    menu "printer  $p" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      default) run lpoptions -d "$p" ;;
      test) run lp -d "$p" /usr/share/cups/data/testprint && note "printer" "test page sent to $p" ;;
      jobs) [ "$jobs" -gt 0 ] && confirm "cancel $jobs jobs on $p?" && run cancel -a "$p" ;;
      remove) confirm "remove printer $p?" && run pkexec lpadmin -x "$p" && return ;;
    esac
  done
}

# ---- sharing ---------------------------------------------------------------------
# Files (~/Public over WebDAV) and media (rygel, DLNA) are switched on per network,
# the same setting GNOME uses; GNOME's sharing helper (started with Hyprland, no
# window) starts and stops them as you change networks.
SHARE=org.gnome.settings-daemon.plugins.sharing.service
share_key() { echo "$SHARE:/org/gnome/settings-daemon/plugins/sharing/$1/"; }
net_uuid() { nmcli -t -f UUID,TYPE con show --active 2>/dev/null | awk -F: '$2!="loopback" && $2!="bridge" {print $1; exit}'; }
share_on() { # share_on <service> [network uuid]
  local u=${2:-$(net_uuid)}; [ -n "$u" ] && gsettings get "$(share_key "$1")" enabled-connections | grep -qF "'$u'"; }
share_toggle() {
  local u new; u=$(net_uuid)
  [ -n "$u" ] || { note "sharing" "connect to a network first"; return 1; }
  new=$(/usr/bin/python3 -I -c 'import sys, ast
v = sys.argv[1]; v = v[4:] if v.startswith("@as ") else v
l = ast.literal_eval(v); u = sys.argv[2]
print([x for x in l if x != u] if u in l else l + [u])' "$(gsettings get "$(share_key "$1")" enabled-connections)" "$u") &&
  gsettings set "$(share_key "$1")" enabled-connections "$new"
  busctl --user status org.gnome.SettingsDaemon.Sharing >/dev/null 2>&1 || setsid -f /usr/libexec/gsd-sharing >/dev/null 2>&1 </dev/null
}
ip_now() { ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1; }
page_sharing() {
  local sel=0 k
  while :; do
    local net; net=$(nmcli -t -f NAME,TYPE con show --active 2>/dev/null | awk -F: '$2!="loopback" && $2!="bridge" {print $1; exit}')
    clear_rows
    row files 󰉋 "file sharing (~/Public)" "$(share_on gnome-user-share-webdav && echo "on · ${net}" || echo off)"
    row media 󰝚 "media sharing (dlna)" "$(share_on rygel && echo "on · ${net}" || echo off)"
    row ssh 󰣀 "remote login (ssh)" "$(systemctl is-active --quiet sshd && echo "on · ssh $USER@$(ip_now)" || echo off)"
    row vnc 󰹑 "share screen (vnc)" "$(pgrep -x wayvnc >/dev/null && echo "on · 127.0.0.1:5900" || echo off)"
    menu "sharing" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      files) share_toggle gnome-user-share-webdav ;;
      media) share_toggle rygel ;;
      ssh) if systemctl is-active --quiet sshd; then run systemctl disable --now sshd.service
           else run systemctl enable --now sshd.service; fi ;;
      vnc) # only this laptop can connect: from another computer, ssh -L 5900:localhost:5900 first
           if pgrep -x wayvnc >/dev/null; then pkill -x wayvnc
           elif command -v wayvnc >/dev/null; then setsid -f wayvnc 127.0.0.1 5900 >/dev/null 2>&1
                note "share screen" "vnc on 127.0.0.1:5900 (from another computer: ssh -L 5900:localhost:5900 $USER@$(ip_now))"
           else note "wayvnc is not installed" "sudo dnf install wayvnc"; fi; sleep 0.3 ;;
    esac
  done
}

# ---- privacy ---------------------------------------------------------------------
RECENT="$HOME/.local/share/recently-used.xbel"
page_privacy() {
  local sel=0 k n
  while :; do
    clear_rows
    row recent 󰋚 "remember recent files" "$(onoff "$(gsettings get org.gnome.desktop.privacy remember-recent-files)")"
    row clear 󰆴 "clear recent files" "$(grep -c '<bookmark ' "$RECENT" 2>/dev/null || echo 0) ›"
    row trash 󰩺 "empty trash" "$(gio list trash:/// 2>/dev/null | wc -l) items ›"
    menu "privacy" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      recent) gsettings set org.gnome.desktop.privacy remember-recent-files "$(flip "$(gsettings get org.gnome.desktop.privacy remember-recent-files)")" ;;
      clear) confirm "forget the list of recent files?" &&
             printf '<?xml version="1.0" encoding="UTF-8"?>\n<xbel version="1.0"/>\n' > "$RECENT" ;;
      trash) n=$(gio list trash:/// 2>/dev/null | wc -l)
             [ "$n" -gt 0 ] && confirm "delete the $n items in the trash for good?" && run gio trash --empty ;;
    esac
  done
}

# ---- main --------------------------------------------------------------------
main() {
  local sel=0 k
  while :; do
    local ssid bt sink
    ssid=$(wifi_now)
    clear_rows
    row wifi 󰖩 "wi-fi" "$([ "$(nmcli radio wifi)" = enabled ] && echo "${ssid:-not connected}" || echo off)"
    row bluetooth 󰂯 "bluetooth" "$(bt_on && echo "on · $(bluetoothctl devices Connected 2>/dev/null | wc -l) connected" || echo off)"
    row sound 󰕾 "sound" "$(vol @DEFAULT_AUDIO_SINK@)"
    row display 󰍹 "display" "$(mon_json | jq -r '"\(.width)x\(.height) · \(.refreshRate|round) Hz"') · $(brightnessctl -m | cut -d, -f4)"
    row power 󰁹 "power & idle" "stay awake $(stay_awake && echo on || echo off) · $(busctl get-property "${PP[@]}" ActiveProfile | cut -d'"' -f2)"
    row nightlight 󰖔 "night light" "$("$SCRIPTS/Hyprsunset.sh" status | grep -q '"class":"on"' && echo on || echo off)"
    row touchpad 󰟸 "touchpad & mouse" "tap $(onoff "$(opt input:touchpad:tap-to-click)")"
    row keyboard 󰌌 "keyboard" "$(opt input:kb_layout | sed 's/,/, /g')"
    row windows 󰕰 "windows & workspaces" "$(opt general:layout)"
    row appearance 󰏘 "appearance" "$([ "$(gsettings get org.gnome.desktop.interface color-scheme)" = "'prefer-dark'" ] && echo dark || echo light)"
    row accessibility 󰀿 "accessibility" "text $(awk -v t="$(gsettings get org.gnome.desktop.interface text-scaling-factor)" 'BEGIN{printf "%d%%", t*100}')"
    row notifications 󰂚 "notifications" "do not disturb $([ "$(swaync-client -D 2>/dev/null)" = true ] && echo on || echo off)"
    row sharing 󰒗 "sharing" "$(n=0 u=$(net_uuid); share_on gnome-user-share-webdav "$u" && n=$((n+1)); share_on rygel "$u" && n=$((n+1)); systemctl is-active --quiet sshd && n=$((n+1)); pgrep -x wayvnc >/dev/null && n=$((n+1)); [ $n = 0 ] && echo off || echo "$n on")"
    row apps 󰀻 "default apps" "web: $(app_name "$(mime_default x-scheme-handler/https)")"
    row printers 󰐪 "printers" "›"
    row privacy 󰒃 "privacy" "recent files $(onoff "$(gsettings get org.gnome.desktop.privacy remember-recent-files)")"
    row users 󰀉 "users" "$(acc_get RealName)"
    row datetime 󰥔 "date & time" "$(tz_now)"
    row region 󰗊 "region & language" "$(acc_get Language)"
    row system 󰓅 "system" "$(hostname) ›"
    row about 󰋼 "about" "fastfetch ›"
    menu "settings" "$sel" || return; k=$KEY sel=$SEL
    case "$k" in
      about) about; exit 0 ;;
      *) "page_$k" ;;
    esac
  done
}

# The settings key or gear again closes the menu, like the other rofi menus.
if [ -z "${SETTINGS_DRY:-}" ] && pgrep -x rofi >/dev/null; then pkill -x rofi; exit 0; fi
# The notification panel holds the keyboard while it is open: close it first, so the
# menu gets the keys at once (from the panel's gear and "›" buttons too).
timeout 1 swaync-client -cp >/dev/null 2>&1
# rofi on the screen that has focus, whichever app (or none) is focused there
MON=$(hyprctl -j monitors 2>/dev/null | jq -r '.[] | select(.focused) | .name' | head -1)
MON=${MON:--5}
case "${1:-}" in
  "") main ;;
  wifi|bluetooth|sound|display|power|nightlight|touchpad|keyboard|windows|appearance|accessibility|notifications|sharing|apps|printers|privacy|users|datetime|region|system) "page_$1" ;;
  about) about ;;
  *) sed -n '2,7p' "$0" >&2; exit 1 ;;
esac
