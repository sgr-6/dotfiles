#!/usr/bin/env python3
"""Lyrics for the music card (~/.config/quickshell/musiccard).

  lyrics.py get <title> <artist> <album> <seconds>   -> one line of JSON
  lyrics.py offset <title> <artist> <seconds-offset> -> saves the sync offset

Sources, in order: LRCLIB (open, often time-synced), then YouTube Music's own
lyrics through its anonymous web API. Only the track title, artist, album and
length are sent; no cookies, account or player data. Results, including "none
found", are cached in ~/.cache/musiccard/lyrics so each song is looked up once.

Lines in other scripts come out in English letters (romanized here, not
translated); LRCLIB versions already written that way are preferred.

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

def latin(text):
    """True when most letters are Latin (English letters, accents allowed)."""
    lat = oth = 0
    for ch in text:
        if ch.isalpha():
            if ord(ch) < 0x250:
                lat += 1
            else:
                oth += 1
    return lat >= oth


def lrclib(title, artist, album, dur):
    """Best LRCLIB match, in this order: synced in English letters, synced in
    another script (romanized later), plain in English letters, plain."""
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
    first = cands[0] if cands else {}
    good = first.get("syncedLyrics") and latin(first["syncedLyrics"])
    if not good and not first.get("instrumental"):
        # look wider: the same song is often there in English letters too
        try:
            res = http(base + "search?" + urllib.parse.urlencode({"track_name": t, "artist_name": a}))
            if dur > 0:   # ignore clearly different recordings, closest first
                res = [r for r in res if abs((r.get("duration") or dur) - dur) <= 8]
                res.sort(key=lambda r: abs((r.get("duration") or dur) - dur))
            cands += res
        except Exception:
            pass
    best, rank = None, 0
    for c in cands:
        if c.get("instrumental"):
            return {"source": "LRCLIB", "synced": False, "lines": [{"t": -1, "s": "♪ Instrumental ♪"}]}
        for field, synced in (("syncedLyrics", True), ("plainLyrics", False)):
            text = c.get(field) or ""
            if not text.strip():
                continue
            lines = parse_lrc(text)          # some "plain" entries carry stamps
            if lines:
                synced = True
            elif synced:
                continue
            else:
                lines = plain_lines(text)
            r = (2 if synced else 0) + (1 if latin(text) else 0) + 1
            if r > rank:
                best, rank = {"source": "LRCLIB", "synced": synced, "lines": lines}, r
        if rank == 4:
            break
    return best


# ---------------------------------------------------------------- romanization
# Lyrics in other scripts are written out in English letters, the way people
# type them (Hindi "मुझको इतना" -> "mujhko itna"): no translation, nothing
# sent anywhere. Scripts: Devanagari and the other Indian scripts, Hangul,
# Japanese kana (kanji stay as they are), Cyrillic, Greek.

DEVA_CONS = {
    "क": "k", "ख": "kh", "ग": "g", "घ": "gh", "ङ": "n", "च": "ch", "छ": "chh",
    "ज": "j", "झ": "jh", "ञ": "n", "ट": "t", "ठ": "th", "ड": "d", "ढ": "dh",
    "ण": "n", "त": "t", "थ": "th", "द": "d", "ध": "dh", "न": "n", "ऩ": "n",
    "प": "p", "फ": "ph", "ब": "b", "भ": "bh", "म": "m", "य": "y", "र": "r",
    "ऱ": "r", "ल": "l", "ळ": "l", "ऴ": "l", "व": "v", "श": "sh", "ष": "sh",
    "स": "s", "ह": "h", "क़": "q", "ख़": "kh", "ग़": "g", "ज़": "z", "ड़": "r",
    "ढ़": "rh", "फ़": "f", "य़": "y",
}
DEVA_VOW = {"अ": "a", "आ": "aa", "इ": "i", "ई": "ee", "उ": "u", "ऊ": "oo",
            "ऋ": "ri", "ए": "e", "ऐ": "ai", "ओ": "o", "औ": "au", "ऍ": "e",
            "ऑ": "o", "ऎ": "e", "ऒ": "o"}
DEVA_MATRA = {"ा": "aa", "ि": "i", "ी": "ee", "ु": "u", "ू": "oo", "ृ": "ri",
              "े": "e", "ै": "ai", "ो": "o", "ौ": "au", "ॅ": "e", "ॉ": "o",
              "ॆ": "e", "ॊ": "o"}
NUKTA, VIRAMA = "़", "्"
# common words people spell their own way
DEVA_WORDS = {"है": "hai", "हैं": "hain", "मैं": "main", "में": "mein",
              "नहीं": "nahin", "हूँ": "hoon", "हूं": "hoon", "यह": "yeh",
              "वह": "woh", "कहाँ": "kahaan", "यहाँ": "yahaan", "वहाँ": "wahaan"}
# other Indian scripts share Devanagari's layout, one 128-letter block apart
INDIC = [(0x0980, 0x09FF), (0x0A00, 0x0A7F), (0x0A80, 0x0AFF), (0x0B00, 0x0B7F),
         (0x0B80, 0x0BFF), (0x0C00, 0x0C7F), (0x0C80, 0x0CFF), (0x0D00, 0x0D7F)]


def to_deva(word):
    out = []
    for ch in word:
        o = ord(ch)
        for lo, hi in INDIC:
            if lo <= o <= hi:
                if ch == "ੰ":            # Gurmukhi tippi: nasal
                    ch = "ं"
                elif ch == "ੱ":          # Gurmukhi addak: doubles next letter
                    ch = "ੱ"
                else:
                    ch = chr(o - lo + 0x0900)
                break
        out.append(ch)
    return "".join(out)


def deva_word(w):
    w = to_deva(w)
    if w in DEVA_WORDS:
        return DEVA_WORDS[w]
    # syllables: [consonant text, vowel text, vowel is the inherent 'a']
    syl, i, n = [], 0, len(w)
    double = False
    while i < n:
        ch = w[i]
        if ch == "ੱ":
            double = True
            i += 1
            continue
        if i + 1 < n and w[i + 1] == NUKTA and ch + NUKTA in DEVA_CONS:
            ch, i = ch + NUKTA, i + 1
        if ch in DEVA_CONS:
            c = DEVA_CONS[ch]
            if double:
                c, double = c[0] + c, False
            nx = w[i + 1] if i + 1 < n else ""
            if nx == VIRAMA:
                syl.append([c, "", False]); i += 2; continue
            if nx in DEVA_MATRA:
                syl.append([c, DEVA_MATRA[nx], False]); i += 2; continue
            syl.append([c, "a", True]); i += 1; continue
        if ch in DEVA_VOW:
            v = DEVA_VOW[ch]
            if syl and syl[-1][1]:                   # right after another vowel
                if ch in "एऐ":
                    v = "y" + v                       # bataye, jaaye
                elif ch in "इईउऊ":
                    v = "i" if ch in "इई" else "u"     # parchhaiyaan, koi, aaun
            syl.append(["", v, False]); i += 1; continue
        if ch in "ंँ":
            if syl:
                nxt = w[i + 1] if i + 1 < n else ""
                syl[-1][1] += "m" if nxt and nxt in "पफबभम" else "n"
            i += 1; continue
        if ch == "ः":
            if syl:
                syl[-1][1] += "h"
            i += 1; continue
        if ch == NUKTA:
            i += 1; continue
        syl.append([ch, "", False]); i += 1
    # schwa deletion: the inherent 'a' is silent at the end of a word, and
    # between two sounded syllables (samajhna, not samajhana)
    if len(syl) > 1 and syl[-1][2]:
        syl[-1][1] = ""
    for k in range(len(syl) - 2, 0, -1):
        if syl[k][2] and syl[k - 1][1] and syl[k + 1][0] and syl[k + 1][1]:
            syl[k][1] = ""
    # long vowels: "aa/ee/oo" inside a word, plain at the end (tera, meri, tu)
    last = max((k for k in range(len(syl)) if syl[k][1]), default=-1)
    if last >= 0:
        syl[last][1] = {"aa": "a", "ee": "i", "oo": "u"}.get(syl[last][1], syl[last][1])
    return "".join(c + v for c, v, _ in syl)


HANGUL_L = ["g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj",
            "ch", "k", "t", "p", "h"]
HANGUL_V = ["a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe",
            "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i"]
HANGUL_T = ["", "k", "k", "k", "n", "n", "n", "t", "l", "k", "m", "l", "l", "l", "p",
            "l", "m", "p", "p", "t", "t", "ng", "t", "t", "k", "t", "p", "t"]


def hangul(ch):
    o = ord(ch) - 0xAC00
    return HANGUL_L[o // 588] + HANGUL_V[(o % 588) // 28] + HANGUL_T[o % 28]


KANA = dict(zip(
    "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをんがぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽぁぃぅぇぉゔ",
    "a i u e o ka ki ku ke ko sa shi su se so ta chi tsu te to na ni nu ne no ha hi fu he ho ma mi mu me mo ya yu yo ra ri ru re ro wa wo n ga gi gu ge go za ji zu ze zo da ji zu de do ba bi bu be bo pa pi pu pe po a i u e o vu".split()))
SMALL_Y = {"ゃ": "ya", "ゅ": "yu", "ょ": "yo"}


def kana(text):
    out, i = [], 0
    s = "".join(chr(ord(c) - 0x60) if 0x30A1 <= ord(c) <= 0x30F6 else c for c in text)
    while i < len(s):
        ch = s[i]
        if ch == "っ" and i + 1 < len(s) and s[i + 1] in KANA:
            out.append(KANA[s[i + 1]][0]); i += 1; continue
        if ch in KANA:
            r = KANA[ch]
            if i + 1 < len(s) and s[i + 1] in SMALL_Y and r.endswith("i"):
                y = SMALL_Y[s[i + 1]]
                r = (r[:-1] + y[1:]) if r[:-1] in ("sh", "ch", "j") else r[:-1] + y
                i += 1
            out.append(r); i += 1; continue
        if ch == "ー" and out:
            out.append(out[-1][-1]); i += 1; continue
        out.append({"、": ", ", "。": ". ", "「": '"', "」": '"', "　": " "}.get(ch, ch)); i += 1
    return "".join(out)


TABLE = {}
for a, b in zip("абвгдеёжзийклмнопрстуфхцчшщъыьэюяєіїґ",
                "a b v g d e yo zh z i y k l m n o p r s t u f kh ts ch sh shch _ y _ e yu ya ye i yi g".split()):
    TABLE[a] = "" if b == "_" else b
for a, b in zip("αβγδεζηθικλμνξοπρσςτυφχψω",
                "a v g d e z i th i k l m n x o p r s s t y f ch ps o".split()):
    TABLE[a] = b
for a, b in zip("άέήίόύώϊϋΐΰ", "aeiioyoiyiy"):
    TABLE[a] = b


def romanize(line):
    if latin(line):
        return line
    out = []
    for word in re.split(r"(\s+)", line):
        if any(0x0900 <= ord(c) <= 0x0D7F for c in word):
            letters = re.match(r"^([^\w\u0900-\u0d7f]*)(.*?)([^\w\u0900-\u0d7f]*)$", word, re.S)
            pre, core, post = letters.groups()
            out.append(pre + " ".join(deva_word(p) for p in core.split("-")).replace(" ", "-") + post)
            continue
        buf = []
        for ch in word:
            o = ord(ch)
            if 0xAC00 <= o <= 0xD7A3:
                buf.append(hangul(ch))
            elif ch.lower() in TABLE:
                r = TABLE[ch.lower()]
                buf.append(r.capitalize() if ch.isupper() else r)
            else:
                buf.append(ch)
        out.append(kana("".join(buf)))
    s = "".join(out)
    return s[:1].upper() + s[1:]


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
        # always in English letters; the cache keeps the original script
        out["lines"] = [dict(l, s=romanize(l["s"])) for l in out.get("lines", [])]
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
