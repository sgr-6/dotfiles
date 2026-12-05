#!/usr/bin/bash
# FanStatus.sh - Waybar custom/fan: fan RPM and fan-guard mode (Acer ALG,
# clevo_fan module + fan-guard service, ~/Projects/clevo-fan).
# Reads sysfs only; never touches the NVIDIA GPU.
#   FanStatus.sh         one JSON line for Waybar
#   FanStatus.sh --menu  rofi menu: details + choose auto / full / quiet
MODE_FILE=/sys/bus/platform/devices/CLV0001:00/fan_mode
SIGNAL=11   # "signal" of custom/fan in Waybar's UserModules

read_all() {
	hw=""
	for h in /sys/class/hwmon/hwmon*; do
		[ "$(cat "$h/name" 2>/dev/null)" = clevo_fan ] && hw=$h
	done
	fans=$(cat "$MODE_FILE" 2>/dev/null || echo "?")
	r1=$(cat "$hw/fan1_input" 2>/dev/null || echo 0)
	r2=$(cat "$hw/fan2_input" 2>/dev/null || echo 0)
	d1=$(cat "$hw/pwm1" 2>/dev/null || echo 0)
	d2=$(cat "$hw/pwm2" 2>/dev/null || echo 0)
	pkg="?" ec="?"
	for z in /sys/class/thermal/thermal_zone*; do
		case "$(cat "$z/type" 2>/dev/null)" in
			x86_pkg_temp) pkg=$(( $(cat "$z/temp") / 1000 )) ;;
			acpitz) ec=$(( $(cat "$z/temp") / 1000 )) ;;
		esac
	done
	svc=$(systemctl is-active fan-guard 2>/dev/null)
	pol=$(fan-guard --mode 2>/dev/null || echo auto)
	high=80 crit=90
	eval "$(grep -E '^(HIGH|CRIT)=[0-9]+' /etc/fan-guard.conf 2>/dev/null | sed 's/[[:space:]]*#.*//; s/^HIGH/high/; s/^CRIT/crit/')"
}

menu() {
	local theme="$HOME/.config/hypr/rofi/raw-menu.rasi"
	rofi -dmenu -i -no-custom -hover-select -me-select-entry '' -me-accept-entry MousePrimary \
		-theme "$theme" \
		-theme-str 'window {width: 380px;} mainbox {children: [inputbar, message, listview];} message {padding: 0px 6px 4px 6px;} textbox {text-color: #b0b0b0;}' \
		"$@"
}

if [ "${1:-}" = --menu ]; then
	# Clicking again closes the menu.
	if pgrep -x rofi >/dev/null; then pkill -x rofi; exit 0; fi
	read_all
	mark() { [ "$pol" = "$1" ] && echo "●" || echo "○"; }
	info="cpu ${pkg}°c · ec ${ec}°c
fan 1  ${r1} rpm ($(( d1 * 100 / 255 ))%)
fan 2  ${r2} rpm ($(( d2 * 100 / 255 ))%)
fans: ${fans} · fan-guard: ${svc}"
	choice=$(printf '%s\n' \
		"$(mark auto)  auto · full speed at ${high}°c" \
		"$(mark full)  full · full speed always" \
		"$(mark quiet)  quiet · full speed at ${crit}°c" |
		menu -p "fans" -mesg "$info")
	case "$choice" in
		*auto*) new=auto ;;
		*full*) new=full ;;
		*quiet*) new=quiet ;;
		*) exit 0 ;;
	esac
	if ! err=$(fan-guard --set "$new" 2>&1); then
		rofi -theme "$HOME/.config/hypr/rofi/raw-menu.rasi" -e "fan mode not changed: ${err#fan-guard: }"
		exit 1
	fi
	sleep 2.5   # fan-guard samples every 2 s
	pkill -RTMIN+$SIGNAL waybar
	exit 0
fi

read_all
if [ -z "$hw" ]; then
	printf '{"text":"󰈐 ?","tooltip":"clevo_fan module not loaded","class":"off"}\n'
	exit 0
fi

if [ "$fans" = max ]; then
	text="󰈐 MAX" class=max
else
	text="󰈐 $(( (r1 + 50) / 100 / 10 )).$(( (r1 + 50) / 100 % 10 ))k" class=auto
fi
cls="\"$class\",\"mode-$pol\""
[ "$svc" = active ] || cls="$cls,\"guard-off\""

tip="CPU ${pkg}°C · EC ${ec}°C\\nFan 1: ${r1} RPM ($(( d1 * 100 / 255 ))%)\\nFan 2: ${r2} RPM ($(( d2 * 100 / 255 ))%)\\nMode: ${pol} · fans now: ${fans} · fan-guard: ${svc}\\nClick: details and mode"
printf '{"text":"%s","tooltip":"%s","class":[%s]}\n' "$text" "$tip" "$cls"
