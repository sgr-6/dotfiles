#!/usr/bin/env python3
"""Waybar slot for the music widget.

Waybar can only draw text, so the real widget (pixel ribbon visualiser and
smoothly scrolling title, modelled on GNOME's Now Playing Card) is drawn by
Quickshell (~/.config/quickshell/musiccard) right on top of this slot.
This script only tells Waybar how wide the slot is:
  - "lyrics": wide, while Quickshell shows the sung lyric line in the bar
    (it creates $XDG_RUNTIME_DIR/musiccard-lyrics-wide then);
  - "open":   compact, while any player has a track (playing or paused);
  - "idle":   narrow, for the resting visualiser when nothing is playing.
"""
import json, os, signal, subprocess, sys, time

WIDE = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/run/user/%d" % os.getuid()),
                    "musiccard-lyrics-wide")


def has_track():
    try:
        names = subprocess.run(["playerctl", "-l"], capture_output=True,
                               text=True, timeout=2).stdout.split()
    except Exception:
        return False
    for name in names:
        try:
            title = subprocess.run(["playerctl", "-p", name, "metadata", "title"],
                                   capture_output=True, text=True, timeout=2).stdout.strip()
        except Exception:
            continue
        if title:
            return True
    return False


def main():
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    signal.signal(signal.SIGPIPE, lambda *_: sys.exit(0))
    last = None
    track, tick = False, 0
    while True:
        # players once a second; the lyrics flag (a cheap stat) four times a
        # second, so the slot follows the widget's width quickly
        if tick % 4 == 0:
            track = has_track()
        tick += 1
        cls = ("lyrics" if os.path.exists(WIDE) else "open") if track else "idle"
        line = json.dumps({"text": " ", "class": cls})
        if line != last:
            print(line, flush=True)
            last = line
        time.sleep(0.25)


if __name__ == "__main__":
    main()
