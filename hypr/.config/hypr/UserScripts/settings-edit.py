#!/usr/bin/python3 -I
"""Read and change the real config files for the raw settings menu (Settings.sh).

The settings menu never keeps its own copy of a value: it reads and writes the
config files Hyprland, hypridle and the monitor setup already use, so a value
set by hand, from the bar or from this menu is always the same value.

  settings-edit.py lua-get FILE PATH            print the value at PATH (exit 1 if unset)
  settings-edit.py lua-set FILE PATH VALUE      set it (VALUE is a Lua literal: true, 0.5, "us")
  settings-edit.py idle-get                     print the idle timers (seconds, 0 = never) as JSON
  settings-edit.py idle-set NAME SECONDS        set one: screensaver, lock, screen-off, suspend
  settings-edit.py mime-default FILE APP TYPE…  default app for those types in FILE (hyprland-mimeapps.list)

PATH is the table path below a top-level call: config.input.touchpad.tap_to_click
for `hl.config({ input = { touchpad = { tap_to_click = ... } } })`, monitor.mode for
`hl.monitor({ mode = ... })`. A missing key is added to the first matching call.
Every Lua file is checked with `luac -p` after the change and restored on error.
Files are rewritten in place, so the stow links into ~/dotfiles stay links.
"""
import json
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
HYPRIDLE = os.environ.get("SETTINGS_HYPRIDLE", HOME + "/.config/hypr/hypridle.conf")  # env: tests only

ROOT = re.compile(r"^\s*hl\.(\w+)\(\{\s*(--.*)?$")
ROOT_END = re.compile(r"^\s*\}\)\s*(--.*)?$")
OPEN = re.compile(r"^(\s*)(\w+)\s*=\s*\{\s*(--.*)?$")
CLOSE = re.compile(r"^\s*\}\s*,?\s*(--.*)?$")
LEAF = re.compile(r"^(\s*)(\w+)(\s*=\s*)(.*?)(\s*,)?(\s*--.*)?$")


def scan(lines):
    """Yield (kind, path, index) for each line: kind is leaf, open or close."""
    stack = []
    for i, line in enumerate(lines):
        if line.strip().startswith("--") or not line.strip():
            continue
        m = ROOT.match(line)
        if m:
            stack = [m.group(1)]
            yield "open", tuple(stack), i
            continue
        if not stack:
            continue
        if ROOT_END.match(line):
            yield "close", tuple(stack), i
            stack = []
            continue
        m = OPEN.match(line)
        if m:
            stack.append(m.group(2))
            yield "open", tuple(stack), i
            continue
        if CLOSE.match(line):
            yield "close", tuple(stack), i
            stack.pop()
            continue
        m = LEAF.match(line)
        if m:
            yield "leaf", tuple(stack) + (m.group(2),), i


def lua_get(path, key):
    lines = open(path).read().split("\n")
    want = tuple(key.split("."))
    for kind, p, i in scan(lines):
        if kind == "leaf" and p == want:
            return LEAF.match(lines[i]).group(4)
    return None


def write_checked(path, old, new):
    with open(path, "w") as f:  # in place: keeps a symlink a symlink
        f.write(new)
    if path.endswith(".lua"):
        r = subprocess.run(["luac", "-p", path], capture_output=True, text=True)
        if r.returncode != 0:
            with open(path, "w") as f:
                f.write(old)
            sys.exit(f"settings-edit: {path} would not parse, left unchanged: {r.stderr.strip()}")


def apply_live(key, value):
    """Give running Hyprland the new value at once (hyprctl eval takes a few ms).
    The saved file stays the truth: LuaConfigWatch.sh reloads it right after,
    with the same value. Only for hl.config(...) paths; monitors wait for that reload."""
    want = key.split(".")
    if want[0] != "config" or not os.environ.get("HYPRLAND_INSTANCE_SIGNATURE"):
        return
    table = value
    for name in reversed(want[1:]):
        table = "{ " + name + " = " + table + " }"
    subprocess.run(["hyprctl", "eval", "hl.config(" + table + ")"], capture_output=True, timeout=5)


def lua_set(path, key, value):
    write = lua_write(path, key, value)
    apply_live(key, value)
    return write


def lua_write(path, key, value):
    old = open(path).read()
    lines = old.split("\n")
    want = tuple(key.split("."))
    events = list(scan(lines))
    for kind, p, i in events:
        if kind == "leaf" and p == want:
            m = LEAF.match(lines[i])
            lines[i] = m.group(1) + m.group(2) + m.group(3) + value + (m.group(5) or ",") + (m.group(6) or "")
            return write_checked(path, old, "\n".join(lines))
    # Not set yet: add it inside the deepest table on its path that exists.
    for depth in range(len(want) - 1, 0, -1):
        parent = want[:depth]
        closes = [i for kind, p, i in events if kind == "close" and p == parent]
        opens = [i for kind, p, i in events if kind == "open" and p == parent]
        if not closes:
            continue
        at = closes[0]
        indent = re.match(r"^(\s*)", lines[opens[0]]).group(1) + "  "
        rest = want[depth:]
        new = []
        for n, name in enumerate(rest[:-1]):
            new.append(indent + "  " * n + name + " = {")
        new.append(indent + "  " * (len(rest) - 1) + rest[-1] + " = " + value + ",")
        for n in range(len(rest) - 2, -1, -1):
            new.append(indent + "  " * n + "},")
        lines[at:at] = new
        return write_checked(path, old, "\n".join(lines))
    sys.exit(f"settings-edit: no hl.{want[0]}({{...}}) in {path}")


# --- hypridle -----------------------------------------------------------------
# The timers live in one marked part of hypridle.conf. The values are read back
# from that part itself, so editing hypridle.conf by hand works too.
BEGIN = "# >>> settings menu: UserScripts/Settings.sh rewrites this part (power & idle page)"
END = "# <<< settings menu"
NAMES = ("screensaver", "lock", "screen-off", "suspend")
SS = "$HOME/.config/hypr/UserScripts/Screensaver.sh"
BL = "$HOME/.config/hypr/UserScripts/backlight.py"   # smooth fades (dim setting: user_screensaver.conf)
DPMS_ON = ("hyprctl dispatch hl.dsp.dpms '{ action = \"on\" }'; " + BL + " restore 0.6 & "
           "$HOME/.config/hypr/scripts/WallpaperDaemon.sh")


def idle_get():
    text = open(HYPRIDLE).read()
    part = text[text.index(BEGIN):text.index(END)]
    timers = dict.fromkeys(NAMES, 0)
    for name, body in re.findall(r"listener \{ # settings: ([\w-]+)\n(.*?)\n\}", part, re.S):
        m = re.search(r"^\s*timeout\s*=\s*(\d+)", body, re.M)
        if name in timers and m:
            timers[name] = int(m.group(1))
    return timers


def listener(name, timeout, *body):
    return "\n".join([f"listener {{ # settings: {name}", f"    timeout = {timeout}", *("    " + b for b in body), "}"])


def idle_render(t):
    out = [BEGIN, "# seconds; a timer that is not here is off (\"never\"). Stay awake (bar eye) pauses all of them."]
    if t["screensaver"]:
        # resume, not stop: opening the window counts as activity in Hyprland, and that
        # first resume must not close it (Screensaver.sh has its own input watcher)
        out.append(listener("screensaver", t["screensaver"], f"on-timeout = {SS} start", f"on-resume = {SS} resume"))
    elif t["lock"] > 60:
        # no screensaver: one quiet line a minute before the lock instead
        out.append(listener("lock-notice", t["lock"] - 60, "on-timeout = notify-send -u low -a idle 'idle' 'locking in 1 min'"))
    if t["lock"]:
        # --keep-dim: the screen stays dimmed on the lock screen; resume (or unlocking) brings it back
        out.append(listener("lock", t["lock"], f"on-timeout = {SS} stop --keep-dim; loginctl lock-session",
                            f"on-resume = {SS} resume"))
    if t["screen-off"] > 45:   # the last 30 s before the screen goes off: a slow fade to 10%
        out.append(listener("dim", t["screen-off"] - 30, f"on-timeout = {BL} idle", f"on-resume = {BL} restore"))
    if t["screen-off"]:   # a quick fade to black, then off; `&&`: not if you came back during the fade
        out.append(listener("screen-off", t["screen-off"], f"on-timeout = {BL} off && hyprctl dispatch hl.dsp.dpms '{{ action = \"off\" }}'", f"on-resume = {DPMS_ON}"))
    if t["suspend"]:
        out.append(listener("suspend", t["suspend"], "on-timeout = systemctl suspend"))
    out.append(END)
    return "\n".join(out)


def idle_set(name, seconds):
    if name not in NAMES:
        sys.exit(f"settings-edit: unknown timer {name}; one of {', '.join(NAMES)}")
    t = idle_get()
    t[name] = int(seconds)
    old = open(HYPRIDLE).read()
    a, b = old.index(BEGIN), old.index(END) + len(END)
    write_checked(HYPRIDLE, old, old[:a] + idle_render(t) + old[b:])


# --- per-desktop default apps -------------------------------------------------
def mime_default(path, app, types):
    """Set app as the default for each MIME type in path's [Default Applications]
    (e.g. ~/.config/hyprland-mimeapps.list, which only Hyprland reads). Other lines,
    sections and comments stay as they are; written in place, so a stow link stays."""
    lines = open(path).read().split("\n") if os.path.exists(path) else []
    try:
        start = lines.index("[Default Applications]")
    except ValueError:
        lines = (lines + [""] if lines and lines[-1] else lines) + ["[Default Applications]"]
        start = len(lines) - 1
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("[")), len(lines))
    while end > start + 1 and not lines[end - 1].strip():
        end -= 1
    body = lines[start + 1:end]
    for t in types:
        new = f"{t}={app}"
        hit = [i for i, l in enumerate(body) if l.split("=", 1)[0].strip() == t]
        if hit:
            body[hit[0]] = new
        else:
            body.append(new)
    lines[start + 1:end] = body
    text = "\n".join(lines).rstrip("\n") + "\n"
    with open(path, "w") as f:
        f.write(text)


def main(argv):
    if len(argv) >= 3 and argv[0] == "lua-get":
        v = lua_get(argv[1], argv[2])
        if v is None:
            sys.exit(1)
        print(v)
    elif len(argv) == 4 and argv[0] == "lua-set":
        lua_set(argv[1], argv[2], argv[3])
    elif len(argv) >= 4 and argv[0] == "mime-default":
        mime_default(argv[1], argv[2], argv[3:])
    elif argv == ["idle-get"]:
        print(json.dumps(idle_get()))
    elif len(argv) == 3 and argv[0] == "idle-set":
        idle_set(argv[1], argv[2])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
