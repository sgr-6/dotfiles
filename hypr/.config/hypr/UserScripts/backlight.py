#!/usr/bin/python3 -I
"""Smooth screen-brightness fades while idle (hypridle.conf and Screensaver.sh call this).

  backlight.py screensaver          the screensaver opened: dim to the "dim" setting (2.5 s)
  backlight.py idle                 the screen turns off soon: keep fading, to 10% (25 s)
  backlight.py off [SECONDS]        fade to black just before the screen turns off (1.2 s);
                                    exits 143 when a restore stops it, so `off && dpms off`
                                    never turns the screen off after you came back
  backlight.py restore [SECONDS]    back to your own brightness (0.4 s)
  backlight.py dim PERCENT SECONDS  fade to PERCENT of your own brightness (tests)
  backlight.py status               current, saved and maximum brightness (tests)

Your brightness is saved once, at the first fade, so a later fade never saves a dimmed
value and restore always puts back the real one. If you change the brightness yourself in
between, that new value counts instead. Only one fade runs at a time: a new one stops the
one before. The steps keep a constant ratio, not a constant size, which the eye sees as
an even fade. The "dim" setting is in UserConfigs/user_screensaver.conf (Settings > power
& idle): light (70%), half (50%), low (30%) or off. Off leaves only the fade at screen-off.
brightnessctl never goes below 1, so the backlight itself is never switched off here.
"""
import os
import signal
import subprocess
import sys
import time

RUN = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "hyprset-screensaver")
SAVED, PID = RUN + "/backlight.saved", RUN + "/backlight.pid"
CONF = os.path.expanduser("~/.config/hypr/UserConfigs/user_screensaver.conf")
LEVELS = {"light": 70, "half": 50, "low": 30}
RATE = 40          # steps a second
LAST = [None]      # the last value set, kept in SAVED so a manual change can be told apart


def setting(name, default=""):
    try:
        for line in open(CONF):
            if line.startswith(name + "="):
                return line.split("=", 1)[1].split()[0] if line.split("=", 1)[1].split() else default
    except OSError:
        pass
    return default


class Backlight:
    def __init__(self):
        out = subprocess.run(["brightnessctl", "-m"], capture_output=True, text=True, timeout=3).stdout
        name, cls = out.split("\n")[0].split(",")[:2]   # the device brightnessctl (and the keys) use
        self.name, self.path = name, f"/sys/class/{cls}/{name}"
        self.max = int(open(self.path + "/max_brightness").read())

    def now(self):
        return int(open(self.path + "/brightness").read())

    def set(self, value):
        subprocess.run(["brightnessctl", "-q", "-d", self.name, "set", str(value)], timeout=3)
        LAST[0] = value

    def fade(self, end, seconds):
        start, end = max(1, self.now()), max(1, int(end))
        if seconds <= 0 or start == end:
            self.set(end)
            return
        t0, last = time.monotonic(), None
        while True:
            x = min(1.0, (time.monotonic() - t0) / seconds)
            e = x * x * (3 - 2 * x)                       # eases in and out
            value = round(start * (end / start) ** e)     # constant ratio per step
            if value != last:
                self.set(value)
                last = value
            if x >= 1:
                return
            time.sleep(1 / RATE)


def saved():
    """(your brightness, the last value a fade set) or None"""
    try:
        own, last = open(SAVED).read().split()
        return int(own), int(last)
    except (OSError, ValueError):
        return None


def remember(own):
    with open(SAVED, "w") as f:
        f.write(f"{own} {LAST[0] if LAST[0] is not None else own}\n")


def own_level(bl):
    """your brightness: the saved one, unless you changed it since the last fade"""
    s, cur = saved(), bl.now()
    if s and abs(cur - s[1]) <= max(2, bl.max // 100):
        return s[0]
    LAST[0] = cur
    remember(cur)
    return cur


def claim():
    """stop the fade that is running, and become the one"""
    os.makedirs(RUN, exist_ok=True)
    try:
        old = int(open(PID).read())
        if old != os.getpid() and "backlight.py" in open(f"/proc/{old}/cmdline").read():
            os.kill(old, signal.SIGTERM)
            for _ in range(50):
                if not os.path.exists(f"/proc/{old}"):
                    break
                time.sleep(0.01)
    except (OSError, ValueError):
        pass
    with open(PID, "w") as f:
        f.write(str(os.getpid()))


def release():
    try:
        if int(open(PID).read()) == os.getpid():
            os.remove(PID)
    except (OSError, ValueError):
        pass


def dim(bl, percent, seconds, floor):
    own = own_level(bl)
    target = max(round(bl.max * floor / 100), round(own * percent / 100))
    if target < bl.now():   # a dim never brightens
        bl.fade(target, seconds)
    remember(own)


def restore(bl, seconds):
    s = saved()
    if not s:
        return
    if abs(bl.now() - s[1]) <= max(2, bl.max // 100):   # still where the fade left it
        bl.fade(s[0], seconds)
    os.remove(SAVED)


def main(argv):
    cmd = argv[0] if argv else ""
    num = lambda i, d: float(argv[i]) if len(argv) > i else d
    if cmd not in ("screensaver", "idle", "off", "restore", "dim", "status"):
        sys.exit(__doc__)
    bl = Backlight()
    if cmd == "status":
        s = saved()
        print(f"device {bl.name}  now {bl.now()}  max {bl.max}  saved {s[0] if s else '-'}  last {s[1] if s else '-'}")
        return
    level = setting("dim", "half")
    if cmd in ("screensaver", "idle") and level not in LEVELS:
        return   # dimming is off
    claim()
    stopped = []

    def on_term(*_):
        stopped.append(1)
        raise SystemExit(143)
    signal.signal(signal.SIGTERM, on_term)
    try:
        if cmd == "screensaver":
            dim(bl, LEVELS[level], 2.5, 5)
        elif cmd == "idle":
            dim(bl, 10, 25, 1)
        elif cmd == "dim":
            dim(bl, num(1, 50), num(2, 1.5), 1)
        elif cmd == "off":
            own = own_level(bl)
            bl.fade(1, num(1, 1.2))
            remember(own)
        elif cmd == "restore":
            restore(bl, num(1, 0.4))
    finally:
        if stopped and saved():   # stopped half way: note where it left the screen
            remember(saved()[0])
        release()


if __name__ == "__main__":
    main(sys.argv[1:])
