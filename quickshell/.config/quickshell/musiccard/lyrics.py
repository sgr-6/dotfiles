#!/usr/bin/env python3
"""Lyrics for the music card (~/.config/quickshell/musiccard).

  lyrics.py get <title> <artist> <album> <seconds>   -> one line of JSON
  lyrics.py offset <title> <artist> <seconds-offset> -> saves the sync offset

Sources, in order: LRCLIB (open, often time-synced), then YouTube Music's own
lyrics through its anonymous web API. Only the track title, artist, album and
length are sent; no cookies, account or player data. Results, including "none
found", are cached in ~/.cache/musiccard/lyrics so each song is looked up once.

Output: {"source": "LRCLIB"|"YTM"|"", "synced": bool, "offset": float,
         "lines": [{"t": seconds or -1, "s": "text"}, ...]}
"""
import hashlib
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request

CACHE = os.path.join(os.environ.get("XDG_CACHE_HOME", os.path.expanduser("~/.cache")),
                     "musiccard", "lyrics")
MISS_TTL = 3 * 24 * 3600          # look again for "none found" after 3 days
TIMEOUT = 8
UA = "musiccard-lyrics/1.0"

# ---------------------------------------------------------------- helpers

NOISE = re.compile(
    r"\s*[\(\[][^\)\]]*(official|video|audio|lyric|visuali[sz]er|remaster|"
    r"mv|m/v|hd|4k|explicit|clean|live at)[^\)\]]*[\)\]]", re.I)


def clean_title(t):
    t = NOISE.sub("", t)
    t = re.sub(r"\s+-\s+(topic)$", "", t, flags=re.I)
    return t.strip()


def clean_artist(a):
    a = re.sub(r"\s+-\s+topic$", "", a, flags=re.I)
    # "A, B & C" -> first credited artist is enough for matching
    return re.split(r"\s*(?:,|&| feat\.? | ft\.? | x |•)\s*", a, maxsplit=1)[0].strip()


def key_for(title, artist):
    raw = (clean_artist(artist).lower() + "\n" + clean_title(title).lower()).encode()
    return hashlib.sha1(raw).hexdigest()


def http(url, data=None, headers=None):
    h = {"User-Agent": UA, "Accept": "application/json"}
    h.update(headers or {})
    body = json.dumps(data).encode() if data is not None else None
    if body is not None:
        h["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=h)
    with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
        return json.loads(r.read().decode())


TS = re.compile(r"\[(\d+):(\d+(?:\.\d+)?)\]")


def parse_lrc(text):
    out = []
    for raw in text.splitlines():
        stamps = TS.findall(raw)
        if not stamps:
            continue
        s = TS.sub("", raw).strip()
        for m, sec in stamps:
            out.append({"t": round(int(m) * 60 + float(sec), 2), "s": s})
    out.sort(key=lambda x: x["t"])
    return out


def plain_lines(text):
    return [{"t": -1, "s": l.strip()} for l in text.strip().splitlines()]


# ---------------------------------------------------------------- LRCLIB

def lrclib(title, artist, album, dur):
    base = "https://lrclib.net/api/"
    t, a = clean_title(title), clean_artist(artist)
    cands = []
    q = {"track_name": t, "artist_name": a}
    if album:
        q["album_name"] = album
    if dur > 0:
        q["duration"] = str(int(round(dur)))
    try:
        cands.append(http(base + "get?" + urllib.parse.urlencode(q)))
    except Exception:
        pass
    if not cands or not (cands[0].get("syncedLyrics") or cands[0].get("plainLyrics")):
        try:
            res = http(base + "search?" + urllib.parse.urlencode({"track_name": t, "artist_name": a}))
            if dur > 0:   # closest length first, ignore clearly different recordings
                res = [r for r in res if abs((r.get("duration") or dur) - dur) <= 8]
                res.sort(key=lambda r: abs((r.get("duration") or dur) - dur))
            cands = res
        except Exception:
            cands = []
    plain = None
    for c in cands:
        if c.get("instrumental"):
            return {"source": "LRCLIB", "synced": False, "lines": [{"t": -1, "s": "♪ Instrumental ♪"}]}
        if c.get("syncedLyrics"):
            lines = parse_lrc(c["syncedLyrics"])
            if lines:
                return {"source": "LRCLIB", "synced": True, "lines": lines}
        if c.get("plainLyrics") and plain is None:
            plain = {"source": "LRCLIB", "synced": False, "lines": plain_lines(c["plainLyrics"])}
    return plain


# ---------------------------------------------------------------- YouTube Music

YTM = "https://music.youtube.com/youtubei/v1/"
WEB = {"client": {"clientName": "WEB_REMIX", "clientVersion": "1.20241127.01.00",
                  "hl": "en", "gl": "US"}}
ANDROID = {"client": {"clientName": "ANDROID_MUSIC", "clientVersion": "7.21.50",
                      "androidSdkVersion": 30, "hl": "en", "gl": "US"}}
SONGS = "EgWKAQIIAWoMEA4QChADEAQQCRAF"   # search filter: songs only


def walk(o, key):
    """Yield every value stored under `key` anywhere in a JSON tree."""
    stack = [o]
    while stack:
        x = stack.pop()
        if isinstance(x, dict):
            for k, v in x.items():
                if k == key:
                    yield v
                stack.append(v)
        elif isinstance(x, list):
            stack.extend(reversed(x))


def ytm(title, artist, album, dur):
    q = clean_title(title) + " " + clean_artist(artist)
    res = http(YTM + "search?prettyPrint=false", {"context": WEB, "query": q, "params": SONGS})
    vid = next((v for v in walk(res, "videoId")), None)
    if not vid:
        return None
    nxt = http(YTM + "next?prettyPrint=false", {"context": WEB, "videoId": vid})
    browse = None
    for ep in walk(nxt, "browseEndpoint"):
        bid = ep.get("browseId", "")
        if bid.startswith("MPLY"):
            browse = bid
            break
    if not browse:
        return None
    # The Android app gets time-stamped lyrics when YouTube Music has them.
    try:
        r = http(YTM + "browse?prettyPrint=false", {"context": ANDROID, "browseId": browse},
                 {"User-Agent": "com.google.android.apps.youtube.music/7.21.50 (Linux; U; Android 11) gzip"})
        for tl in walk(r, "timedLyricsData"):
            lines = [{"t": round(int(x["cueRange"]["startTimeMilliseconds"]) / 1000, 2),
                      "s": x.get("lyricLine", "").strip()} for x in tl if "cueRange" in x]
            if lines:
                return {"source": "YTM", "synced": True, "lines": lines}
    except Exception:
        pass
    r = http(YTM + "browse?prettyPrint=false", {"context": WEB, "browseId": browse})
    for shelf in walk(r, "musicDescriptionShelfRenderer"):
        runs = shelf.get("description", {}).get("runs", [])
        text = "".join(x.get("text", "") for x in runs)
        if text.strip():
            return {"source": "YTM", "synced": False, "lines": plain_lines(text)}
    return None


# ---------------------------------------------------------------- main

def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return None


def save(path, obj):
    os.makedirs(CACHE, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, ensure_ascii=False)
    os.replace(tmp, path)


def get(title, artist, album, dur):
    path = os.path.join(CACHE, key_for(title, artist) + ".json")
    hit = load(path)
    if hit and (hit.get("lines") or time.time() - hit.get("at", 0) < MISS_TTL):
        return hit
    found = None
    for src in (lrclib, ytm):
        try:
            found = src(title, artist, album, dur)
        except Exception:
            found = None
        if found and found.get("lines"):
            break
    out = found or {"source": "", "synced": False, "lines": []}
    out["offset"] = (hit or {}).get("offset", 0.0)
    out["at"] = int(time.time())
    if found or not hit:
        save(path, out)
    return out


def main():
    a = sys.argv[1:]
    if len(a) == 5 and a[0] == "get":
        try:
            dur = float(a[4])
        except ValueError:
            dur = 0.0
        out = get(a[1], a[2], a[3], dur)
        out["key"] = key_for(a[1], a[2])
        print(json.dumps(out, ensure_ascii=False))
    elif len(a) == 4 and a[0] == "offset":
        path = os.path.join(CACHE, key_for(a[1], a[2]) + ".json")
        hit = load(path)
        if hit is not None:
            hit["offset"] = round(float(a[3]), 2)
            save(path, hit)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
