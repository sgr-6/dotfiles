#!/usr/bin/env bash
# export-dconf.sh - save the GNOME settings to gnome/dconf.ini, without private or volatile data.
#
#   gnome/export-dconf.sh          write gnome/dconf.ini
#   gnome/export-dconf.sh --diff   show what would change, write nothing
#
# This repo is public, so the dump drops: location (night-light coordinates, weather/clock
# places), last-used folders and files (file chooser, editors), window sizes/positions and
# other per-session state. Load it back with: dconf load / < gnome/dconf.ini
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
OUT=dconf.ini
NEW=$(mktemp); trap 'rm -f "$NEW"' EXIT

dconf dump / | /usr/bin/python3 -I -c '
import re, sys
DROP_SECTIONS = [r"^org/gnome/portal/filechooser(/|$)", r"^org/gnome/(Weather|clocks|maps)(/|$)",
                 r"^org/erikreider/swaync$", r"^org/gnome/evolution-data-server$"]
DROP_KEYS = [r"coordinates", r"^location$", r"^locations$", r"^world-clocks$", r"^last-(folder|save|open)",
             r"^recent", r"^window-(size|state|position|maximized|height|width)$", r"^is-maximized$",
             r"^last-panel$", r"^prefs-open-count$", r"^numlock-state$", r"^dnd-state$"]
sec, buf, out = None, [], []
def flush():
    body = [l for l in buf if l.strip()]
    if sec is not None and body:
        out.append(f"[{sec}]\n" + "".join(body) + "\n")
for line in sys.stdin:
    m = re.match(r"^\[(.*)\]\s*$", line)
    if m:
        flush(); sec, buf = m.group(1), []
        if any(re.search(p, sec) for p in DROP_SECTIONS): sec = None
        continue
    key = line.split("=", 1)[0].strip()
    if sec is not None and not any(re.search(p, key) for p in DROP_KEYS):
        buf.append(line)
flush()
sys.stdout.write("".join(out))
' >"$NEW"

if grep -nE "/home/|/run/media/|coordinates" "$NEW" | grep -vE "/home/[^/]+/\.(config|local)/" ; then
  echo "WARNING: paths or coordinates above are still in the export; check before committing." >&2
fi
if [[ ${1:-} == --diff ]]; then diff -u "$OUT" "$NEW" || true; exit 0; fi
cp "$NEW" "$OUT"
echo "Wrote $(pwd)/$OUT ($(grep -c '^\[' "$OUT") sections)"
