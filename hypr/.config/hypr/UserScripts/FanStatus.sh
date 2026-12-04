#!/usr/bin/bash
# FanStatus.sh - Waybar custom/fan: fan RPM and fan-guard mode (Acer ALG,
# clevo_fan module + fan-guard service, ~/Projects/clevo-fan).
# Reads sysfs only; never touches the NVIDIA GPU.
#   FanStatus.sh          one JSON line for Waybar
#   FanStatus.sh --notify show the full status as a notification
MODE_FILE=/sys/bus/platform/devices/CLV0001:00/fan_mode

if [ "${1:-}" = --notify ]; then
	notify-send -a "Fan" "Fans" "$(fan-guard --status 2>&1)

fan-guard service: $(systemctl is-active fan-guard)"
	exit 0
fi

hw=""
for h in /sys/class/hwmon/hwmon*; do
	[ "$(cat "$h/name" 2>/dev/null)" = clevo_fan ] && hw=$h
done
if [ -z "$hw" ]; then
	printf '{"text":"󰈐 ?","tooltip":"clevo_fan module not loaded","class":"off"}\n'
	exit 0
fi

mode=$(cat "$MODE_FILE" 2>/dev/null || echo "?")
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

if [ "$mode" = max ]; then
	text="󰈐 MAX" class=max
else
	text="󰈐 $(( (r1 + 50) / 100 / 10 )).$(( (r1 + 50) / 100 % 10 ))k" class=auto
fi
cls="\"$class\""
[ "$svc" = active ] || cls="$cls,\"guard-off\""

tip="CPU ${pkg}°C · EC ${ec}°C\\nFan 1: ${r1} RPM ($(( d1 * 100 / 255 ))%)\\nFan 2: ${r2} RPM ($(( d2 * 100 / 255 ))%)\\nMode: ${mode} · fan-guard: ${svc}\\nClick for details"
printf '{"text":"%s","tooltip":"%s","class":[%s]}\n' "$text" "$tip" "$cls"
