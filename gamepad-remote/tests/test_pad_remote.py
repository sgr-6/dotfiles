#!/usr/bin/python3
"""End-to-end test of pad-remote with a fake controller.

Creates a fake Xbox 360 pad through uinput, runs pad-remote against it and
grabs pad-remote's virtual keyboard and mouse (EVIOCGRAB), so none of the
test clicks or keys reach the desktop. Run it capped:

  timeout 90 bash -c 'ulimit -v 1500000; python3 -I tests/test_pad_remote.py'
"""
import os
import select
import signal
import subprocess
import sys
import time

import evdev
from evdev import AbsInfo, UInput, ecodes as e

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", ".local", "bin", "pad-remote")
PAD_NAME = "pad-remote test pad"
failures = []


def check(cond, what):
    print(("ok    " if cond else "FAIL  ") + what, flush=True)
    if not cond:
        failures.append(what)


def fake_pad():
    stick = AbsInfo(value=0, min=-32768, max=32767, fuzz=0, flat=0, resolution=0)
    trig = AbsInfo(value=0, min=0, max=255, fuzz=0, flat=0, resolution=0)
    hat = AbsInfo(value=0, min=-1, max=1, fuzz=0, flat=0, resolution=0)
    caps = {
        e.EV_KEY: [e.BTN_A, e.BTN_B, e.BTN_X, e.BTN_Y, e.BTN_TL, e.BTN_TR,
                   e.BTN_SELECT, e.BTN_START, e.BTN_MODE, e.BTN_THUMBL, e.BTN_THUMBR],
        e.EV_ABS: [(e.ABS_X, stick), (e.ABS_Y, stick), (e.ABS_Z, trig),
                   (e.ABS_RX, stick), (e.ABS_RY, stick), (e.ABS_RZ, trig),
                   (e.ABS_HAT0X, hat), (e.ABS_HAT0Y, hat)],
    }
    return UInput(caps, name=PAD_NAME, vendor=0x045E, product=0x028E,
                  version=0x110, bustype=e.BUS_USB)


class Daemon:
    def __init__(self, desktop):
        env = dict(os.environ, PAD_REMOTE_TAG="test", PAD_REMOTE_NAME=PAD_NAME,
                   PAD_REMOTE_DESKTOP=desktop)
        self.proc = subprocess.Popen(["/usr/bin/python3", "-I", SCRIPT], env=env,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.buf = b""
        self.lines = []
        self.all = []

    def wait_for(self, text, timeout=5.0):
        end = time.time() + timeout
        while True:
            for i, line in enumerate(self.lines):
                if text in line:
                    del self.lines[: i + 1]
                    return True
            left = end - time.time()
            if left <= 0:
                return False
            r, _, _ = select.select([self.proc.stdout], [], [], left)
            if r:
                chunk = os.read(self.proc.stdout.fileno(), 4096)
                if not chunk:
                    return False
                self.buf += chunk
                *done, self.buf = self.buf.split(b"\n")
                for line in done:
                    self.add(line)

    def add(self, line):
        text = line.decode(errors="replace")
        print("      daemon: " + text, flush=True)
        self.lines.append(text)
        self.all.append(text)

    def cpu_ticks(self):
        with open(f"/proc/{self.proc.pid}/stat") as f:
            fields = f.read().rsplit(")", 1)[1].split()
        return int(fields[11]) + int(fields[12])  # utime + stime

    def stop(self):
        self.proc.send_signal(signal.SIGTERM)
        try:
            code = self.proc.wait(3)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            code = None
        for line in (self.buf + self.proc.stdout.read()).split(b"\n"):
            if line:
                self.add(line)
        return code


def grab(name, timeout=5.0):
    end = time.time() + timeout
    while time.time() < end:
        for path in evdev.list_devices():
            try:
                dev = evdev.InputDevice(path)
            except OSError:
                continue
            if dev.name == name:
                dev.grab()  # nothing reaches the compositor
                return dev
            dev.close()
        time.sleep(0.05)
    sys.exit(f"FAIL: {name} did not appear")


class Sink:
    def __init__(self, *devs):
        self.devs = devs

    def drain(self, wait=0.15):
        out = []
        end = time.time() + wait
        while (left := end - time.time()) > 0:
            r, _, _ = select.select(self.devs, [], [], left)
            for dev in r:
                try:
                    out += [(ev.code, ev.value) for ev in dev.read() if ev.type != e.EV_SYN]
                except BlockingIOError:
                    pass
        return out


def send(pad, etype, code, value):
    pad.write(etype, code, value)
    pad.syn()


def tap(pad, sink, button):
    send(pad, e.EV_KEY, button, 1)
    down = sink.drain()
    send(pad, e.EV_KEY, button, 0)
    return down, sink.drain()


def rel_sum(events, code):
    return sum(v for c, v in events if c == code)


def hold_axis(pad, sink, axis, value, seconds):
    send(pad, e.EV_ABS, axis, value)
    events = sink.drain(seconds)
    send(pad, e.EV_ABS, axis, 0)
    return events + sink.drain(0.1)


def main():
    # ---- Hyprland session ---------------------------------------------------
    d = Daemon("Hyprland")
    check(d.wait_for("started"), "daemon starts and creates its devices")
    sink = Sink(grab("pad-remote-test keyboard"), grab("pad-remote-test mouse"))
    pad = fake_pad()
    check(d.wait_for("connected"), "controller plugged in later is picked up")

    simple = [
        (e.BTN_A, e.BTN_LEFT, "A = left click"),
        (e.BTN_B, e.BTN_RIGHT, "B = right click"),
        (e.BTN_X, e.KEY_ENTER, "X = Enter"),
        (e.BTN_TL, e.KEY_VOLUMEDOWN, "LB = volume down"),
        (e.BTN_TR, e.KEY_VOLUMEUP, "RB = volume up"),
        (e.BTN_SELECT, e.KEY_ESC, "View = Esc"),
        (e.BTN_START, e.KEY_PLAYPAUSE, "Menu = play/pause"),
        (e.BTN_THUMBL, e.BTN_MIDDLE, "L3 = middle click"),
        (e.BTN_THUMBR, e.KEY_F, "R3 = F"),
    ]
    for button, out, what in simple:
        down, up = tap(pad, sink, button)
        check(down == [(out, 1)] and up == [(out, 0)], f"{what}  {down} {up}")

    down, up = tap(pad, sink, e.BTN_Y)
    check(down == [(e.KEY_LEFTMETA, 1), (e.KEY_D, 1)] and up == [(e.KEY_D, 0), (e.KEY_LEFTMETA, 0)],
          f"Y in Hyprland = Super+D  {down} {up}")

    send(pad, e.EV_ABS, e.ABS_RZ, 255)
    down = sink.drain()
    send(pad, e.EV_ABS, e.ABS_RZ, 0)
    up = sink.drain()
    check(down == [(e.KEY_LEFTALT, 1), (e.KEY_LEFT, 1)] and up == [(e.KEY_LEFT, 0), (e.KEY_LEFTALT, 0)],
          f"RT = Alt+Left  {down} {up}")
    send(pad, e.EV_ABS, e.ABS_RZ, 100)  # below the press point
    check(sink.drain() == [], "RT pressed lightly does nothing")
    send(pad, e.EV_ABS, e.ABS_RZ, 0)
    sink.drain()

    for axis, value, key, what in [(e.ABS_HAT0X, -1, e.KEY_LEFT, "left"),
                                   (e.ABS_HAT0X, 1, e.KEY_RIGHT, "right"),
                                   (e.ABS_HAT0Y, -1, e.KEY_UP, "up"),
                                   (e.ABS_HAT0Y, 1, e.KEY_DOWN, "down")]:
        send(pad, e.EV_ABS, axis, value)
        down = sink.drain()
        send(pad, e.EV_ABS, axis, 0)
        up = sink.drain()
        check(down == [(key, 1)] and up == [(key, 0)], f"D-pad {what}  {down} {up}")

    ev = hold_axis(pad, sink, e.ABS_X, 32767, 0.5)
    dx, dy = rel_sum(ev, e.REL_X), rel_sum(ev, e.REL_Y)
    check(550 <= dx <= 760 and dy == 0, f"left stick right moves the pointer right (dx={dx}, dy={dy})")
    check(sink.drain(0.2) == [], "pointer stops when the stick is let go")

    ev = hold_axis(pad, sink, e.ABS_Y, -32768, 0.3)
    dy = rel_sum(ev, e.REL_Y)
    check(dy < -300, f"left stick up moves the pointer up (dy={dy})")

    ev = hold_axis(pad, sink, e.ABS_X, 3000, 0.3)
    check(ev == [], f"small stick drift is ignored  {ev[:4]}")

    ev = hold_axis(pad, sink, e.ABS_X, 22000, 0.5)
    half = rel_sum(ev, e.REL_X)
    check(0 < half < dx * 0.45, f"two-thirds tilt is much slower than full tilt (dx={half})")

    send(pad, e.EV_ABS, e.ABS_Z, 255)
    check(sink.drain() == [], "LT alone sends nothing")
    ev = hold_axis(pad, sink, e.ABS_X, 32767, 0.5)
    send(pad, e.EV_ABS, e.ABS_Z, 0)
    slow = rel_sum(ev, e.REL_X)
    check(150 <= slow <= 260, f"LT held: pointer at 0.3x speed (dx={slow})")

    ev = hold_axis(pad, sink, e.ABS_RY, -32768, 0.5)
    hires, notches = rel_sum(ev, e.REL_WHEEL_HI_RES), rel_sum(ev, e.REL_WHEEL)
    check(950 <= hires <= 1300 and 7 <= notches <= 11 and rel_sum(ev, e.REL_HWHEEL_HI_RES) == 0,
          f"right stick up scrolls up smoothly (hi-res={hires}, notches={notches})")
    ev = hold_axis(pad, sink, e.ABS_RY, 32767, 0.3)
    check(rel_sum(ev, e.REL_WHEEL_HI_RES) < 0, "right stick down scrolls down")
    ev = hold_axis(pad, sink, e.ABS_RX, 32767, 0.3)
    check(rel_sum(ev, e.REL_HWHEEL_HI_RES) > 0 and rel_sum(ev, e.REL_WHEEL_HI_RES) == 0,
          "right stick right scrolls sideways only")

    # Guide turns the remote off and on
    send(pad, e.EV_KEY, e.BTN_A, 1)
    sink.drain()
    send(pad, e.EV_KEY, e.BTN_MODE, 1)
    send(pad, e.EV_KEY, e.BTN_MODE, 0)
    check(d.wait_for("remote off"), "Guide turns the remote off")
    check(sink.drain() == [(e.BTN_LEFT, 0)], "a held click is let go when it turns off")
    send(pad, e.EV_KEY, e.BTN_A, 0)
    down, up = tap(pad, sink, e.BTN_A)
    ev = hold_axis(pad, sink, e.ABS_X, 32767, 0.2)
    check(down == up == [] and ev == [], "while off, buttons and sticks do nothing")
    send(pad, e.EV_KEY, e.BTN_MODE, 1)
    send(pad, e.EV_KEY, e.BTN_MODE, 0)
    check(d.wait_for("remote on"), "Guide turns it back on")
    down, up = tap(pad, sink, e.BTN_A)
    check(down == [(e.BTN_LEFT, 1)], "buttons work again")

    # idle CPU with the controller connected
    sink.drain(0.3)
    before = d.cpu_ticks()
    time.sleep(2)
    used = d.cpu_ticks() - before
    check(used <= 1, f"idle with a controller connected: {used} CPU ticks in 2 s")

    # unplug while a button is held, then plug back in
    send(pad, e.EV_KEY, e.BTN_B, 1)
    sink.drain()
    pad.close()
    check(d.wait_for("disconnected"), "unplugging is noticed")
    check(sink.drain() == [(e.BTN_RIGHT, 0)], "a held click is let go on unplug")
    pad = fake_pad()
    check(d.wait_for("connected"), "plugging back in reconnects")
    down, up = tap(pad, sink, e.BTN_A)
    check(down == [(e.BTN_LEFT, 1)], "buttons work after reconnecting")
    check(d.stop() == 0, "stops cleanly on SIGTERM")
    pad.close()

    # ---- GNOME session: Y is Super alone ----------------------------------
    first = d
    d = Daemon("GNOME")
    check(d.wait_for("started"), "daemon starts (GNOME)")
    sink = Sink(grab("pad-remote-test keyboard"), grab("pad-remote-test mouse"))
    pad = fake_pad()
    check(d.wait_for("connected"), "controller found (GNOME)")
    down, up = tap(pad, sink, e.BTN_Y)
    check(down == [(e.KEY_LEFTMETA, 1)] and up == [(e.KEY_LEFTMETA, 0)],
          f"Y in GNOME = Super (overview)  {down} {up}")
    d.stop()
    pad.close()

    leftover = [line for line in first.all + d.all if "Traceback" in line or "Error" in line]
    check(not leftover, "no errors in the daemon output")
    print(f"\n{'PASSED' if not failures else 'FAILED'}: {len(failures)} failure(s)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
