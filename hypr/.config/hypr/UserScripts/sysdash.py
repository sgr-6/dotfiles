#!/usr/bin/python3 -I
"""Live device console for the Hyprland screensaver (UserScripts/Screensaver.sh runs it).

  sysdash.py dashboard|session|cipher|tree|log|rotate
                                            full screen; any key or mouse movement closes it
  sysdash.py exit ACTION SECONDS RESULT     a countdown before lock or log out (the dashboard) and
                                            restart or power off (the shutdown log of this machine's
                                            real units); writes "go" or "cancel" (Esc) to RESULT
  sysdash.py snapshot VIEW COLSxROWS        print one frame as plain text (tests); VIEW may also
                                            be "exit", "intro" or "shutdown" (SYSDASH_ACTION, SYSDASH_AT)
  sysdash.py theme                          print the theme's background and foreground (for kitty)
  sysdash.py theme roles                    print every colour role (tests)
  sysdash.py theme btop FILE                write a btop theme in the same colours
  sysdash.py selftest                       check the cipher and key exchange against their RFCs

Everything on it is live and read from this machine: per-core load and clocks, every
hwmon sensor, fans, the battery, interrupts per device, a hex dump of the kernel counters
it reads (changed bytes lit), processes as they start and exit, open TCP connections with
their programs, and the system journal. A value that changes flickers through random
characters for a moment before it settles; the opening lines are the devices it found.

Colours come from the wallust palette (hypr/wallust/wallust-hyprland.conf), which the
wallpaper and theme scripts regenerate: the accent is the palette's most vivid colour in
the background's hue (purple on a purple wallpaper), the rest is mixed from it. The file
is read at start and checked every 2 s, so a new wallpaper recolours it while it runs.

Read-only: everything comes from /proc, /sys and journalctl. The NVIDIA GPU is shown
only from its PCI power state, which does not wake it. No key does anything but close.
"""
import collections
import colorsys
import curses
import glob
import hashlib
import ipaddress
import json
import math
import os
import pwd
import random
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import textwrap
import threading
import time

HZ = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")
NOISE = {"hypridle", "audit"}   # hypridle: "[LOG] Executing true" every 30 s; audit: BPF and SELinux records
EXEC = {"lock": "loginctl lock-session", "logout": "Logout.sh", "reboot": "systemctl reboot",
        "poweroff": "systemctl poweroff"}
BAD = re.compile(r"\b(error|fail(ed|ure)?|denied|segfault|panic|critical|warn(ing)?|timed? ?out)\b", re.I)
THEME_FILE = os.path.expanduser("~/.config/hypr/wallust/wallust-hyprland.conf")
TCP_STATES = {"01": "ESTAB", "02": "SYN-SENT", "03": "SYN-RECV", "04": "FIN-WAIT1", "05": "FIN-WAIT2",
              "06": "TIME-WAIT", "07": "CLOSE", "08": "CLOSE-WAIT", "09": "LAST-ACK", "0B": "CLOSING"}
GLITCH = "0123456789abcdef#$%&*@!?/<>=+"
ROTATE_SECONDS = 20
HEX_SECONDS = 12          # each kernel file stays in the hex dump this long
INTRO_SECONDS = 1.4       # the typed command and the device lines
TYPE_SECONDS = 0.35
GLITCH_SECONDS = 0.12
FRAME_SECONDS = 0.1       # the cipher view animates at 10 frames a second
ROTATION = ("dashboard", "session", "tree", "log")
SESSION_FONT, DEFAULT_FONT = 16, 11   # kitty font sizes (Screensaver.sh starts kitty with them)
CHILDREN = []   # journalctl, stopped on the way out


def read(path, default=""):
    try:
        with open(path) as f:
            return f.read().strip()
    except (OSError, TypeError):
        return default


def num(path, default=0):
    try:
        return int(read(path) or default)
    except ValueError:
        return default


def mtime(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0


def run(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=2).stdout
    except (OSError, subprocess.SubprocessError):
        return ""


def human(b):
    for unit in ("B", "K", "M", "G", "T"):
        if b < 1024 or unit == "T":
            return f"{b:.0f}{unit}" if unit in ("B", "K") else f"{b:.1f}{unit}"
        b /= 1024


def rate(b):
    return human(b) + "/s"


def kilo(n):
    return f"{n / 1000:.1f}k" if n >= 1000 else f"{n:.0f}"


def dur(s):
    if s < 60:
        return f"{s:.1f}s"
    if s < 3600:
        return f"{int(s // 60)}m{int(s % 60):02d}s"
    return f"{int(s // 3600)}h{int(s // 60 % 60):02d}m"


def uptime():
    s = int(float(read("/proc/uptime", "0").split()[0]))
    return f"{s // 86400}d {s // 3600 % 24:02d}:{s // 60 % 60:02d}:{s % 60:02d}"


def sockaddr(h):
    """/proc/net/tcp{,6} address: hex IP in kernel byte order, hex port"""
    ip, port = h.split(":")
    b = bytes.fromhex(ip)
    if len(b) == 4:
        a = ipaddress.IPv4Address(b[::-1])
    else:
        a = ipaddress.IPv6Address(b"".join(b[i:i + 4][::-1] for i in range(0, 16, 4)))
        a = a.ipv4_mapped or a
    return str(a), int(port, 16)


SERVICES = {}


def service(port):
    if port not in SERVICES:
        try:
            SERVICES[port] = socket.getservbyport(port, "tcp")
        except OSError:
            SERVICES[port] = str(port)
    return SERVICES[port]


# ---- the theme -----------------------------------------------------------------
def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def hexs(c):
    return "#%02X%02X%02X" % c


def mix(a, b, t):
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def lum(c):
    def ch(v):
        v /= 255
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (ch(v) for v in c)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a, b):
    hi, lo = sorted((lum(a), lum(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def hsv(c):
    return colorsys.rgb_to_hsv(*(v / 255 for v in c))


def hue_gap(a, b):
    d = abs(a - b) % 1
    return min(d, 1 - d) * 360


class Theme:
    """Colour roles from the wallust palette; terminal palette slots 16-22 carry them."""
    SLOTS = {"accent": 16, "frame": 17, "muted": 18, "hot": 19, "empty": 20, "bg": 21, "fg": 22}

    def __init__(self):
        self.load()

    def load(self):
        vals = {}
        for line in read(THEME_FILE).splitlines():
            m = re.match(r"^\$(\w+)\s*=\s*rgba?\(([0-9A-Fa-f]{6})", line.strip())
            if m:
                vals[m.group(1)] = rgb(m.group(2))
        self.mtime = mtime(THEME_FILE)
        bg = vals.get("background", (0x16, 0x12, 0x1C))
        fg = vals.get("foreground", (0xE6, 0xE1, 0xEE))
        pal = [vals[f"color{i}"] for i in range(1, 16) if f"color{i}" in vals]
        bh, bs, _ = hsv(bg)

        def vivid(c):   # saturated, bright enough for bold text and meters, in the background's hue
            h, s, v = hsv(c)
            if contrast(c, bg) < 2.5:
                return -1
            near = 1 - min(1, hue_gap(h, bh) / 90) if bs >= 0.12 else 1
            return s * min(1, v / 0.6) * (0.25 + 0.75 * near)

        cands = [c for c in pal if vivid(c) > 0]
        accent = max(cands, key=vivid) if cands else (0xB4, 0x8E, 0xAD)
        reds = [c for c in pal if c != accent and hsv(c)[1] >= 0.35 and contrast(c, bg) >= 3
                and hue_gap(hsv(c)[0], 0) <= 40]
        hot = min(reds, key=lambda c: (hue_gap(hsv(c)[0], 0) // 15, -hsv(c)[1])) if reds else (0xE0, 0x6C, 0x75)
        self.roles = {"bg": bg, "fg": fg, "accent": accent, "hot": hot,
                      "frame": mix(accent, bg, 0.3),
                      "muted": mix(mix(fg, bg, 0.45), accent, 0.2),
                      "empty": mix(accent, bg, 0.62)}

    def changed(self):
        return mtime(THEME_FILE) != self.mtime

    def osc(self):
        """escape sequences that give this terminal the theme's colours"""
        r = self.roles
        x = lambda c: "rgb:%02x/%02x/%02x" % c
        seq = "".join(f"\033]4;{slot};{x(r[name])}\033\\" for name, slot in self.SLOTS.items())
        return seq + f"\033]10;{x(r['fg'])}\033\\\033]11;{x(r['bg'])}\033\\"

    def osc_reset(self):
        return "\033]104;" + ";".join(str(s) for s in self.SLOTS.values()) + "\033\\\033]110\033\\\033]111\033\\"

    def btop(self, path):
        r = {k: hexs(v) for k, v in self.roles.items()}
        light = hexs(mix(self.roles["accent"], self.roles["fg"], 0.45))
        t = {"main_bg": r["bg"], "main_fg": r["fg"], "title": r["fg"], "hi_fg": r["accent"],
             "selected_bg": r["frame"], "selected_fg": r["fg"], "inactive_fg": r["muted"],
             "graph_text": r["muted"], "meter_bg": r["empty"], "proc_misc": r["accent"],
             "cpu_box": r["frame"], "mem_box": r["frame"], "net_box": r["frame"], "proc_box": r["frame"],
             "div_line": r["frame"]}
        for name, (a, b, c) in {"temp": ("muted", "accent", "hot"), "cpu": ("frame", "accent", "hot"),
                                "free": ("frame", "accent", None), "cached": ("frame", "accent", None),
                                "available": ("frame", "accent", None), "used": ("frame", "accent", "hot"),
                                "download": ("frame", "accent", None), "upload": ("frame", "accent", None),
                                "process": ("accent", "muted", "hot")}.items():
            t[f"{name}_start"], t[f"{name}_mid"], t[f"{name}_end"] = r[a], r[b], r[c] if c else light
        with open(path, "w") as f:
            f.write("# written by sysdash.py from the wallust palette; rewritten at every start\n")
            f.writelines(f'theme[{k}]="{v}"\n' for k, v in t.items())


# ---- the device ------------------------------------------------------------------
SENSOR_NAMES = {"coretemp": "cpu pkg", "acpitz": "acpi", "nvme": "nvme", "iwlwifi_1": "wifi"}


class Device:
    def __init__(self):
        self.user = pwd.getpwuid(os.getuid()).pw_name
        self.host = socket.gethostname()
        self.model = read("/sys/class/dmi/id/product_name")
        self.kernel = os.uname().release
        m = re.search(r"model name\s*:\s*(.*)", read("/proc/cpuinfo"))
        words = re.sub(r"\(R\)|\(TM\)|Intel|CPU|@.*|\d+th Gen", "", m.group(1)).split() if m else []
        self.cpu_model = " ".join(words) or "cpu"
        self.ncpu = os.cpu_count() or 1
        hw = {read(h + "/name"): h for h in sorted(glob.glob("/sys/class/hwmon/hwmon*"))}
        self.sensors = [(SENSOR_NAMES.get(n, n), h) for n, h in sorted(hw.items(), key=lambda x: (x[0] != "coretemp", x[0]))
                        if os.path.exists(h + "/temp1_input")]
        self.fan = hw.get("clevo_fan")
        self.fan_mode_path = next(iter(glob.glob("/sys/bus/platform/devices/CLV*/fan_mode")), None)
        self.bat = next(iter(sorted(glob.glob("/sys/class/power_supply/BAT*"))), None)
        self.ac = next((p for p in sorted(glob.glob("/sys/class/power_supply/*")) if read(p + "/type") == "Mains"), None)
        self.wifi = next((os.path.basename(p) for p in sorted(glob.glob("/sys/class/net/*"))
                          if os.path.isdir(p + "/wireless")), None)
        # vendor and class come from the kernel's copy, so reading them never wakes a device
        self.nvidia = next((p for p in glob.glob("/sys/bus/pci/devices/*")
                            if read(p + "/vendor") == "0x10de" and read(p + "/class").startswith("0x03")), None)
        self.igpu = next((p for p in sorted(glob.glob("/sys/class/drm/card[0-9]"))
                          if read(p + "/device/vendor") == "0x8086"), None)
        self.disk_name = next((os.path.basename(p) for p in sorted(glob.glob("/sys/block/*"))
                               if re.match(r"(nvme\d+n\d+|sd[a-z]|vd[a-z])$", os.path.basename(p))), None)
        self.clock12 = "12h" in run(["gsettings", "get", "org.gnome.desktop.interface", "clock-format"])
        self.hex_sources = [("/proc/stat", None), ("/proc/net/dev", self.wifi), ("/proc/meminfo", None),
                            ("/proc/vmstat", None)]
        if self.bat:
            self.hex_sources.append((self.bat + "/uevent", "POWER_SUPPLY_STATUS"))
        self.cpu, self.freq, self.hist = [], [], collections.deque(maxlen=400)
        self.rx_hist, self.tx_hist = collections.deque(maxlen=400), collections.deque(maxlen=400)
        self.rx = self.tx = self.rd = self.wr = 0.0
        self.rx_total = self.tx_total = 0
        self.ctxt = self.intr = self.forks = 0.0
        self.running = 0
        self.procs, self.est, self.listen, self.conns, self.irqs = [], 0, [], [], []
        self.events = collections.deque(maxlen=300)
        self.hex = ("", 0, b"", b"")
        self.ip = self.ssid = self.signal = self.profile = self.gateway = ""
        self.mi, self.mem, self.swap, self.disk = {}, (0, 1), (0, 0), (0, 1)
        self._prev, self._hex_prev, self._owners, self._users = {}, {}, {}, {}
        self._info, self._start = None, {}
        self._t_proc = self._t_slow = self._t_owner = -1e9
        self._proc_n = 0

    def _delta(self, key, value, now):
        """per-second rate of a growing counter since the last sample"""
        prev = self._prev.get(key)
        self._prev[key] = (value, now)
        if not prev:
            return 0.0
        return max(0, value - prev[0]) / max(0.001, now - prev[1])

    def sample(self):
        now = time.monotonic()
        self._sample_stat(now)
        self._sample_mem()
        self._sample_io(now)
        self._sample_irq(now)
        self._sample_hex()
        if now - self._t_proc >= 2 or self._proc_n < 2:   # per-process CPU needs two readings
            self._sample_procs(now)
            self._sample_tcp(now)
            self._t_proc = now
        if now - self._t_slow >= 15:   # nmcli and busctl: off the drawing thread
            self._t_slow = now
            threading.Thread(target=self._sample_slow, daemon=True).start()

    def _sample_stat(self, now):
        stat = read("/proc/stat").splitlines()
        rows = [l.split() for l in stat if l.startswith("cpu")]
        cur = [(sum(int(x) for x in r[1:9]), int(r[4]) + int(r[5])) for r in rows]
        prev = self._prev.get("cpu")
        if prev and len(prev) == len(cur):
            self.cpu = [min(100.0, max(0.0, 100.0 * (1 - (i - pi) / max(1, t - pt))))
                        for (t, i), (pt, pi) in zip(cur, prev)]
            self.hist.append(self.cpu[0])
        self._prev["cpu"] = cur
        for line in stat:
            k, _, v = line.partition(" ")
            if k == "ctxt":
                self.ctxt = self._delta("ctxt", int(v), now)
            elif k == "intr":
                self.intr = self._delta("intr", int(v.split()[0]), now)
            elif k == "processes":
                self.forks = self._delta("forks", int(v), now)
            elif k == "procs_running":
                self.running = int(v)
        self.freq = [num(f"/sys/devices/system/cpu/cpu{i}/cpufreq/scaling_cur_freq") / 1e6 for i in range(self.ncpu)]

    def _sample_mem(self):
        mi = {}
        for line in read("/proc/meminfo").splitlines():
            k, _, v = line.partition(":")
            if v.split():
                mi[k] = int(v.split()[0]) * 1024
        self.mi = mi
        self.mem = (mi.get("MemTotal", 0) - mi.get("MemAvailable", 0), mi.get("MemTotal", 1))
        self.swap = (mi.get("SwapTotal", 0) - mi.get("SwapFree", 0), mi.get("SwapTotal", 0))
        st = os.statvfs("/")
        self.disk = ((st.f_blocks - st.f_bavail) * st.f_frsize, st.f_blocks * st.f_frsize or 1)

    def _sample_io(self, now):
        ifs = [self.wifi] if self.wifi and read(f"/sys/class/net/{self.wifi}/operstate") == "up" else \
            [os.path.basename(p) for p in glob.glob("/sys/class/net/*") if not p.endswith("/lo")]
        self.rx_total = sum(num(f"/sys/class/net/{i}/statistics/rx_bytes") for i in ifs)
        self.tx_total = sum(num(f"/sys/class/net/{i}/statistics/tx_bytes") for i in ifs)
        self.rx, self.tx = self._delta("rx", self.rx_total, now), self._delta("tx", self.tx_total, now)
        self.rx_hist.append(self.rx)
        self.tx_hist.append(self.tx)
        if self.disk_name:
            for line in read("/proc/diskstats").splitlines():
                f = line.split()
                if len(f) > 9 and f[2] == self.disk_name:
                    self.rd = self._delta("rd", int(f[5]) * 512, now)
                    self.wr = self._delta("wr", int(f[9]) * 512, now)

    def _sample_irq(self, now):
        lines = read("/proc/interrupts").splitlines()
        if not lines:
            return
        ncol = len(lines[0].split())
        cur, names = {}, {}
        for line in lines[1:]:
            f = line.split()
            if not f:
                continue
            irq = f[0].rstrip(":")
            counts = []
            for x in f[1:1 + ncol]:
                if not x.isdigit():
                    break
                counts.append(int(x))
            rest = f[1 + len(counts):]
            if irq.isdigit():   # chip, hwirq-type, then the devices on it
                names[irq] = " ".join(rest[2:]) or (rest[-1] if rest else irq)
            else:
                names[irq] = " ".join(rest) or irq
            cur[irq] = sum(counts)
        prev = self._prev.get("irq")
        self._prev["irq"] = (cur, now)
        if prev:
            pc, pt = prev
            dt = max(0.001, now - pt)
            self.irqs = sorted(((max(0, cur[k] - pc.get(k, cur[k])) / dt, k, names[k]) for k in cur), reverse=True)

    def _sample_hex(self):
        path, anchor = self.hex_sources[int(time.time() // HEX_SECONDS) % len(self.hex_sources)]
        try:
            with open(path, "rb") as fh:
                data = fh.read(65536)
        except OSError:
            data = b""
        start = 0
        if anchor:
            i = data.find(anchor.encode())
            start = i - i % 16 if i >= 0 else 0
        prev = self._hex_prev.get(path, b"")
        self._hex_prev[path] = data
        self.hex = (path, start, data, prev)

    def _sample_procs(self, now):
        ticks, info, start = {}, {}, {}
        for pid in os.listdir("/proc"):
            if not pid.isdigit():
                continue
            try:
                with open(f"/proc/{pid}/stat") as fh:
                    s = fh.read()
                uid = os.stat(f"/proc/{pid}").st_uid
            except OSError:
                continue
            r = s.rfind(")")
            comm, f = s[s.find("(") + 1:r], s[r + 2:].split()
            p = int(pid)
            ticks[p] = int(f[11]) + int(f[12])                                  # utime + stime
            info[p] = (comm, int(f[1]), int(f[21]) * PAGE, f[0], int(f[17]), uid)  # ppid rss state threads
            start[p] = int(f[19])                                               # ticks after boot
        prev, pt = self._prev.get("procs", ({}, None))
        dt = now - pt if pt else None
        self.procs = [(100.0 * (ticks[p] - prev.get(p, ticks[p])) / HZ / dt if dt else 0.0, p, *v)
                      for p, v in info.items()]
        self._prev["procs"] = (ticks, now)
        self._proc_n += 1
        self._events(info, start)

    def _events(self, info, start):
        """processes that started or ended since the last scan (kernel threads left out)"""
        old, old_start = self._info, self._start
        self._info, self._start = info, start
        if old is None:
            return
        stamp = time.strftime("%H:%M:%S")
        up = float(read("/proc/uptime", "0").split()[0])
        for p in sorted(set(info) - set(old)):
            comm, ppid = info[p][0], info[p][1]
            if ppid != 2:
                parent = (info.get(ppid) or old.get(ppid) or ("?",))[0]
                self._event(stamp, "+", p, comm, f"{parent}({ppid})", self.cmdline(p, comm))
        for p in sorted(set(old) - set(info)):
            comm, ppid = old[p][0], old[p][1]
            if ppid != 2:
                self._event(stamp, "-", p, comm, f"exit after {dur(up - old_start.get(p, 0) / HZ)}", "")

    def _event(self, stamp, kind, pid, comm, extra, cmd):
        """a program that keeps coming back (fan-guard's sleep every 2 s) stays one line, counted"""
        key = (kind, comm, extra.split("(")[0] if kind == "+" else "")
        for i in range(len(self.events) - 1, max(-1, len(self.events) - 7), -1):
            e = self.events[i]
            if e[6] == key:
                del self.events[i]
                self.events.append((stamp, kind, pid, comm, extra, cmd, key, e[7] + 1))
                return
        self.events.append((stamp, kind, pid, comm, extra, cmd, key, 1))

    def _scan_owners(self):
        """socket inode -> (pid, name), for this user's processes (others' fds are private)"""
        me, owners = os.getuid(), {}
        for _, pid, comm, *_rest, uid in self.procs:
            if uid != me:
                continue
            try:
                fds = os.listdir(f"/proc/{pid}/fd")
            except OSError:
                continue
            for fd in fds:
                try:
                    link = os.readlink(f"/proc/{pid}/fd/{fd}")
                except OSError:
                    continue
                if link.startswith("socket:["):
                    owners[link[8:-1]] = (pid, comm)
        self._owners = owners

    def _sample_tcp(self, now):
        if now - self._t_owner >= 5:
            self._t_owner = now
            self._scan_owners()
        est, listen, conns = 0, set(), []
        for path in ("/proc/net/tcp", "/proc/net/tcp6"):
            for line in read(path).splitlines()[1:]:
                f = line.split()
                if len(f) < 10:
                    continue
                if f[3] == "0A":
                    listen.add(int(f[1].rsplit(":", 1)[1], 16))
                    continue
                est += f[3] == "01"
                try:
                    la, lp = sockaddr(f[1])
                    ra, rp = sockaddr(f[2])
                except ValueError:
                    continue
                owner = self._owners.get(f[9])
                conns.append((TCP_STATES.get(f[3], f[3]), la, lp, ra, rp, f"{owner[1]}({owner[0]})" if owner else "-"))
        local = lambda a: a.startswith("127.") or a == "::1"
        conns.sort(key=lambda c: (c[0] != "ESTAB", local(c[3]), c[5], c[3]))
        self.est, self.listen, self.conns = est, sorted(listen), conns

    def _sample_slow(self):
        ssid = sig = ""
        for line in run(["nmcli", "-t", "-f", "IN-USE,SIGNAL,SSID", "dev", "wifi", "list", "--rescan", "no"]).splitlines():
            if line.startswith("*:"):
                _, sig, ssid = line.split(":", 2)
                ssid = ssid.replace("\\:", ":")
                break
        self.ssid, self.signal = ssid, sig
        m = re.search(r'"(.*)"', run(["busctl", "get-property", "net.hadess.PowerProfiles", "/net/hadess/PowerProfiles",
                                       "net.hadess.PowerProfiles", "ActiveProfile"]))
        self.profile = m.group(1) if m else ""
        if self.wifi:
            m = re.search(r"inet (\S+)", run(["ip", "-4", "-o", "addr", "show", "dev", self.wifi]))
            self.ip = m.group(1) if m else ""
        for line in read("/proc/net/route").splitlines()[1:]:
            f = line.split()
            if len(f) > 2 and f[1] == "00000000":
                self.gateway = f"{ipaddress.IPv4Address(bytes.fromhex(f[2])[::-1])} via {f[0]}"
                break

    # facts ----------------------------------------------------------------------
    def user_of(self, uid):
        if uid not in self._users:
            try:
                self._users[uid] = pwd.getpwuid(uid).pw_name
            except KeyError:
                self._users[uid] = str(uid)
        return self._users[uid]

    def cmdline(self, pid, comm):
        argv = read(f"/proc/{pid}/cmdline").strip("\0").split("\0")
        if not argv[0]:
            return f"[{comm}]"
        return " ".join([os.path.basename(argv[0])] + argv[1:])

    def temps(self):
        return [(label, num(h + "/temp1_input") // 1000) for label, h in self.sensors]

    def fans(self):
        return [num(f) for f in sorted(glob.glob(self.fan + "/fan*_input"))] if self.fan else []

    def battery(self):
        if not self.bat:
            return None
        b = self.bat
        v, a = num(b + "/voltage_now") / 1e6, num(b + "/current_now") / 1e6
        pw = num(b + "/power_now") / 1e6 or v * a
        status = read(b + "/status").lower()
        full = num(b + "/charge_full") or num(b + "/energy_full")
        design = num(b + "/charge_full_design") or num(b + "/energy_full_design")
        return {"cap": num(b + "/capacity"), "status": status, "v": v, "a": a,
                "w": -pw if status == "discharging" else pw, "health": round(100 * full / design) if design else None,
                "cycles": num(b + "/cycle_count"), "ac": bool(self.ac) and read(self.ac + "/online") == "1"}

    def gpu(self):
        parts = []
        if self.igpu:
            parts.append(f"intel {read(self.igpu + '/gt_cur_freq_mhz') or '?'} MHz")
        if self.nvidia:   # the PCI power state only: reading it never wakes the GPU
            parts.append(f"nvidia {read(self.nvidia + '/power/runtime_status') or '?'}")
        return "  ·  ".join(parts) or "—"

    def probes(self):
        """what this program found, for the opening lines"""
        out = [(True, "cpu", f"{self.cpu_model} · {self.ncpu} threads · cpufreq")]
        for label, h in self.sensors:
            out.append((True, f"hwmon {read(h + '/name')}", h))
        out.append((bool(self.fan), "hwmon clevo_fan", self.fan or "not found"))
        out.append((bool(self.bat), f"power_supply {os.path.basename(self.bat or 'BAT?')}", self.bat or "not found"))
        out.append((bool(self.wifi), f"net {self.wifi or 'wifi'}",
                    read(f"/sys/class/net/{self.wifi}/operstate") if self.wifi else "not found"))
        out.append((bool(self.disk_name), f"block {self.disk_name or 'disk'}", "/proc/diskstats"))
        out.append((bool(self.igpu), "drm intel", self.igpu or "not found"))
        if self.nvidia:
            out.append((True, f"pci {os.path.basename(self.nvidia)} nvidia",
                        f"runtime {read(self.nvidia + '/power/runtime_status')} (not woken)"))
        out.append((True, "irq", f"/proc/interrupts · {len(self.irqs) or '?'} lines"))
        out.append((True, "tcp", "/proc/net/tcp · /proc/net/tcp6 · socket owners from /proc/*/fd"))
        out.append((True, "journal", "journalctl -f"))
        out.append((True, "input", "any key or mouse movement closes this"))
        return out


# ---- the system log --------------------------------------------------------------
class Journal:
    LINE = re.compile(r"^\w{3} [ \d]\d (\d\d:\d\d:\d\d) \S+ ([^:]+): (.*)$")

    def __init__(self):
        self.lines = collections.deque(maxlen=500)
        self.count = 0   # lines kept so far, for readers that want only the new ones
        try:
            self.p = subprocess.Popen(["journalctl", "-f", "-n", "300", "-o", "short", "-q", "--no-pager"],
                                      stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors="replace")
        except OSError:
            self.p = None
            return
        CHILDREN.append(self.p)
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for raw in self.p.stdout:
            m = self.LINE.match(raw.rstrip("\n"))
            if not m:
                continue
            t, unit, msg = m.groups()
            unit = re.sub(r"\[\d+\]$", "", unit)
            if unit not in NOISE:
                self.lines.append((t, unit, msg))
                self.count += 1

    def close(self):
        if self.p:
            self.p.terminate()


# ---- drawing primitives -----------------------------------------------------------
# colour roles; screen() maps each to a curses attribute from the theme
N, V, L, A, T, F, H, E, R, K = "text", "value", "label", "accent", "title", "frame", "hot", "empty", "banner", "clock"
B = "bar"   # the session's status bar
GLYPHS = {
    "0": ["###", "# #", "# #", "# #", "###"], "1": [" # ", "## ", " # ", " # ", "###"],
    "2": ["###", "  #", "###", "#  ", "###"], "3": ["###", "  #", "###", "  #", "###"],
    "4": ["# #", "# #", "###", "  #", "  #"], "5": ["###", "#  ", "###", "  #", "###"],
    "6": ["###", "#  ", "###", "# #", "###"], "7": ["###", "  #", "  #", "  #", "  #"],
    "8": ["###", "# #", "###", "# #", "###"], "9": ["###", "# #", "###", "  #", "###"],
    ":": [" ", "#", " ", "#", " "], " ": ["  ", "  ", "  ", "  ", "  "],
    "A": [" # ", "# #", "###", "# #", "# #"], "C": ["###", "#  ", "#  ", "#  ", "###"],
    "D": ["## ", "# #", "# #", "# #", "## "], "E": ["###", "#  ", "## ", "#  ", "###"],
    "G": ["###", "#  ", "# #", "# #", "###"], "H": ["# #", "# #", "###", "# #", "# #"],
    "I": ["###", " # ", " # ", " # ", "###"], "K": ["# #", "# #", "## ", "# #", "# #"],
    "N": ["## ", "# #", "# #", "# #", "# #"], "P": ["## ", "# #", "## ", "#  ", "#  "],
    "R": ["## ", "# #", "## ", "# #", "# #"], "S": ["###", "#  ", "###", "  #", "###"],
    "T": ["###", " # ", " # ", " # ", " # "], "X": ["# #", "# #", " # ", "# #", "# #"],
    "Y": ["# #", "# #", " # ", " # ", " # "],
}


def big(text):
    """the clock in block digits with a drop shadow: six rows of segments, one width"""
    pix = [[] for _ in range(5)]
    for ch in text:
        for i, g in enumerate(GLYPHS.get(ch, ["   "] * 5)):
            pix[i].extend(c == "#" for c in g)
            pix[i].append(False)
    width = len(pix[0]) + 1
    on = lambda x, y: 0 <= y < 5 and 0 <= x < len(pix[y]) and pix[y][x]
    rows = []
    for y in range(6):
        segs = []
        for x in range(width):
            shade = on(x - 1, y - 1) and not (on(x - 1, y) and on(x, y - 1))   # outside, not in a hole
            cell = ("██", K) if on(x, y) else ("░░", F) if shade else ("  ", N)
            if segs and segs[-1][1] == cell[1]:
                segs[-1] = (segs[-1][0] + cell[0], cell[1])
            else:
                segs.append(cell)
        rows.append(segs)
    return rows


def bar(frac, width, hot_at=0.85):
    """a meter as two coloured parts: filled (accent, or hot past hot_at) and empty"""
    frac = max(0.0, min(1.0, frac))
    n = int(round(frac * width))
    return [("█" * n, H if frac >= hot_at else A), ("░" * (width - n), E)]


def spark(values, width, top=None):
    ticks = " ▁▂▃▄▅▆▇█"
    vals = list(values)[-width:]
    top = top or max(vals + [1])
    return "".join(ticks[min(8, int(v / top * 8 + 0.5))] for v in vals).rjust(width)


def seg(s):
    return s if isinstance(s, tuple) else (s, N)


def fit(row, width):
    out, n = [], 0
    for text, attr in row:
        if n >= width:
            break
        text = text[:width - n]
        out.append((text, attr))
        n += len(text)
    if n < width:
        out.append((" " * (width - n), N))
    return out


def flat(*parts):
    """segments and lists of segments (from bar) as one row"""
    out = []
    for p in parts:
        out.extend(p if isinstance(p, list) else [seg(p)])
    return out


def width_of(row):
    return sum(len(t) for t, _ in row)


class Panel:
    def __init__(self, title, width, note=""):
        self.title, self.w, self.note, self.body = title, width, note, []

    def line(self, *parts):
        self.body.append(flat(*parts))

    def rows(self, height=None):
        w = self.w
        head = [("┌─[ ", F), (self.title, T), (" ]", F)] + ([("─ ", F), (self.note, L), (" ", F)] if self.note else [])
        head = fit(head + [("─" * w, F)], w - 1) + [("┐", F)]
        inner = height - 2 if height is not None else len(self.body)
        body = (self.body + [[]] * max(0, inner - len(self.body)))[:max(0, inner)]
        return [head] + [[("│ ", F)] + fit(b, w - 4) + [(" │", F)] for b in body] + [[("└" + "─" * (w - 2) + "┘", F)]]


def columns(cols, widths):
    """columns of rows side by side, one space apart"""
    out = []
    for i in range(max(len(c) for c in cols)):
        row = []
        for j, (c, w) in enumerate(zip(cols, widths)):
            if j:
                row.append((" ", N))
            row.extend(fit(c[i] if i < len(c) else [], w))
        out.append(row)
    return out


def stack(height, fixed, stretch=None, min_stretch=5):
    """whole panels in order while they fit, then one that takes the rest of the height"""
    out = []
    for p in fixed:
        rows = p.rows() if isinstance(p, Panel) else p
        if len(out) + len(rows) <= height - (min_stretch if stretch else 0):
            out.extend(rows)
    if stretch and height - len(out) >= min_stretch:
        out.extend(stretch(height - len(out)))
    return out


class Frame:
    def __init__(self, w, h):
        self.w, self.h, self.rows = w, h, []

    def add(self, *parts):
        self.rows.append(flat(*parts))

    def extend(self, rows):
        self.rows.extend(rows)

    def center(self, text, attr=N):
        self.add((" " * max(0, (self.w - len(text)) // 2), N), (text, attr))

    def left(self):
        return self.h - len(self.rows)


def grid(cells, inner, width):
    """lay equal-width cells (lists of segments) out in rows that fit inner columns"""
    per = max(1, (inner + 3) // width)
    return [[s for c in cells[i:i + per] for s in c + [("   ", N)]] for i in range(0, len(cells), per)]


def glitch(rows, before):
    """the "decrypt" frame: characters of a value that changed show as random ones for a
    moment. Rows that changed nearly everywhere (a log that scrolled) are left as they are."""
    out = []
    for y, row in enumerate(rows):
        old = before[y] if y < len(before) else ""
        new = "".join(t for t, _ in row)
        diff = [k for k, c in enumerate(new) if c.isalnum() and k < len(old) and old[k] != c]
        if not diff or len(diff) > 0.3 * max(1, len(new.strip())):
            out.append(row)
            continue
        hit, x, segs = set(diff), 0, []
        for text, attr in row:
            segs.append(("".join(random.choice(GLITCH) if x + j in hit else c for j, c in enumerate(text)), attr))
            x += len(text)
        out.append(segs)
    return out


# ---- panels ------------------------------------------------------------------------
def prompt(f, dev, cmd):
    cur = "█" if int(time.time()) % 2 == 0 else " "
    right = f"[ {time.strftime('%Y-%m-%d %H:%M:%S')} ]"
    left = [(f"{dev.user}@{dev.host}", T), (":", L), ("~", A), ("$ ", L), (cmd, V), (cur, A)]
    f.add(*fit(left, f.w - len(right)), (right, L))
    load = " ".join(read("/proc/loadavg", "0 0 0").split()[:3])
    f.add((f"{dev.kernel} · {dev.model} · {dev.cpu_model} ({dev.ncpu} threads) · up {uptime()}"
           f" · load {load} · tasks {len(dev.procs)}/{dev.running}R", L))


def hud_row(k, v):
    return [("▌ ", A), (f"{k:<9}", L), (v, V)]


def hud(dev):
    """the readouts either side of the clock"""
    state = read(f"/sys/class/net/{dev.wifi}/operstate") if dev.wifi else "—"
    left = [("host", f"{dev.user}@{dev.host}"), ("kernel", dev.kernel), ("uptime", uptime()),
            ("session", f"{os.environ.get('XDG_SESSION_DESKTOP', '?')} · {os.environ.get('WAYLAND_DISPLAY', '?')}"),
            ("entropy", f"{read('/proc/sys/kernel/random/entropy_avail', '?')}/"
                        f"{read('/proc/sys/kernel/random/poolsize', '?')} bits"),
            ("tasks", f"{len(dev.procs)} · {dev.running} running · {dev.forks:.0f} forks/s")]
    right = [("uplink", f"{dev.wifi or '—'} · {state}" + (f" · {dev.signal}%" if dev.signal else "")),
             ("ssid", dev.ssid or "—"), ("inet", dev.ip or "—"), ("gateway", dev.gateway or "—"),
             ("sockets", f"{dev.est} established · {len(dev.listen)} listening"),
             ("traffic", f"↓ {human(dev.rx_total)}   ↑ {human(dev.tx_total)}")]
    return [hud_row(*x) for x in left], [hud_row(*x) for x in right]


def beside(f, rows, left, right):
    """big block rows in the middle; readouts on the left and, right-aligned, on the right"""
    cw = width_of(rows[0])
    side = (f.w - cw) // 2
    rw = max([width_of(r) for r in right] + [0])
    rest = f.w - side - cw
    for i, row in enumerate(rows):
        if side >= 34:
            rb = right[i] if i < len(right) else []
            f.add(*fit(left[i] if i < len(left) else [], side - 2), ("  ", N), *row,
                  *fit([(" " * max(2, rest - rw), N)] + rb, rest))
        else:
            f.add((" " * max(0, side), N), *row)


def header(f, dev):
    beside(f, big(time.strftime("%I:%M:%S" if dev.clock12 else "%H:%M:%S")), *hud(dev))
    f.center(time.strftime("%A %d %B %Y  ·  week %V  ·  day %j") + (time.strftime("  ·  %p") if dev.clock12 else ""), L)


def cpu_panel(dev, w):
    p, inner = Panel("cpu", w, f"{dev.cpu_model} · {dev.ncpu} threads"), w - 4
    total = dev.cpu[0] if dev.cpu else 0.0
    avg = sum(dev.freq) / len(dev.freq) if dev.freq else 0
    p.line(("total ", L), bar(total / 100, max(8, inner // 3)), (f" {total:5.1f}%", V), ("   avg ", L), (f"{avg:.2f} GHz", V))
    cells = [[(f"c{i:02d} ", L), *bar(c / 100, 6), (f" {c:3.0f}%", V),
              (f" {dev.freq[i] if i < len(dev.freq) else 0:.1f}G", L)] for i, c in enumerate(dev.cpu[1:])]
    for row in grid(cells, inner, 23):
        p.line(*row)
    p.line(("hist  ", L), (spark(dev.hist, inner - 6, 100), A))
    p.line(("ctxt ", L), (f"{kilo(dev.ctxt)}/s", V), ("   intr ", L), (f"{kilo(dev.intr)}/s", V),
           ("   forks ", L), (f"{dev.forks:.0f}/s", V), ("   running ", L), (str(dev.running), V))
    return p


def mem_panel(dev, w):
    p, inner = Panel("memory", w), w - 4
    used, total = dev.mem
    su, st = dev.swap
    mi, bw = dev.mi, max(8, inner // 3)
    p.line(("used  ", L), bar(used / total, bw), (f" {human(used)} / {human(total)}", V), (f"  {100 * used / total:.0f}%", N))
    p.line(("zram  ", L), bar(su / st if st else 0, bw), (f" {human(su)} / {human(st)}", V))
    p.line(("cache ", L), (human(mi.get("Cached", 0)), V), ("   buffers ", L), (human(mi.get("Buffers", 0)), V),
           ("   dirty ", L), (human(mi.get("Dirty", 0)), V), ("   avail ", L), (human(mi.get("MemAvailable", 0)), V))
    return p


def sensor_panel(dev, w):
    p, inner = Panel("sensors", w, "hwmon"), w - 4
    cells = [[(f"{label:<8}", L), (f"{t:>3}°C ", H if t >= 85 else V), *bar(t / 105, 8, 0.8)] for label, t in dev.temps()]
    for row in grid(cells, inner, 26):
        p.line(*row)
    row = []
    for i, rpm in enumerate(dev.fans(), 1):
        row += [(f"fan{i} ", L), (f"{rpm:>5} rpm", V), ("   ", N)]
    if dev.fan_mode_path:
        row += [("mode ", L), (read(dev.fan_mode_path), V)]
    if row:
        p.line(*row)
    return p


def power_panel(dev, w):
    p, inner = Panel("power", w, os.path.basename(dev.bat) if dev.bat else ""), w - 4
    b = dev.battery()
    if b:
        low = b["cap"] <= 15 and b["status"] == "discharging"
        bw = max(8, inner // 3)
        n = round(b["cap"] / 100 * bw)
        p.line(("bat   ", L), [("█" * n, H if low else A), ("░" * (bw - n), E)],
               (f" {b['cap']}%", H if low else V), (f"   {b['status']}", N))
        p.line((f"{b['v']:.2f} V", V), (f"   {b['a']:.2f} A", V), (f"   {b['w']:+.1f} W", V),
               ("   health ", L), (f"{b['health']}%" if b["health"] else "—", V), ("   cycles ", L), (str(b["cycles"]), V))
        p.line(("ac    ", L), ("online" if b["ac"] else "offline", V), ("   profile ", L), (dev.profile or "—", V))
    p.line(("gpu   ", L), (dev.gpu(), V))
    return p


def net_panel(dev, w):
    p, inner = Panel("network", w, dev.wifi or ""), w - 4
    state = read(f"/sys/class/net/{dev.wifi}/operstate") if dev.wifi else ""
    p.line((state or "—", A if state == "up" else H), (f"   {dev.ssid}" if dev.ssid else "", V),
           (f"   signal {dev.signal}%" if dev.signal else "", L), ("   inet ", L), (dev.ip or "—", V))
    p.line(("↓ ", A), (f"{rate(dev.rx):>9}", V), ("   ↑ ", A), (f"{rate(dev.tx):>9}", V),
           ("   total ↓ ", L), (human(dev.rx_total), N), (" ↑ ", L), (human(dev.tx_total), N))
    top = max(list(dev.rx_hist) + list(dev.tx_hist) + [1024])
    p.line(("rx ", L), (spark(dev.rx_hist, inner - 3, top), A))
    p.line(("tx ", L), (spark(dev.tx_hist, inner - 3, top), A))
    ports = " ".join(f":{x}" for x in dev.listen[:8]) + (" …" if len(dev.listen) > 8 else "")
    p.line(("tcp ", L), (f"{dev.est} established", V), ("   listen ", L), (ports or "—", N))
    return p


def disk_panel(dev, w):
    p, inner = Panel("disk", w, dev.disk_name or ""), w - 4
    du, dt = dev.disk
    p.line(("/     ", L), bar(du / dt, max(8, inner // 3), 0.9), (f" {human(du)} / {human(dt)}", V), (f"  {100 * du / dt:.0f}%", N))
    p.line(("read  ", L), (f"{rate(dev.rd):>9}", V), ("   write ", L), (f"{rate(dev.wr):>9}", V))
    return p


def proc_panel(dev, w, height):
    p = Panel("processes", w, "top by cpu")
    p.line(("  PID USER       S  THR   CPU%      RSS  COMMAND", L))
    procs = sorted(dev.procs, key=lambda r: (-r[0], -r[4]))
    for cpu, pid, comm, _, rss, state, thr, uid in procs[:max(0, height - 3)]:
        p.line((f"{pid:>5} ", A), (f"{dev.user_of(uid)[:10]:<10} ", L), (f"{state}  {thr:>3}  ", N),
               (f"{cpu:5.1f}", H if cpu >= 50 else V if cpu >= 5 else N), (f"  {human(rss):>7}  ", N),
               (dev.cmdline(pid, comm), V if cpu >= 5 else N))
    return p


def irq_panel(dev, w, height):
    p = Panel("irq", w, "/proc/interrupts · per second")
    top = dev.irqs[:max(0, height - 2)]
    peak = max([r for r, _, _ in top] + [1])
    for r, irq, name in top:
        p.line((f"{irq:>4} ", A), (f"{name[:30]:<31}", N if r else L), (f"{kilo(r):>7}/s ", V if r else L),
               bar(r / peak, 12, 2))
    return p.rows(height)


def xxd_panel(dev, w, height):
    path, start, data, prev = dev.hex
    inner = w - 4
    per = 16 if inner >= 67 else 8
    p = Panel(f"xxd {path}", w, f"+0x{start:04x} · changed bytes lit")
    for i in range(max(0, height - 2)):
        off = start + i * per
        b, pb = data[off:off + per], prev[off:off + per]
        if not b:
            break
        segs = [(f"{off:08x}: ", L)]
        for g in range(0, per, 2):
            pair = b[g:g + 2]
            lit = bool(pb) and pair != pb[g:g + 2]
            segs += [(pair.hex().ljust(4), T if lit else N), (" ", N)]
        segs.append((" ", N))
        run_text, run_attr = "", None
        for j, c in enumerate(b):
            a = T if pb and j < len(pb) and pb[j] != c else L
            if run_text and a != run_attr:
                segs.append((run_text, run_attr))
                run_text = ""
            run_text, run_attr = run_text + (chr(c) if 32 <= c < 127 else "."), a
        segs.append((run_text, run_attr))
        p.line(*segs)
    return p.rows(height)


def events_panel(dev, w, height):
    p = Panel("execsnoop", w, "start / exit · /proc every 2 s")
    for stamp, kind, pid, comm, extra, cmd, _, n in list(dev.events)[-max(0, height - 2):]:
        times = f"×{n}" if n > 1 else ""
        if kind == "+":
            p.line((f"{stamp} ", L), ("+ ", A), (f"{pid:>7} ", A), (f"{comm:<15} ", V), (f"{times:<5}", T),
                   (f"← {extra}  ", L), (cmd, N))
        else:
            p.line((f"{stamp} ", L), ("- ", H), (f"{pid:>7} ", H), (f"{comm:<15} ", N), (f"{times:<5}", T), (extra, L))
    if not dev.events:
        p.line(("watching for processes to start or exit …", L))
    return p.rows(height)


def conns_panel(dev, w, height):
    p = Panel("ss -tnp", w, f"{len(dev.conns)} tcp sockets")
    p.line((f"{'STATE':<11}{'LPORT':<8}{'PEER':<34}PROCESS", L))
    for st, la, lp, ra, rp, owner in dev.conns[:max(0, height - 3)]:
        peer = (f"[{ra}]" if ":" in ra else ra) + f":{service(rp)}"
        p.line((f"{st:<11}", A if st == "ESTAB" else L), (f":{lp:<7}", N),
               ((peer if len(peer) <= 33 else peer[:32] + "…").ljust(34), V), (owner, A if owner != "-" else L))
    if not dev.conns:
        p.line(("no open tcp connections", L))
    return p.rows(height)


def journal_panel(journal, w, height, title="journalctl -f"):
    if height < 3:
        return []
    p = Panel(title, w, "live")
    for t, unit, msg in list(journal.lines)[-(height - 2):]:
        p.line((f"{t} ", L), (unit, A), (": ", L), (msg, H if BAD.search(msg) else N))
    return p.rows(height)


def tree_panel(dev, w, height):
    info, kids = {}, collections.defaultdict(list)
    for cpu, pid, comm, ppid, *_ in dev.procs:
        info[pid] = (comm, cpu)
        kids[ppid].append(pid)
    out = []

    def label(comm, cpu, n=1, pid=None):
        return comm, (f"({pid})" if pid else "") + (f" ×{n}" if n > 1 else ""), (f"  {cpu:.0f}%" if cpu >= 1 else "")

    def walk(pid, prefix):
        children = sorted((c for c in kids.get(pid, []) if c in info), key=lambda c: info[c][0])
        leaves, branches = collections.OrderedDict(), []
        for c in children:
            if kids.get(c):
                branches.append(c)
            else:
                leaves.setdefault(info[c][0], []).append(c)
        items = [("b", c) for c in branches] + [("l", n) for n in leaves]
        for i, (kind, item) in enumerate(items):
            if len(out) >= height:
                return
            joint, cont = ("└─ ", "   ") if i == len(items) - 1 else ("├─ ", "│  ")
            if kind == "b":
                out.append((prefix + joint, *label(info[item][0], info[item][1], pid=item)))
                walk(item, prefix + cont)
            else:
                group = leaves[item]
                out.append((prefix + joint, *label(item, sum(info[c][1] for c in group), len(group),
                                                    group[0] if len(group) == 1 else None)))

    if 1 in info:
        out.append(("", *label(info[1][0], info[1][1], pid=1)))
        walk(1, "")
    p = Panel("pstree -p", w, f"{len(dev.procs)} tasks")
    for branch, name, extra, cpu in out[:max(0, height - 2)]:
        p.line((branch, F), (name, V if cpu else N), (extra, L), (cpu, A))
    return p.rows(height)


def status_strip(f, dev):
    t = dev.temps()
    b = dev.battery()
    fans = "/".join(str(x) for x in dev.fans()) or "—"
    used, total = dev.mem
    f.add(("cpu ", L), (f"{dev.cpu[0] if dev.cpu else 0:5.1f}%", V), ("   temp ", L), (f"{t[0][1]}°C" if t else "—", V),
          ("   fan ", L), (fans, V), ("   mem ", L), (f"{100 * used / total:.0f}%", V),
          ("   bat ", L), (f"{b['cap']}% {b['w']:+.1f}W" if b else "—", V),
          ("   net ↓ ", L), (rate(dev.rx), V), (" ↑ ", L), (rate(dev.tx), V))


# ---- the cipher view: real cryptography on live data ------------------------------
# Every value on it is computed while it runs: a Diffie-Hellman key exchange in the RFC 3526
# 2048-bit group (two key pairs made here; SHA-256 of the shared secret is the key), ChaCha20
# (RFC 8439) encrypting the live journal and device readings with that key, the cipher's
# state through its 20 rounds, and a SHA-256 proof of work. `sysdash.py selftest` checks the
# cipher against the RFC's test vectors and the group's prime.
MODP2048 = int(
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1"
    "29024E088A67CC74020BBEA63B139B22514A08798E3404DD"
    "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245"
    "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D"
    "C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F"
    "83655D23DCA3AD961C62F356208552BB9ED529077096966D"
    "670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
    "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9"
    "DE2BCBF6955817183995497CEA956AE515D2261898FA0510"
    "15728E5A8AACAA68FFFFFFFFFFFFFFFF", 16)
M32 = 0xFFFFFFFF
COLUMNS = ((0, 4, 8, 12), (1, 5, 9, 13), (2, 6, 10, 14), (3, 7, 11, 15))
DIAGONALS = ((0, 5, 10, 15), (1, 6, 11, 12), (2, 7, 8, 13), (3, 4, 9, 14))
POW_RATE = 4000      # hashes a second: real work, kept to about 1% of one core
POW_BITS = 16        # a block needs a hash that starts with this many zero bits
SHARE_BITS = 10      # hashes this close are listed as they turn up (about 4 a second)
REKEY_SECONDS = 45
HEXDIGITS = "0123456789abcdef"
BANNER_GLYPHS = "ACDEGHIKNPRSTXY0123456789"


def quarter(x, a, b, c, d):
    x[a] = (x[a] + x[b]) & M32
    x[d] ^= x[a]
    x[d] = ((x[d] << 16) | (x[d] >> 16)) & M32
    x[c] = (x[c] + x[d]) & M32
    x[b] ^= x[c]
    x[b] = ((x[b] << 12) | (x[b] >> 20)) & M32
    x[a] = (x[a] + x[b]) & M32
    x[d] ^= x[a]
    x[d] = ((x[d] << 8) | (x[d] >> 24)) & M32
    x[c] = (x[c] + x[d]) & M32
    x[b] ^= x[c]
    x[b] = ((x[b] << 7) | (x[b] >> 25)) & M32


def chacha20_block(key, counter, nonce, trace=False):
    """one 64-byte keystream block (RFC 8439 2.3); with trace, the state after every round"""
    state = [0x61707865, 0x3320646E, 0x79622D32, 0x6B206574,
             *struct.unpack("<8I", key), counter & M32, *struct.unpack("<3I", nonce)]
    x = state[:]
    rounds = [x[:]]
    for _ in range(10):
        for q in COLUMNS:
            quarter(x, *q)
        if trace:
            rounds.append(x[:])
        for q in DIAGONALS:
            quarter(x, *q)
        if trace:
            rounds.append(x[:])
    return struct.pack("<16I", *((x[i] + state[i]) & M32 for i in range(16))), state, rounds


def chacha20(key, nonce, counter, data):
    out = bytearray()
    for i in range(0, len(data), 64):
        ks = chacha20_block(key, counter + i // 64, nonce)[0]
        out += bytes(a ^ b for a, b in zip(data[i:i + 64], ks))
    return bytes(out)


def selftest():
    """the cipher, the group and the exchange against their published values"""
    key = bytes(range(32))
    block = chacha20_block(key, 1, bytes.fromhex("000000090000004a00000000"))[0]
    nonce = bytes.fromhex("000000000000004a00000000")
    text = (b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for "
            b"the future, sunscreen would be it.")
    ct = chacha20(key, nonce, 1, text)
    q = (MODP2048 - 1) // 2
    a, b = (int.from_bytes(os.urandom(32), "big") for _ in range(2))
    checks = [
        ("chacha20 block = RFC 8439 2.3.2 vector", block[:16].hex() == "10f1e7e4d13b5915500fdd1fa32071c4"),
        ("chacha20 encryption = RFC 8439 2.4.2 vector", ct[:16].hex() == "6e2e359a2568f98041ba0728dd0d6981"),
        ("chacha20 decrypts back to the text", chacha20(key, nonce, 1, ct) == text),
        ("modp2048 p is 2048 bits", MODP2048.bit_length() == 2048),
        ("p passes the Fermat test (prime)", pow(2, MODP2048 - 1, MODP2048) == 1),
        ("(p-1)/2 passes too (safe prime)", pow(2, q - 1, q) == 1),
        ("both sides reach one DH secret",
         pow(pow(2, a, MODP2048), b, MODP2048) == pow(pow(2, b, MODP2048), a, MODP2048)),
    ]
    for name, ok in checks:
        print(f"{'ok  ' if ok else 'FAIL'}  {name}")
    return all(ok for _, ok in checks)


class CipherLab:
    """the cipher view's engine; tick() moves it on, the panels only draw what it holds"""

    def __init__(self, dev, journal):
        self.dev, self.journal = dev, journal
        self.entries = collections.deque(maxlen=80)
        self.queue = collections.deque(maxlen=40)
        self.recent = collections.deque(maxlen=4)      # a message that flips back and forth shows once
        self.seen, self.preloaded, self._born = 0, False, time.monotonic()
        self.n = self.total = self.keys = self.reading = 0
        self.trying = (0, "0" * 64, 0)
        self._last = time.monotonic()
        self.wire = collections.deque(maxlen=8192)
        self.hashes = collections.deque(maxlen=80)
        self.found = collections.deque(maxlen=12)
        self.best, self.pnonce, self.rate = 0, 0, 0.0
        self.header = hashlib.sha256(os.urandom(32)).digest()
        self._pow_t = self._rate_t = time.monotonic()
        self._rate_n = 0
        self.rekey()

    def rekey(self):
        """a fresh Diffie-Hellman exchange: two key pairs, one shared secret, its SHA-256 the key"""
        clock = time.perf_counter
        a, b = (int.from_bytes(os.urandom(32), "big") for _ in range(2))
        t0 = clock()
        pa = pow(2, a, MODP2048)
        t1 = clock()
        pb = pow(2, b, MODP2048)
        t2 = clock()
        s = pow(pb, a, MODP2048)
        t3 = clock()
        self.kex = {"a": a, "A": pa, "B": pb, "s": s, "ok": s == pow(pa, b, MODP2048),
                    "ms": ((t1 - t0) * 1e3, (t2 - t1) * 1e3, (t3 - t2) * 1e3)}
        self.key = hashlib.sha256(s.to_bytes(256, "big")).digest()
        self.nonce = os.urandom(12)
        self.counter = 1
        self.keys += 1
        self.rekey_t = time.monotonic()

    def telemetry(self):
        """a quiet log: one of the device's own readings to encrypt instead, a different kind each time"""
        d = self.dev
        self.reading += 1
        stamp = time.strftime("%H:%M:%S")
        kind = ("sensors", "proc", "net", "exec", "mem", "tcp", "power")[self.reading % 7]
        if kind == "sensors":
            t = d.temps()
            return (f"{stamp} sensors: cpu={d.cpu[0] if d.cpu else 0:.1f}% "
                    + " ".join(f"{n.replace(' ', '_')}={v}C" for n, v in t)
                    + f" fan={'/'.join(str(x) for x in d.fans()) or '?'}rpm gpu=[{d.gpu()}]")
        if kind == "proc" and d.procs:
            c, pid, comm, ppid, rss, state, threads, uid = max(d.procs)
            return (f"{stamp} sched: top={comm}[{pid}] cpu={c:.1f}% rss={human(rss)} threads={threads} "
                    f"state={state} ppid={ppid} tasks={len(d.procs)} ctxt={kilo(d.ctxt)}/s")
        if kind == "net":
            return (f"{stamp} {d.wifi or 'net'}: ssid={d.ssid or '?'} signal={d.signal or '?'}% ip={d.ip or '?'} "
                    f"gw={d.gateway or '?'} rx={rate(d.rx)} tx={rate(d.tx)} total={human(d.rx_total)}/{human(d.tx_total)}")
        if kind == "exec" and d.events:
            st, k, pid, comm, extra, cmd, _, n = d.events[-1]
            return (f"{stamp} execsnoop: {'exec' if k == '+' else 'exit'} {comm}[{pid}] {extra}"
                    + (f" argv={cmd}" if cmd else "") + (f" x{n}" if n > 1 else ""))
        if kind == "tcp" and d.conns:
            st, la, lp, ra, rp, owner = d.conns[self.reading // 7 % len(d.conns)]
            return (f"{stamp} tcp: {st} {la}:{lp} -> {ra}:{rp} owner={owner} "
                    f"estab={d.est} listen={len(d.listen)}")
        if kind == "power" and (b := d.battery()):
            return (f"{stamp} power: bat={b['cap']}% {b['status']} {b['w']:+.1f}W {b['v']:.2f}V "
                    f"ac={'on' if b['ac'] else 'off'} profile={d.profile or '?'} cycles={b['cycles']}")
        (used, total), (su, st) = d.mem, d.swap
        return (f"{stamp} vm: mem={human(used)}/{human(total)} zram={human(su)}/{human(st)} "
                f"forks={d.forks:.1f}/s irq={kilo(d.intr)}/s running={d.running}")

    def tick(self, now):
        if now - self._last > 1:   # back after a pause (rotate showed another view): no stale rate
            self._pow_t = self._rate_t = now
            self._rate_n = 0
        self._last = now
        if now - self.rekey_t >= REKEY_SECONDS:
            self.rekey()
        j = self.journal
        if not self.preloaded:   # once journalctl has caught up: the recent log, encrypted already
            if j.count < 24 and now - self._born < 1.5:
                self._work(now)
                return
            for t, unit, msg in list(j.lines)[-60:]:
                if self._new(unit, msg):
                    self._encrypt(f"{t} {unit}: {msg}", now - 60)
            self.seen, self.preloaded = j.count, True
        if j.count > self.seen:
            for t, unit, msg in list(j.lines)[-min(j.count - self.seen, len(j.lines)):]:
                if self._new(unit, msg):
                    self.queue.append(f"{t} {unit}: {msg}")
            self.seen = j.count
        cur = self.entries[-1] if self.entries else None
        if not self.queue and (cur is None or now >= cur["t"] + cur["dur"] + 0.6):
            self.queue.append(self.telemetry())   # always something being decrypted
        if self.queue and (cur is None or now >= cur["t"] + cur["dur"] + 0.15):
            self._encrypt(self.queue.popleft(), now, fast=len(self.queue) > 6)
        self._work(now)

    def _new(self, unit, msg):
        if (unit, msg) in self.recent:
            return False
        self.recent.append((unit, msg))
        return True

    def _encrypt(self, text, now, fast=False):
        text = "".join(c if 32 <= ord(c) < 127 else "?" for c in text)[:220]
        pt = text.encode()
        ctr = self.counter
        ct = chacha20(self.key, self.nonce, ctr, pt)
        ks, state, rounds = chacha20_block(self.key, ctr, self.nonce, trace=True)
        self.counter += (len(pt) + 63) // 64
        self.n += 1
        self.total += len(ct)
        self.wire.extend(ct)
        self.entries.append({"n": self.n, "ctr": ctr, "pt": text, "ct": ct, "ks": ks, "state": state,
                             "rounds": rounds, "t": now, "dur": (0.9 + len(text) / 80) * (0.4 if fast else 1),
                             "ok": chacha20(self.key, self.nonce, ctr, ct) == pt})

    def _work(self, now):
        """the proof of work: SHA-256 of the block header and a counting nonce"""
        n = min(int((now - self._pow_t) * POW_RATE), POW_RATE // 2)   # no catching up after a pause
        if n <= 0:
            return
        self._pow_t = now
        sha, head, base, d, done = hashlib.sha256, self.header, self.pnonce, b"", n
        for i in range(n):
            d = sha(head + (base + i).to_bytes(8, "little")).digest()
            if d[0] == 0:                 # 8 zero bits or more
                z = 256 - int.from_bytes(d, "big").bit_length()
                self.best = max(self.best, z)
                if z >= SHARE_BITS:
                    self.hashes.append((time.strftime("%H:%M:%S"), base + i, d.hex(), z))
                if z >= POW_BITS:
                    self.found.append((time.strftime("%H:%M:%S"), base + i, d.hex(), z))
                    last = self.entries[-1]["ct"] if self.entries else os.urandom(32)
                    self.header, self.pnonce, self.best, done = sha(head + last).digest(), 0, 0, i + 1
                    break
        else:
            self.pnonce = base + n
        self.trying = (base + done - 1, d.hex(), 256 - int.from_bytes(d, "big").bit_length())
        self._rate_n += done
        if now - self._rate_t >= 1:
            self.rate = self._rate_n / (now - self._rate_t)
            self._rate_t, self._rate_n = now, 0


def scramble(text, t0, dur, now, source=None):
    """text that decrypts left to right: settled characters, the newest lit, the rest still
    flickering (through the real ciphertext's hex digits when source is given)"""
    k = len(text) if dur <= 0 else int(max(0.0, min(1.0, (now - t0) / dur)) * len(text))
    if k >= len(text):
        return [(text, N)]
    frame = int(now * 12)
    if source:
        tail = "".join(HEXDIGITS[(source[j % len(source)] >> 4) if (frame + j) % 2 else (source[j % len(source)] & 15)]
                       for j in range(k, len(text)))
    else:
        tail = "".join(random.choice(GLITCH) for _ in range(k, len(text)))
    return [(text[:max(0, k - 3)], N), (text[max(0, k - 3):k], T), (tail, F)]


def wrap_hex(h, width, lines):
    chunks = [h[i:i + width] for i in range(0, len(h), width)] or [""]
    if len(chunks) > lines:
        chunks = chunks[:lines]
        chunks[-1] = chunks[-1][:-1] + "…"
    return chunks


def kex_panel(lab, w, now):
    k, hexw = lab.kex, w - 4 - 7
    p = Panel("kex", w, "diffie-hellman · RFC 3526 group 14")
    p.line((f"{'p':<7}", A), ("2048-bit safe prime · g = 2", N))
    for chunk in wrap_hex(f"{MODP2048:x}", hexw, 2):
        p.line(("       ", N), (chunk, L))
    a = f"{k['a']:064x}"
    p.line((f"{'a':<7}", A), (a[:6] + "·" * max(3, w - 4 - 7 - 10 - 19) + a[-4:], N), ("  private, 256-bit", L))
    for i, (name, key, ms, lines) in enumerate((("A=g^a", "A", k["ms"][0], 3), ("B=g^b", "B", k["ms"][1], 3),
                                                 ("s=B^a", "s", k["ms"][2], 2))):
        p.line((f"{name:<7}", A), (f"{k[key].bit_length()} bits", L), (f"   pow() {ms:.2f} ms", L))
        for j, chunk in enumerate(wrap_hex(f"{k[key]:0512x}", hexw, lines)):
            p.line(("       ", N), *scramble(chunk, lab.rekey_t + 0.1 * (i * 3 + j), 0.6, now))
    p.line((f"{'check':<7}", A), ("A^b mod p == B^a mod p  ", L),
           ("match ✓" if k["ok"] else "MISMATCH", A if k["ok"] else H))
    for j, chunk in enumerate(wrap_hex(lab.key.hex(), hexw, 2)):
        p.line((f"{'key' if not j else '':<7}", A), *scramble(chunk, lab.rekey_t + 0.9 + 0.1 * j, 0.6, now))
    p.line(("       ", N), (f"sha256(s) · key #{lab.keys} · rekey in {max(0, REKEY_SECONDS - int(now - lab.rekey_t))}s", L))
    return p


def chacha_panel(lab, w, now):
    e = lab.entries[-1] if lab.entries else None
    if not e:
        p = Panel("chacha20", w, "RFC 8439")
        p.line(("waiting for data …", L))
        return p
    r = min(20, int(max(0.0, (now - e["t"]) / e["dur"]) * 20))
    kind = "input" if r == 0 else "done" if r == 20 else "column round" if r % 2 else "diagonal round"
    p = Panel("chacha20", w, f"block ctr {e['ctr']} · round {r:>2}/20 · {kind}")
    names = ("const", "key", "key", "ctr nonce")
    p.line(("state in", L))
    for row in range(4):
        p.line((f"{names[row]:<11}", L), (" ".join(f"{v:08x}" for v in e["state"][row * 4:row * 4 + 4]), N))
    p.line((f"after round {r}", L))
    for row in range(4):
        p.line((" " * 11, N), (" ".join(f"{v:08x}" for v in e["rounds"][r][row * 4:row * 4 + 4]),
                               T if 0 < r < 20 else A))
    p.line(("keystream", L), ("  = round 20 + state in" if r == 20 else "  after round 20", L))
    for row in range(4):
        chunk = e["ks"][row * 16:row * 16 + 16]
        p.line((" " * 11, N), (" ".join(chunk[i:i + 2].hex() for i in range(0, 16, 2)), A if r == 20 else E))
    return p


def stream_panel(lab, w, h, now):
    p, inner = Panel("decrypt", w, f"chacha20 · {lab.n} messages · {human(lab.total)} · newest last"), w - 4
    for e in list(lab.entries)[-max(0, (h - 2) // 2):]:
        done = now >= e["t"] + e["dur"]
        p.line((f"#{e['n']:05d} ", L if done else A), (f"ctr {e['ctr']:<6}", L),
               (e["ct"].hex()[:max(0, inner - 17)], E if done else F))
        text = e["pt"][:inner - 4]
        if done:
            p.line(("  ✓ " if e["ok"] else "  ✗ ", A if e["ok"] else H), (text, N))
        else:
            p.line(("  ▸ ", T), *scramble(text, e["t"], e["dur"], now, e["ct"]))
    return p.rows(h)


def pow_panel(lab, w, h):
    p, inner = Panel("sha256", w, f"proof of work · target {POW_BITS} zero bits"), w - 4
    p.line(("rate ", L), (f"{lab.rate:,.0f} H/s", V), ("   nonce ", L), (f"{lab.pnonce:,}", V),
           ("   best ", L), (f"{lab.best} bits", V))
    p.line(("block ", L), (lab.header.hex()[:inner - 6], N))
    nonce, hx, z = lab.trying
    p.line(("try   ", L), (f"{nonce:<9}", V), (hx[:max(0, inner - 15)], F))
    p.line("")
    found = list(lab.found)[-6:]
    rows = max(0, h - 7 - (len(found) + 1 if found else 0))
    if rows:
        p.line((f"hashes with {SHARE_BITS}+ leading zero bits", L))
    for stamp, nonce, hx, z in (list(lab.hashes)[-(rows - 1):] if rows > 1 else []):
        lead = len(hx) - len(hx.lstrip("0"))
        p.line((f"{stamp} ", L), (f"{nonce:>9} ", L), (hx[:lead], H if z >= POW_BITS else T),
               (hx[lead:max(lead, inner - 20)], V))
    if found:
        p.line(("blocks found", T))
        for stamp, nonce, hx, z in found:
            p.line((f"{stamp} ", L), ("nonce ", L), (f"{nonce:<10}", V), (hx[:20] + "… ", A), (f"{z} bits", T))
    return p.rows(h)


def wire_panel(lab, w, h):
    p, inner = Panel("wire", w, "ciphertext as it leaves the cipher · hex"), w - 4
    per = max(8, (inner - 10) // 3)
    data = bytes(lab.wire)
    first = max(0, len(data) - max(0, h - 2) * per)
    first -= first % per
    base = lab.total - len(data)
    for i in range(first, len(data), per):
        p.line((f"{base + i:08x}  ", L), (" ".join(f"{b:02x}" for b in data[i:i + per]), A if i + per >= len(data) else L))
    return p.rows(h)


def cipher_hud(lab):
    d = lab.dev
    t, (used, total), fans = d.temps(), d.mem, d.fans()
    left = [("cipher", "ChaCha20 · RFC 8439"), ("kex", "DH modp2048 · RFC 3526"),
            ("key", lab.key.hex()[:20] + "…"), ("nonce", lab.nonce.hex()),
            ("counter", f"{lab.counter} · key #{lab.keys}"),
            ("work", f"sha256 · {lab.rate:,.0f} H/s · {len(lab.found)} found")]
    right = [("cpu", f"{d.cpu[0] if d.cpu else 0:.1f}% · {sum(d.freq) / len(d.freq) if d.freq else 0:.2f} GHz"),
             ("temp", f"{t[0][1]}°C package" if t else "—"),
             ("fan", "/".join(str(x) for x in fans) + " rpm" if fans else "—"),
             ("memory", f"{human(used)} / {human(total)}"),
             ("net", f"↓ {rate(d.rx)}   ↑ {rate(d.tx)}"),
             ("entropy", f"{read('/proc/sys/kernel/random/entropy_avail', '?')} bits")]
    return [hud_row(*x) for x in left], [hud_row(*x) for x in right]


# ---- the session view: a terminal session, typed out and run for real ----------------
# A Linux lesson as a terminal session. Each command is typed key by key (with the odd
# typo), then really run, as the user, niced, with a time limit; its real output prints, and
# a "learn" card says what the command and its flags do and the idea behind it. Commands
# only read: none asks for a password, sends network traffic or reads PCI config space
# (lspci would wake the NVIDIA GPU). An item is "# comment" or (command, what, why).
ACTS = (
    ("recon", "recon: who am i, where am i", (
        ("whoami && id", "whoami prints your user name; id adds your user ID (uid), group ID and groups. && runs the second command only if the first worked.",
         "Linux checks permissions by these numbers, not by names. Being in the wheel group is what lets you use sudo on Fedora."),
        ("uname -srmo", "uname describes the running kernel: name (-s), release (-r), machine type (-m) and operating system (-o).",
         "x86_64 means 64-bit Intel/AMD. The release is also the name of this kernel's driver folder in /lib/modules."),
        ("pstree -psT $$", "pstree draws processes as a tree: -p adds PIDs, -s shows the parents of one process, -T hides threads. $$ is this shell's PID.",
         "Every process is started by another one, all the way up to systemd, PID 1: the first program the kernel runs."),
        ("ip -br addr", "ip addr lists the network interfaces and their addresses; -br (brief) gives one line each.",
         "lo is the loopback, reachable only from this machine. In an address like 10.0.0.5/24, /24 says the first 24 bits name the network, the rest the host."),
        ("ip route", "ip route prints the routing table: which way packets for each network go.",
         "'default via' is the gateway: the router that gets every packet that is not for the local network."),
        ("iw dev {wifi} link | head -8", "iw talks to the Wi-Fi driver; link shows the access point you are on. | head -8 keeps the first 8 lines.",
         "Signal is in dBm and closer to 0 is better: -40 is excellent, -67 is fine, -80 is barely usable."),
        ("ss -tlnp | head -10", "ss shows sockets: -t TCP, -l listening, -n numbers instead of names, -p the process that owns each one.",
         "A listening socket is a door into this machine. Doors on 127.0.0.1 open only from inside; doors on 0.0.0.0 open to the network too."),
        ("ss -tnp state established | head -10", "The same tool, now only the connections that are open (state established).",
         "Peer port 443 is HTTPS. Your side gets a random high port for each connection, so many can be open at once."),
    )),
    ("files", "everything is a file: /proc, /sys and /dev", (
        ("ls -C /proc | head -4", "ls lists a folder; -C prints in columns. /proc is not stored on any disk: the kernel makes it up as you read it.",
         "Each number is a running process, named by its PID. The words are files of kernel information."),
        ("grep -E 'Name|State|PPid|Uid|Threads|VmRSS' /proc/self/status", "grep -E keeps the lines that match any of these words. /proc/self always means whoever reads it: here, grep itself.",
         "State, parent PID (PPid), user, threads and memory in use (VmRSS): this is where ps and top get their facts."),
        ("ls -l /proc/self/fd", "fd holds a process's open files as numbered links. This is ls looking at itself.",
         "0 is standard input, 1 standard output, 2 standard error: every program gets these three. Here they lead to /dev/null and pipes."),
        ("cat {bat}/capacity", "cat prints a file. /sys is the kernel's live view of the hardware; this file is the battery's charge in percent.",
         "Some /sys files can be written, by root: that is how brightness, fan modes and charge limits get changed."),
        ("cat /sys/class/thermal/thermal_zone0/temp", "A temperature sensor, in thousandths of a degree Celsius.",
         "The kernel avoids decimals: 50000 means 50.000 °C. Tools like sensors just divide by 1000."),
        ("ls -l /dev/null /dev/zero /dev/urandom /dev/{disk}", "Devices are files in /dev. The first letter is the type: c for a character device, b for a block device (a disk).",
         "Where a file would show its size, a device shows two numbers: its driver (major) and which device of that driver (minor)."),
        ("head -c 16 /dev/urandom | xxd", "head -c 16 takes 16 bytes and xxd shows them as hex. /dev/urandom is the kernel's random number generator.",
         "Encryption keys come from here. /dev/zero gives endless zero bytes; /dev/null swallows whatever is written to it."),
    )),
    ("perms", "permissions: who may read, write and run", (
        ("ls -l /etc/passwd /etc/shadow /usr/bin/passwd", "ls -l shows each file's mode, owner, group, size and date.",
         "The mode is rwx for the owner, the group, then everyone else. /etc/shadow holds the password hashes and is open to no one but root. The s in passwd is setuid: it runs as its owner, root."),
        ("stat -c '%A %a %U:%G %n' /etc/passwd /etc/shadow /tmp ~", "stat -c prints chosen fields: the mode as letters (%A) and as an octal number (%a), then owner:group and name.",
         "In octal r=4, w=2, x=1, so 644 is rw-r--r--. The t on /tmp is the sticky bit: anyone may create files there, but only delete their own."),
        ("cat /etc/shadow", "Trying to read the password hashes as a normal user…",
         "…and the kernel refuses. This error is the permission system doing its job."),
        ("umask", "umask is the set of permissions taken away from every new file you create.",
         "0022 removes write for group and others, so new files come out as 644 and new folders as 755."),
        ("ls -ld ~ /root", "-d shows the folders themselves rather than what is inside them.",
         "Your home is drwx------: only you can go in. /root, root's home, is closed to you."),
        ("id -Gn", "id -Gn lists the groups you are in, by name.",
         "A group grants its rights on every file it owns. input, for example, lets you read keyboard and gamepad devices directly."),
    )),
    ("procs", "who is busy on this machine", (
        ("uptime", "uptime: the time, how long since boot, users logged in, and the load average over 1, 5 and 15 minutes.",
         "Load counts the processes running or waiting for a CPU. Below the number of CPU threads ({cores} here) there is room to spare."),
        ("ps -eo pid,user,%cpu,%mem,comm --sort=-%cpu | head -12", "ps lists processes: -e every one, -o picks the columns, --sort=-%cpu puts the busiest first.",
         "ps averages %CPU over each process's whole life; top and btop show what is busy right now."),
        ("free -h", "free shows memory and swap; -h makes the numbers human-readable.",
         "buff/cache is file data kept in spare RAM and handed back the moment programs need it, so 'available' is the honest number."),
        ("vmstat 1 4", "vmstat reports system activity: every 1 second, 4 times.",
         "r: waiting for a CPU · si/so: swap in/out · in: interrupts · cs: context switches · us/sy/id: user, kernel and idle CPU %."),
        ("sleep 60 & p=$!; ps -o pid,stat,comm -p $p; kill -STOP $p; sleep 0.2; ps -o pid,stat,comm -p $p; kill -CONT $p; kill $p; wait $p 2>/dev/null; echo exit status $?",
         "& runs sleep in the background and $! is its PID. kill -STOP freezes it, -CONT thaws it, and plain kill asks it to quit.",
         "STAT S is sleeping, T is stopped. Exit status 143 = 128 + 15: ended by signal 15, TERM, the one kill sends by default."),
        ("cat /proc/loadavg", "The same load numbers, read straight from the kernel.",
         "Then running/total tasks and the last PID handed out. uptime is only a reader for this file."),
    )),
    ("pipes", "pipes: small tools joined with |", (
        ("cut -d: -f1,7 /etc/passwd | head -6", "cut splits each line at : (-d:) and keeps fields 1 and 7: the user name and the login shell.",
         "/etc/passwd lists every account. A nologin shell marks a system account that a service runs as; nobody logs in as it."),
        ("awk -F: '$3 >= 1000 {print $1, $3, $6, $7}' /etc/passwd", "awk is a little language for columns: -F: splits at :, then it prints name, uid, home and shell wherever the uid ($3) is 1000 or more.",
         "Accounts for people start at uid 1000. nobody (65534) is the one exception."),
        ("ps -eo comm= | sort | uniq -c | sort -rn | head -8", "Program names → sort → uniq -c counts repeats → sort -rn puts the biggest first → head keeps 8.",
         "Small tools that each do one thing, joined by pipes: the core Unix idea."),
        ("grep -c ^processor /proc/cpuinfo", "grep -c counts the matching lines; ^ means 'at the start of a line'.",
         "The kernel lists one 'processor' for every CPU thread it can run work on."),
        ("journalctl -b -q | wc -l", "journalctl -b prints the log since this boot; wc -l counts its lines.",
         "Everything services and the kernel report goes into this one journal."),
        ("echo 'hello linux' | tr a-z A-Z | rev", "echo prints text, tr a-z A-Z turns lowercase into capitals, rev reverses each line.",
         "Data flows left to right through a pipe, and each tool changes it a little."),
        ("echo $PATH | tr : '\\n'", "$PATH is the list of folders the shell searches for commands; tr puts each one on its own line.",
         "Type ls and the shell tries these folders in order until it finds a file called ls."),
        ("type ls cd", "type tells you what a name means to the shell.",
         "ls is a program on disk. cd is built into the shell: a separate program could not change the shell's own folder."),
    )),
    ("kernel", "the kernel: boot line, modules, settings", (
        ("cat /proc/cmdline", "The options the bootloader handed the kernel when it started.",
         "root= names the disk to start from, ro mounts it read-only at first, and quiet hides the boot messages."),
        ("lsmod | head -8", "lsmod lists the loaded kernel modules (drivers): their size and how many things use each.",
         "Modules load when hardware or a feature needs them, so the kernel itself stays small."),
        ("modinfo -F description iwlwifi", "modinfo describes a module; -F picks one field.",
         "Every module carries its own description, license, author and options."),
        ("sysctl vm.swappiness kernel.pid_max", "sysctl reads kernel settings: the same values as the files under /proc/sys.",
         "swappiness (0-200) is how readily the kernel swaps; pid_max is the highest PID before the numbers start over."),
        ("ls -C /lib/modules/$(uname -r)/kernel", "$(...) runs a command and puts its output in its place: here, the kernel release.",
         "Every driver this kernel can load lives below this folder, sorted by kind."),
    )),
    ("boot", "systemd: how this machine starts", (
        ("systemctl get-default", "The target systemd starts the system up to.",
         "graphical.target ends at a login screen; multi-user.target would stop at a text console."),
        ("systemd-analyze", "How long the last boot took: firmware, bootloader, kernel, initrd and userspace.",
         "The initrd is a small temporary system in RAM whose one job is to find and mount the real root filesystem."),
        ("systemd-analyze blame | grep service | head -8", "blame lists what took longest to start; grep keeps only the services.",
         "Services start in parallel, so one slow service does not add its whole time to the boot."),
        ("systemctl list-units --type=service --state=running --no-pager | head -12", "Every service running right now.",
         "A unit is anything systemd manages: services, timers, mounts, sockets, even devices."),
        ("systemctl status NetworkManager --no-pager | head -9", "status describes one service: enabled or not, running since when, its main PID and tasks.",
         "enabled means it starts at boot. The path after Loaded is the unit file that defines it."),
    )),
    ("pkgs", "packages: where every file came from", (
        ("rpm -qf /usr/bin/ls", "rpm -qf asks which package a file came from.",
         "Fedora installs software as RPM packages: dnf downloads them, rpm keeps the record of every file."),
        ("rpm -qa | wc -l", "-qa lists every installed package; wc -l counts them.",
         "Each one is versioned and signed, and can be updated or removed cleanly."),
        ("rpm -qi bash | head -8", "-qi prints a package's details: version, release, install date, size and license.",
         "fc44 in the release means it was built for Fedora 44."),
        ("rpm -ql coreutils | grep /bin/ | head -8", "-ql lists the files a package installed.",
         "coreutils is where ls, cp, cat and most of the basic commands come from."),
        ("rpm -V bash && echo 'bash: every file matches its package'", "rpm -V checks the installed files against the checksums recorded in the package.",
         "Silence means nothing has changed since install: a quick way to spot a damaged or tampered file."),
    )),
    ("crypto", "crypto: real keys, real ciphertext", (
        ("openssl rand -hex 32", "openssl rand makes random bytes; -hex 32 prints 32 of them as hex: a 256-bit key.",
         "There are 2^256 possible keys. Trying them all would take far longer than the age of the universe."),
        ("echo -n hello | sha256sum", "sha256sum computes a SHA-256 hash: a 256-bit fingerprint of its input. -n leaves off the newline.",
         "A hash only goes one way: nothing turns it back into 'hello'."),
        ("echo -n Hello | sha256sum", "The same, with one capital letter.",
         "A completely different hash. That is why hashes are used to check downloads and to store passwords."),
        ("openssl genpkey -algorithm ed25519 | openssl pkey -pubout", "Make an Ed25519 key pair and print only its public half.",
         "The private key signs; the public key, safe to share, lets anyone check the signature. SSH keys work this way."),
        ('uptime -p | openssl enc -aes-256-cbc -pbkdf2 -a -A -k "$USER"', "Encrypt the uptime with AES-256 and a password (-k); -a -A writes the result as one line of base64.",
         "pbkdf2 stretches the password into a key, and a random salt makes every run's ciphertext different."),
        ('echo {last} | openssl enc -d -aes-256-cbc -pbkdf2 -a -A -k "$USER"', "-d decrypts: the same cipher and password turn that ciphertext back into the text.",
         "Symmetric encryption: one secret both locks and unlocks."),
        ("sha256sum /etc/hostname /etc/os-release /etc/passwd", "sha256sum fingerprints files.",
         "Download pages publish these, so you can check a file arrived unchanged."),
    )),
    ("binary", "take a program apart", (
        ("cd /usr/bin", "cd changes the current folder; the prompt now shows /usr/bin.",
         "This is where programs live. The shell finds them by searching the folders in $PATH."),
        ("file ls", "file works out what a file is from its contents, not its name.",
         "ELF is the Linux format for programs. Dynamically linked means it loads shared libraries when it starts."),
        ("xxd -l 64 ls", "xxd shows bytes as hex; -l 64 stops after 64 of them.",
         "Every Linux program starts with 7f 45 4c 46: the byte 0x7f, then the letters E L F."),
        ("readelf -h ls | head -12", "readelf -h decodes that ELF header.",
         "It names the CPU the program is for, and its entry point: the address where it starts running."),
        ("ldd ls", "ldd lists the shared libraries a program needs.",
         "libc is the C library nearly every program uses; ld-linux is the loader that puts them all in place."),
        ("objdump -d --no-show-raw-insn -j .text true | head -20", "objdump -d disassembles: the machine code of the true program, as CPU instructions.",
         "mov copies data, call jumps into a function, push and pop use the stack. This is all a CPU understands."),
        ("cd ~", "~ is short for your home folder.", "Without a folder, cd goes home too."),
    )),
    ("logs", "what has this machine been saying", (
        ("journalctl -p warning -n 8 --no-pager -o short", "journalctl reads the system log: -p warning shows warnings and worse, -n 8 the last 8.",
         "Log priorities run from 0 (emergency) to 7 (debug); warning is 4."),
        ("journalctl -k -n 6 --no-pager -o short", "-k shows only the kernel's messages: what dmesg shows.",
         "Drivers report hardware events here: Wi-Fi, USB, the GPU."),
        ("systemctl --failed --no-pager", "Lists units that failed to start or crashed.",
         "0 loaded units listed means everything is healthy."),
        ("systemctl list-timers --no-pager | head -7", "Timers are systemd's scheduled jobs, like cron's.",
         "NEXT is when each one runs again, LAST when it last ran."),
        ("git -C ~/dotfiles log --oneline -6", "git log --oneline shows recent commits, one line each; -C runs git in that folder.",
         "Each line is a saved snapshot of these config files, newest first."),
    )),
    ("hw", "hardware", (
        ("lscpu | head -14", "lscpu sums up the processor: architecture, CPU threads, model, caches.",
         "CPU(s) counts the threads the kernel can use; a core with hyper-threading counts twice."),
        ("sensors | head -18", "sensors prints every hardware monitor the kernel knows: temperatures, fans, voltages.",
         "It reads the same /sys/class/hwmon files the bar does."),
        "# the nvidia gpu sleeps; reading its power state does not wake it",
        ("cat {nvidia}/power/runtime_status", "The GPU's power state, from /sys: suspended means it is powered down.",
         "Runtime power management switches idle devices off and back on when needed. Tools like nvidia-smi would wake it."),
        ("cat {bat}/uevent | head -12", "uevent holds every battery value in one file.",
         "Values are in millionths (µV, µA, µAh or µWh) so they stay whole numbers."),
        ("lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS", "lsblk lists block devices: disks, their partitions, and where each is mounted.",
         "zram0 is swap kept compressed in RAM, with no disk involved."),
        ("df -h / /home", "df shows how full each filesystem is.",
         "When / and /home show the same device, they share one filesystem (on Fedora, Btrfs subvolumes)."),
    )),
)
ANSI = re.compile(r"\x1b(\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)|.)")
ERROR = re.compile(r"Permission denied|No such file|not found|cannot|[Ee]rror|failed")
NEIGHBOURS = "qwertyuiopasdfghjklzxcvbnm"
BUILTINS = {"cd", "echo", "type", "umask", "wait", "kill"}


def stop_child(p):
    """journalctl alone; a session command with its whole pipeline (its own process group)"""
    try:
        if getattr(p, "group", False):
            os.killpg(p.pid, signal.SIGTERM)
        else:
            p.terminate()
    except (ProcessLookupError, PermissionError):
        pass


def usable(item, dev):
    """the item with this machine's names filled in, or None when a tool or device is missing"""
    cmd, what, why = (item, None, None) if isinstance(item, str) else item
    names = {"{wifi}": dev.wifi, "{nvidia}": dev.nvidia, "{bat}": dev.bat, "{disk}": dev.disk_name,
             "{cores}": str(dev.ncpu)}
    for key, value in names.items():
        if key in cmd + (what or "") + (why or ""):
            if not value:
                return None
            cmd, what, why = (x.replace(key, value) if x else x for x in (cmd, what, why))
    if not cmd.startswith("#"):
        for part in re.split(r"&&|\|\||\||;|&", re.sub(r"'[^']*'|\"[^\"]*\"", "''", cmd)):   # quotes aside
            word = part.split()[0] if part.split() else ""
            if word and "=" not in word and word not in BUILTINS and not shutil.which(word):
                return None
    return cmd, what, why


class Session:
    """the typing, running and printing; tick() moves it on, rows() draws it"""

    def __init__(self, dev, act=None, prefill=20):
        self.dev, self.home = dev, os.path.expanduser("~")
        self.cwd = self.home
        self.acts = [(name, [x for x in (usable(i, dev) for i in ("# " + note,) + items) if x])
                     for name, note, items in ACTS]
        self.act = random.randrange(len(self.acts)) if act is None else act % len(self.acts)
        self.step = 0
        self.lines = collections.deque(maxlen=400)   # (is_prompt, segments)
        self.typed, self.last, self.cols, self.rows_n = "", "", 160, 45
        self.proc, self.out, self.card = None, collections.deque(), None
        self.phase, self.item = "think", self._next()
        self.t = self._last = time.monotonic()
        self.wait, self.keys, self.ki, self.run_t, self.reveal_t, self.printed = 0.6, [], 0, 0.0, 0.0, 0
        self._prefill(prefill)

    @property
    def cmd(self):
        return self.item[0]

    def _next(self):
        name, items = self.acts[self.act]
        if self.step >= len(items):
            self.act, self.step = (self.act + 1) % len(self.acts), 0
            return "clear", None, None
        self.step += 1
        return items[self.step - 1]

    def _show_card(self):
        cmd, what, why = self.item
        if what:
            self.card = (cmd.split()[0], what, why)
        elif cmd == "clear":
            self.card = None

    def _prefill(self, lines):
        """open on a session already under way: the act's first commands, run now for real"""
        while len(self.lines) < lines and not self.cmd.startswith(("clear", "vmstat", "sleep")) and self.step > 0:
            cmd = self.cmd.replace("{last}", self.last)
            self._show_card()
            self.lines.append((True, self.prompt() + [(cmd, L if cmd.startswith("#") else V)]))
            self.printed = 0
            if cmd.split()[0] == "cd":
                self.cwd = os.path.normpath(os.path.join(self.cwd, os.path.expanduser(cmd.split()[1])))
            elif not cmd.startswith("#"):
                try:
                    r = subprocess.run(["/usr/bin/bash", "--norc", "--noprofile", "-c", cmd], cwd=self.cwd,
                                       env=self._env(), stdin=subprocess.DEVNULL, capture_output=True,
                                       text=True, errors="replace", timeout=3)
                    for line in (r.stdout + r.stderr).splitlines():
                        self._print(line)
                except (OSError, subprocess.TimeoutExpired):
                    pass
            self.item = self._next()

    def _env(self):
        return dict(os.environ, COLUMNS=str(self.cols), LINES=str(self.rows_n), TERM="dumb", NO_COLOR="1",
                    SYSTEMD_COLORS="0", SYSTEMD_PAGER="", PAGER="cat")

    def prompt(self):
        path = "~" + self.cwd[len(self.home):] if self.cwd.startswith(self.home) else self.cwd
        return [(f"{self.dev.user}@{self.dev.host.split('.')[0]}", T), (":", N), (path, A), ("$ ", N)]

    def _plan(self, cmd):
        """the keystrokes: (seconds from now, text to add, characters to delete)"""
        keys, t = [], random.uniform(0.2, 0.5)
        parts = cmd.split("{last}")
        for i, part in enumerate(parts):
            typo = len(part) > 8 and not cmd.startswith("#") and random.random() < 0.18
            at = random.randrange(3, len(part) - 2) if typo else -1
            for j, c in enumerate(part):
                if j == at and part[j].isalpha():
                    t += random.uniform(0.04, 0.09)
                    keys.append((t, random.choice(NEIGHBOURS), 0))
                    t += random.uniform(0.25, 0.45)
                    keys.append((t, "", 1))   # backspace
                t += min(0.14, max(0.02, random.gauss(0.05, 0.02)))
                if j and part[j - 1] in " |" and random.random() < 0.4:
                    t += random.uniform(0.05, 0.18)
                if random.random() < 0.02:
                    t += random.uniform(0.3, 0.6)   # a moment's thought
                keys.append((t, c, 0))
            if i < len(parts) - 1:   # the earlier output, pasted in one go
                t += random.uniform(0.3, 0.5)
                keys.append((t, self.last, 0))
        keys.append((t + random.uniform(0.25, 0.5), None, 0))   # enter
        return keys

    def tick(self, now):
        """move on to now; True when what is on screen changed"""
        gap = now - self._last
        if gap > 1:   # back after another view (rotate): carry on where it stopped
            self.t += gap
            self.reveal_t += gap
        self._last, changed = now, False
        if self.phase == "think" and now - self.t >= self.wait:
            self.phase, self.t, self.keys, self.ki = "type", now, self._plan(self.cmd), 0
            self._show_card()
            changed = True
        if self.phase == "type":
            while self.ki < len(self.keys) and now - self.t >= self.keys[self.ki][0]:
                _, c, d = self.keys[self.ki]
                self.ki += 1
                changed = True
                if c is None:
                    self._enter(now)
                    break
                self.typed = (self.typed[:-d] if d else self.typed) + c
        if self.phase == "run":
            while self.out and now >= self.reveal_t:
                line = self.out.popleft()
                if line is None:   # the command ended
                    self.proc = None
                    self._think(now, self.printed)
                    return True
                self._print(line)
                changed = True
                self.reveal_t = now + 0.012
            if self.proc and now - self.run_t > 8:
                stop_child(self.proc)
        return changed

    def _think(self, now, printed):
        """the pause before the next command: longer when there is output and a card to read"""
        self.phase, self.t, self.typed = "think", now, ""
        self.wait = random.uniform(0.7, 1.3) + min(3.0, printed * 0.13) + (2.0 if self.item[1] else 0)
        self.item = self._next()

    def _print(self, line):
        line = "".join(ch for ch in ANSI.sub("", line.rstrip("\n")).expandtabs(8) if ch.isprintable())
        if self.printed == 0:
            self.last = line.strip()
        self.printed += 1
        if self.printed <= 60:
            upper = sum(ch.isupper() for ch in line) > max(4, sum(ch.islower() for ch in line))
            self.lines.append((False, [(line, H if ERROR.search(line) else T if self.printed == 1 and upper else N)]))

    def _enter(self, now):
        cmd = self.typed
        self.lines.append((True, self.prompt() + [(cmd, L if cmd.startswith("#") else V)]))
        self.printed = 0
        if cmd == "clear":
            self.lines.clear()
            return self._think(now, 0)
        if cmd.startswith("#") or not cmd.strip():
            return self._think(now, 0)
        if cmd.split()[0] == "cd":
            where = os.path.expanduser(cmd.split(maxsplit=1)[1] if len(cmd.split()) > 1 else "~")
            if os.path.isdir(where):
                self.cwd = os.path.normpath(os.path.join(self.cwd, where))
            return self._think(now, 0)
        try:
            p = subprocess.Popen(["/usr/bin/bash", "--norc", "--noprofile", "-c", cmd], cwd=self.cwd, env=self._env(),
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 text=True, errors="replace", start_new_session=True)
        except OSError as e:
            self._print(f"bash: {e}")
            return self._think(now, 1)
        p.group = True
        CHILDREN.append(p)
        self.proc, self.out, self.phase, self.run_t, self.reveal_t = p, collections.deque(), "run", now, now
        threading.Thread(target=self._read, args=(p, self.out), daemon=True).start()

    @staticmethod
    def _read(p, out):
        for line in p.stdout:
            out.append(line)
        p.wait()
        if p in CHILDREN:
            CHILDREN.remove(p)
        out.append(None)

    def close(self):
        if self.proc:
            stop_child(self.proc)

    def bar(self, w, note=""):
        d = self.dev
        t, fans = d.temps(), d.fans()
        right = (f" cpu {d.cpu[0] if d.cpu else 0:.0f}% │ {t[0][1] if t else '?'}°C │ "
                 f"fan {fans[0] if fans else '?'} │ ↓ {rate(d.rx)} ↑ {rate(d.tx)} │ "
                 f"{time.strftime('%I:%M %p' if d.clock12 else '%H:%M')} ")
        segs = [(" ops ", R)]
        for i, (name, _) in enumerate(self.acts):
            segs.append((f" {i}:{name}{'*' if i == self.act else ' '}", R if i == self.act else B))
        if width_of(segs) + len(note) + len(right) + 1 > w:   # narrow: the act being run only
            segs = [(" ops ", R), (f" {self.act}/{len(self.acts) - 1}:{self.acts[self.act][0]}* ", R)]
        left = width_of(segs) + len(note)
        return fit(segs + [(note, B), (" " * max(1, w - left - len(right)), B), (right, B)], w)

    def card_rows(self, w):
        """the learn card: what this command does, and the idea behind it"""
        if not self.card:
            return []
        name, what, why = self.card
        inner = w - 4
        text = [(x, V) for x in textwrap.wrap(what, inner)[:3]] + [(x, N) for x in textwrap.wrap(why, inner)[:3]]
        title = f" learn · {name} "
        return ([[("╭─", F), (title, T), ("─" * max(0, w - 3 - len(title)) + "╮", F)]]
                + [[("│ ", F), (line.ljust(inner), a), (" │", F)] for line, a in text]
                + [[("╰" + "─" * (w - 2) + "╯", F)]])

    def rows(self, w, h, now, note=""):
        self.cols, self.rows_n = w, h
        card = self.card_rows(w) if h >= 18 and w >= 40 else []
        room = h - 1 - len(card)
        body, cur = [], []
        if self.phase in ("think", "type"):
            blink = self.phase == "type" or int(now * 2) % 2 == 0
            cur = [(True, self.prompt() + [(self.typed, L if self.typed.startswith("#") else V),
                                           ("█" if blink else " ", A)])]
        for is_prompt, segs in reversed(list(self.lines) + cur):
            if is_prompt:   # a long command wraps, as in a terminal
                text = "".join(t for t, _ in segs)
                chunks = [segs] if len(text) <= w else [[(text[i:i + w], V)] for i in range(0, len(text), w)][::-1]
                body.extend(chunks)
            else:
                body.append(segs)
            if len(body) >= room:
                break
        body = body[:room][::-1]
        return body + [[]] * (room - len(body)) + card + [self.bar(w, note)]


# ---- the shutdown screen: restart / power off ------------------------------------------
# What systemd is about to stop, as its console log: your apps' scopes, the session, your
# user services, the system services, mounts and swap, all read from this machine when
# the screen opens. It plays over the exit screen's seconds (Esc still cancels); the real
# stopping is done by systemd right after, behind the boot splash.
class Shutdown:
    def __init__(self, action, dev, seconds):
        self.action, self.dev, self.seconds = action, dev, seconds
        self.t0 = time.monotonic()
        self.entries = self._build()

    @staticmethod
    def _units(user):
        out = run(["systemctl", *(["--user"] if user else []), "list-units", "--type=service", "--state=running",
                   "--no-legend", "--plain", "--no-pager"])
        units = []
        for line in out.splitlines():
            f = line.split(None, 4)
            if len(f) >= 4 and f[0].endswith(".service"):
                units.append((f[0], printable(f[4]) if len(f) > 4 else f[0]))
        return units

    @staticmethod
    def _apps():
        """the scopes your open windows run in (from their cgroups), but not this screen"""
        try:
            clients = json.loads(run(["hyprctl", "-j", "clients"]) or "[]")
        except ValueError:
            clients = []
        seen, apps = set(), []
        for c in clients:
            if str(c.get("class", "")).startswith("hyprset"):
                continue
            unit = read(f"/proc/{c.get('pid')}/cgroup").strip().rsplit("/", 1)[-1]
            if unit.endswith(".scope") and not unit.startswith("session-") and unit not in seen:
                seen.add(unit)
                apps.append((unit, printable(read(f"/proc/{c.get('pid')}/comm").strip() or unit)))
        return apps

    @staticmethod
    def _mounts():
        keep = {"btrfs", "ext4", "ext3", "xfs", "vfat", "exfat", "ntfs3", "fuseblk", "f2fs"}
        points = [f[1].replace("\\040", " ") for f in (l.split() for l in read("/proc/mounts").splitlines())
                  if len(f) > 2 and f[2] in keep and f[1] != "/"]
        unit = lambda p: p.strip("/").replace("-", "\\x2d").replace("/", "-").replace(" ", "\\x20") + ".mount"
        return [(unit(p), p) for p in sorted(set(points), key=lambda p: -p.count("/"))]

    def _build(self):
        d, uid = self.dev, os.getuid()
        sid = os.environ.get("XDG_SESSION_ID", "1")
        e = []
        ok = lambda verb, unit, desc: e.append(("ok", f"{verb} ", unit, f" - {desc}." if desc else "."))
        go = lambda verb, unit, desc: e.append(("go", f"{verb} ", unit, f" - {desc}..." if desc else "..."))
        target = lambda unit, desc: e.append(("ok", "Stopped target ", unit, f" - {desc}."))

        def batch(units, start="Stopping", done="Stopped", size=4):
            for i in range(0, len(units), size):
                group = units[i:i + size]
                for u, desc in group:
                    go(start, u, desc)
                for u, desc in random.sample(group, len(group)):
                    ok(done, u, desc)

        batch(self._apps() + [(f"session-{sid}.scope", f"Session {sid} of User {d.user}")])
        go("Stopping", f"user@{uid}.service", f"User Manager for UID {uid}")
        target("graphical-session.target", "Current graphical user session")
        batch(self._units(True))
        target("default.target", "Main User Target")
        ok("Stopped", f"user@{uid}.service", f"User Manager for UID {uid}")
        go("Stopping", f"user-runtime-dir@{uid}.service", f"User Runtime Directory /run/user/{uid}")
        ok("Unmounted", f"run-user-{uid}.mount", f"/run/user/{uid}")
        ok("Stopped", f"user-runtime-dir@{uid}.service", f"User Runtime Directory /run/user/{uid}")
        ok("Removed slice", f"user-{uid}.slice", f"User Slice of UID {uid}")
        for unit, desc in (("graphical.target", "Graphical Interface"), ("multi-user.target", "Multi-User System"),
                           ("timers.target", "Timer Units")):
            target(unit, desc)
        batch(self._units(False))
        for unit, desc in (("network.target", "Network"), ("network-pre.target", "Preparation for Network"),
                           ("basic.target", "Basic System"), ("sockets.target", "Socket Units"),
                           ("local-fs.target", "Local File Systems")):
            target(unit, desc)
        batch(self._mounts(), "Unmounting", "Unmounted", 2)
        for line in read("/proc/swaps").splitlines()[1:]:
            dev = line.split()[0] if line.split() else ""
            if dev:
                unit = dev.strip("/").replace("/", "-") + ".swap"
                desc = f"Compressed Swap on {dev}" if "zram" in dev else dev
                go("Deactivating swap", unit, desc)
                ok("Deactivated swap", unit, desc)
        reboot = self.action == "reboot"
        for unit, desc in (("umount.target", "Unmount All Filesystems"), ("shutdown.target", "System Shutdown"),
                           ("final.target", "Late Shutdown Services")):
            e.append(("ok", "Reached target ", unit, f" - {desc}."))
        ok("Finished", "systemd-reboot.service" if reboot else "systemd-poweroff.service",
           "System Reboot" if reboot else "System Power Off")
        e.append(("ok", "Reached target ", "reboot.target" if reboot else "poweroff.target",
                  " - System Reboot." if reboot else " - System Power Off."))
        tail = ["Syncing filesystems and block devices.", "Sending SIGTERM to remaining processes...",
                "Sending SIGKILL to remaining processes...", "Unmounting file systems.",
                "All filesystems unmounted.", "Deactivating swaps.", "All swaps deactivated.",
                "Detaching loop devices.", "All loop devices detached.", "Detaching DM devices.",
                "All DM devices detached.", "Rebooting." if reboot else "Powering off."]
        body = len(e)
        e += [("kmsg", "systemd-shutdown[1]: ", m, "") for m in tail]
        e.append(("kmsg", "reboot: ", "Restarting system" if reboot else "Power down", ""))
        # when each line shows: the units over most of the time, the last steps at the end
        self.at = [0.1 + 0.72 * i / max(1, body) + random.uniform(-0.004, 0.004) for i in range(body)]
        self.at += [0.84 + 0.13 * i / max(1, len(e) - body) + random.uniform(0, 0.008) for i in range(len(e) - body)]
        return e

    def rows(self, w, h, banner):
        x = (time.monotonic() - self.t0) / self.seconds
        cmd = f"systemctl {'reboot' if self.action == 'reboot' else 'poweroff'}"
        typed = cmd[:int(min(1.0, x / 0.08) * len(cmd))]
        up = float(read("/proc/uptime", "0").split()[0])
        lines = [[(f"{self.dev.user}@{self.dev.host.split('.')[0]}", T), (":", N), ("~", A), ("$ ", N),
                  (typed, V), ("█" if x < 0.1 else "", A)]]
        for (kind, verb, unit, rest), at in zip(self.entries, self.at):
            if at > x:
                break
            if kind == "ok":
                lines.append([("[", N), ("  OK  ", A), ("] ", N), (verb, N), (unit, V), (rest, N)])
            elif kind == "go":
                lines.append([("         ", N), (verb, N), (unit, V), (rest, N)])
            else:
                stamp = up - (x - at) * self.seconds   # the uptime when this line came
                lines.append([(f"[{stamp:12.6f}] ", L), (verb, L), (unit, T if verb == "reboot: " else N)])
        body = lines[-(h - 2):] if h > 2 else []
        bar = banner or []
        return body + [[]] * (h - 2 - len(body)) + [[], fit(bar, w)]


def printable(s):
    return "".join(ch for ch in s if ch.isprintable())


# ---- views --------------------------------------------------------------------------
def view_dashboard(f, dev, journal, banner=None, cmd="./sysdash --live"):
    if banner:
        f.add(*fit(banner, f.w))
    prompt(f, dev, cmd)
    f.add("")
    header(f, dev)
    f.add("")
    w, room = f.w, f.left()
    if w >= 120:
        three = w >= 180
        n = 3 if three else 2
        cw = (w - (n - 1)) // n
        widths = [cw] * (n - 1) + [w - (n - 1) * (cw + 1)]
        a = [cpu_panel(dev, cw), mem_panel(dev, cw), sensor_panel(dev, cw), power_panel(dev, cw)]
        ph = min(room - 9, max(sum(len(p.rows()) for p in a) + 5, int(room * 0.55)))
        cols = [stack(ph, a, lambda h: irq_panel(dev, cw, h)),
                stack(ph, [net_panel(dev, cw), disk_panel(dev, cw)], lambda h: proc_panel(dev, cw, h).rows(h))]
        if three:
            c = widths[2]
            cols.append(stack(ph, [xxd_panel(dev, c, 12)], lambda h: events_panel(dev, c, h)))
        f.extend(columns(cols, widths))
        bottom = f.left()
        side_w = widths[-1] if three else (min(70, w // 3) if w >= 150 else 0)
        if side_w:
            lw = w - side_w - 1
            right = conns_panel(dev, side_w, bottom) if three else events_panel(dev, side_w, bottom)
            f.extend(columns([journal_panel(journal, lw, bottom), right], [lw, side_w]))
        else:
            f.extend(journal_panel(journal, w, bottom))
    else:   # one column: whole panels only, in this order, while 5 rows stay for the log
        for p in (cpu_panel(dev, w), mem_panel(dev, w), power_panel(dev, w), net_panel(dev, w),
                  sensor_panel(dev, w), disk_panel(dev, w)):
            rows = p.rows()
            if len(rows) <= f.left() - 5:
                f.extend(rows)
        ph = min(14, f.left() - 5)
        if ph >= 5:
            f.extend(proc_panel(dev, w, ph).rows(ph))
        f.extend(journal_panel(journal, w, f.left()))


def view_tree(f, dev, journal, note=""):
    prompt(f, dev, "pstree -p --live" + note)
    status_strip(f, dev)
    f.extend(tree_panel(dev, f.w, f.left()))


def view_log(f, dev, journal, note=""):
    prompt(f, dev, "journalctl -f" + note)
    status_strip(f, dev)
    f.extend(journal_panel(journal, f.w, f.left()))


def view_cipher(f, dev, journal, lab, note=""):
    now = time.monotonic()
    lab.tick(now)
    prompt(f, dev, "./sysdash --cipher chacha20 --kex modp2048 --pow sha256" + note)
    f.add("")
    since = now - lab.rekey_t
    # after a rekey the word settles out of noise; otherwise a short glitch burst every 4 s
    word, odds = (("REKEYING", max(0.0, 1 - since / 1.2)) if since < 1.5 else
                  ("DECRYPTING", 0.3 if now % 4 < 0.25 else 0.0))
    word = "".join(random.choice(BANNER_GLYPHS) if c != " " and random.random() < odds else c for c in word)
    beside(f, big(word), *cipher_hud(lab))
    f.center(f"{lab.n} messages · {human(lab.total)} encrypted · keystream block {lab.counter} · "
             f"{lab.pnonce:,} hashes on this block", L)
    f.add("")
    w, room = f.w, f.left()
    wire_h = 8 if room >= 30 else 0
    colh = room - wire_h
    if w >= 180:
        lw = rw = 66
        cw = w - lw - rw - 2
        f.extend(columns([stack(colh, [kex_panel(lab, lw, now), chacha_panel(lab, lw, now)]),
                          stream_panel(lab, cw, colh, now), pow_panel(lab, rw, colh)], [lw, cw, rw]))
    elif w >= 120:
        lw = 62
        f.extend(columns([stack(colh, [kex_panel(lab, lw, now), chacha_panel(lab, lw, now)]),
                          stream_panel(lab, w - lw - 1, colh, now)], [lw, w - lw - 1]))
    else:
        f.extend(stream_panel(lab, w, colh, now))
    if wire_h:
        f.extend(wire_panel(lab, w, f.left()))


def current(view):
    """the view on screen now (rotate moves through ROTATION)"""
    return ROTATION[int(time.time() // ROTATE_SECONDS) % len(ROTATION)] if view == "rotate" else view


def view_intro(f, dev, t, shown):
    """the command typing itself, then a boot-log line for each device found; the
    timestamps are the real seconds since start at which each line appeared"""
    cmd = "./sysdash --probe --live"
    typed = cmd[:int(min(1.0, t / TYPE_SECONDS) * len(cmd))]
    f.add((f"{dev.user}@{dev.host}", T), (":", L), ("~", A), ("$ ", L), (typed, V), ("█", A))
    if t < TYPE_SECONDS:
        return
    f.add("")
    probes = dev.probes()
    k = 1 + int((t - TYPE_SECONDS) / max(0.1, INTRO_SECONDS - TYPE_SECONDS - 0.15) * len(probes))
    for i, (ok, label, detail) in enumerate(probes[:k]):
        stamp = shown.setdefault(i, t)
        room = min(f.w, 120) - 50 - 13          # 50: stamp, name and label; 13: dots and status
        detail = detail if len(detail) <= room else detail[:max(0, room - 1)] + "…"
        dots = max(2, min(f.w, 120) - 50 - len(detail) - 11)
        f.add((f"[{stamp:12.6f}] ", L), ("sysdash: ", A), (f"{label:<26}", N), (detail + " ", L), ("." * dots, F),
              (" [ ", F), (" OK " if ok else " -- ", A if ok else L), (" ]", F))


def exit_banner(action, left, seconds):
    text = f" >>> exec {EXEC.get(action, action)} in {max(0.0, left):.1f}s  ::  [esc] abort "
    width = 24
    n = int(round(max(0.0, left) / seconds * width))
    return [(text, R), ("  ", N), ("▰" * n, A), ("▱" * (width - n), E)]


def compose(view, w, h, dev, journal, banner=None, action=None, lab=None, sess=None, shut=None):
    f = Frame(w, h)
    if view == "rotate":
        name = current(view)
        note = (f"   # view {ROTATION.index(name) + 1}/{len(ROTATION)}, "
                f"next in {ROTATE_SECONDS - int(time.time()) % ROTATE_SECONDS}s")
        if name == "dashboard":
            view_dashboard(f, dev, journal, cmd="./sysdash --live" + note)
        elif name == "session":
            return sess.rows(w, h, time.monotonic(), f"   view {ROTATION.index(name) + 1}/{len(ROTATION)} · "
                             f"next in {ROTATE_SECONDS - int(time.time()) % ROTATE_SECONDS}s")
        elif name == "cipher":
            view_cipher(f, dev, journal, lab, note)
        else:
            {"tree": view_tree, "log": view_log}[name](f, dev, journal, note)
    elif view == "cipher":
        view_cipher(f, dev, journal, lab)
    elif view == "session":
        return sess.rows(w, h, time.monotonic())
    elif view == "exit" and shut:   # restart / power off: the shutdown log
        return shut.rows(w, h, banner)
    elif view == "exit":
        view_dashboard(f, dev, journal, banner=banner, cmd=f"./sysdash --exit {action}")
    elif view == "intro":
        view_intro(f, dev, 99, {})
    else:
        {"dashboard": view_dashboard, "tree": view_tree, "log": view_log}[view](f, dev, journal)
    return f.rows[:h]


# ---- running -----------------------------------------------------------------------
def attributes(theme):
    """curses attributes for each role: theme colours when the terminal has them"""
    plain = {N: curses.A_NORMAL, V: curses.A_BOLD, L: curses.A_DIM, A: curses.A_NORMAL, T: curses.A_BOLD,
             F: curses.A_DIM, H: curses.A_BOLD, E: curses.A_DIM, R: curses.A_REVERSE | curses.A_BOLD, K: curses.A_BOLD,
             B: curses.A_REVERSE}
    if not curses.has_colors() or curses.COLORS < 256:
        return plain
    s = Theme.SLOTS
    pairs = {A: (s["accent"], -1), T: (s["accent"], -1), K: (s["accent"], -1), F: (s["frame"], -1),
             L: (s["muted"], -1), H: (s["hot"], -1), E: (s["empty"], -1), R: (s["bg"], s["accent"]),
             B: (s["fg"], s["frame"])}
    out = {N: curses.A_NORMAL, V: curses.A_BOLD}
    for n, (role, (fg, bg)) in enumerate(pairs.items(), 1):
        curses.init_pair(n, fg, bg)
        out[role] = curses.color_pair(n) | (curses.A_BOLD if role in (T, K, H, R) else 0)
    return out


def emit(s):
    sys.stdout.write(s)
    sys.stdout.flush()


def draw(scr, rows, attrs):
    h, w = scr.getmaxyx()
    scr.erase()
    for y, row in enumerate(rows[:h]):
        x = 0
        for text, attr in row:
            room = w - x - (1 if y == h - 1 else 0)
            if room <= 0:
                break
            if text:
                try:
                    scr.addnstr(y, x, text, room, attrs[attr])
                except curses.error:
                    pass
            x += len(text)
    scr.refresh()


def screen(scr, view, exit_args):
    curses.curs_set(0)
    try:
        curses.use_default_colors()
    except curses.error:
        pass
    theme = Theme()
    emit(theme.osc())
    attrs = attributes(theme)
    scr.timeout(50)
    exiting = view == "exit"
    if not exiting:   # report every mouse movement, so moving the mouse over it closes it too
        curses.mousemask(curses.ALL_MOUSE_EVENTS | curses.REPORT_MOUSE_POSITION)
        emit("\033[?1003h")
    dev, journal = Device(), Journal()
    start = theme_t = time.monotonic()
    last = start - 0.75   # the second reading after 0.25 s: rates need two, and the exit screen lasts 2 s
    dev.sample()
    result, fresh, shown_sec = "go", True, None
    intro, before, pending, pending_t = {}, None, None, 0.0
    lab, frame_t = (CipherLab(dev, journal) if view in ("cipher", "rotate") else None), 0.0
    sess, blink, font = (Session(dev) if view in ("session", "rotate") else None), None, DEFAULT_FONT
    shut = Shutdown(exit_args[0], dev, exit_args[1]) if exiting and exit_args[0] in ("reboot", "poweroff") else None
    try:
        while True:
            now = time.monotonic()
            banner = None
            if exiting:
                action, seconds, _ = exit_args
                left = seconds - (now - start)
                if left <= 0:
                    break
                banner = exit_banner(action, left, seconds)
            if now - last >= 1:
                dev.sample()
                last, fresh = now, True
            if now - theme_t >= 2:   # a new wallpaper or theme: recolour at once
                theme_t = now
                if theme.changed():
                    theme.load()
                    emit(theme.osc())
                    fresh = True
            h, w = scr.getmaxyx()
            sec = int(time.time())
            if view == "rotate" and os.environ.get("KITTY_LISTEN_ON"):
                want = SESSION_FONT if current(view) == "session" else DEFAULT_FONT
                if want != font:   # rotate: the session reads in a bigger font
                    threading.Thread(target=run, args=(["kitten", "@", "set-font-size", str(want)],),
                                     daemon=True).start()
                font = want
            if not exiting and view != "session" and now - start < INTRO_SECONDS:
                f = Frame(w, h)
                view_intro(f, dev, now - start, intro)
                draw(scr, f.rows, attrs)
            elif sess is not None and current(view) == "session":
                b = int(now * 2)
                if sess.tick(now) or fresh or b != blink:
                    draw(scr, compose(view, w, h, dev, journal, sess=sess), attrs)
                    blink, fresh, before, pending = b, False, None, None
            elif lab is not None and current(view) == "cipher":
                if now - frame_t >= FRAME_SECONDS:
                    draw(scr, compose(view, w, h, dev, journal, lab=lab), attrs)
                    frame_t, before, pending = now, None, None
            elif fresh or exiting or sec != shown_sec:
                rows = compose("exit" if exiting else view, w, h, dev, journal, banner,
                               exit_args[0] if exiting else None, shut=shut)
                texts = ["".join(t for t, _ in r) for r in rows]
                if before and not exiting:   # changed values scramble first, then settle
                    draw(scr, glitch(rows, before), attrs)
                    pending, pending_t = rows, now + GLITCH_SECONDS
                else:
                    draw(scr, rows, attrs)
                before, fresh, shown_sec = texts, False, sec
            elif pending is not None and now >= pending_t:
                draw(scr, pending, attrs)
                pending = None
            ch = scr.getch()
            if ch == curses.KEY_RESIZE:
                fresh = True
            if ch == -1 or ch == curses.KEY_RESIZE:
                continue
            if exiting:
                if ch == 27:
                    result = "cancel"
                    break
            elif now - start > 1.0:   # the first second: input from opening the window
                break
    finally:
        journal.close()
        if sess:
            sess.close()
        if not exiting:
            emit("\033[?1003l")
        emit(theme.osc_reset())
    if exiting:
        with open(exit_args[2], "w") as fh:
            fh.write(result + "\n")


def snapshot(view, size):
    w, h = (int(x) for x in size.lower().split("x"))
    dev, journal = Device(), Journal()
    dev.sample()
    time.sleep(0.3)
    dev.sample()
    time.sleep(2.1)
    dev.sample()
    banner = exit_banner("poweroff", 1.4, 2) if view in ("exit", "shutdown") else None
    if view == "shutdown":   # the shutdown log, SYSDASH_AT of the way through (default 0.7)
        shut = Shutdown(os.environ.get("SYSDASH_ACTION", "poweroff"), dev, 3)
        shut.t0 -= float(os.environ.get("SYSDASH_AT", "0.7")) * 3
        for row in shut.rows(w, h, exit_banner(shut.action, 3 * (1 - float(os.environ.get("SYSDASH_AT", "0.7"))), 3)):
            print("".join(t for t, _ in row)[:w].rstrip())
        journal.close()
        return
    lab = CipherLab(dev, journal) if view in ("cipher", "rotate") else None
    act = os.environ.get("SYSDASH_ACT")
    sess = Session(dev, int(act) if act else None) if view in ("session", "rotate") else None
    if sess:   # run it on a quick clock (the commands run for real) for SYSDASH_SECONDS
        t0 = time.monotonic()
        for i in range(int(float(os.environ.get("SYSDASH_SECONDS", "20")) / 0.05)):
            sess.cols, sess.rows_n = w, h
            sess.tick(t0 + i * 0.05)
            time.sleep(0.004 if sess.phase != "run" else 0.02)
        rows = sess.rows(w, h, t0 + i * 0.05)
        sess.close()
        if view == "session":
            for row in rows:
                print("".join(t for t, _ in row)[:w].rstrip())
            journal.close()
            return
    if lab:   # let it encrypt a few messages and hash for a while, frame by frame
        for _ in range(int(os.environ.get("SYSDASH_TICKS", "30"))):
            lab.tick(time.monotonic())
            time.sleep(FRAME_SECONDS)
    for row in compose(view, w, h, dev, journal, banner, "poweroff", lab, sess):
        print("".join(t for t, _ in row)[:w].rstrip())
    journal.close()


def theme_cmd(argv):
    t = Theme()
    if not argv:
        print(hexs(t.roles["bg"]), hexs(t.roles["fg"]))
    elif argv == ["roles"]:
        for k, v in t.roles.items():
            print(f"{k:<7}{hexs(v)}  contrast {contrast(v, t.roles['bg']):.1f}")
    elif len(argv) == 2 and argv[0] == "btop":
        t.btop(argv[1])
    else:
        sys.exit(__doc__)


def hangup(*_):
    """the window closed (Screensaver.sh stop): the terminal is gone, so there is nothing
    to restore on it, and writing there would fail; stop journalctl and leave at once"""
    for p in list(CHILDREN):
        stop_child(p)
    os._exit(0)


def main(argv):
    os.environ.setdefault("ESCDELAY", "25")
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    signal.signal(signal.SIGHUP, hangup)
    views = ("dashboard", "session", "cipher", "tree", "log", "rotate")
    if len(argv) == 3 and argv[0] == "snapshot" and argv[1] in (*views, "exit", "intro", "shutdown"):
        snapshot(argv[1], argv[2])
    elif argv == ["selftest"]:
        sys.exit(0 if selftest() else 1)
    elif argv[:1] == ["theme"]:
        theme_cmd(argv[1:])
    elif len(argv) == 4 and argv[0] == "exit":
        curses.wrapper(screen, "exit", (argv[1], float(argv[2]), argv[3]))
    elif len(argv) == 1 and argv[0] in views:
        curses.wrapper(screen, argv[0], None)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
