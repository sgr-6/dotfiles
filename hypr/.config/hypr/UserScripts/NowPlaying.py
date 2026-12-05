#!/usr/bin/env python3
"""Waybar slot for the music widget.

Waybar can only draw text, so the real widget (pixel ribbon visualiser and
smoothly scrolling title, modelled on GNOME's Now Playing Card) is drawn by
Quickshell (~/.config/quickshell/musiccard) right on top of this slot.
This script only tells Waybar how wide the slot is: full width while any
player has a track (playing or paused), and a narrow "idle" slot for the
resting visualiser when nothing is playing.
"""
import json, signal, subprocess, sys, time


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
    while True:
        line = json.dumps({"text": " ", "class": "open"} if has_track()
                          else {"text": " ", "class": "idle"})
        if line != last:
            print(line, flush=True)
            last = line
        time.sleep(1)


if __name__ == "__main__":
    main()
