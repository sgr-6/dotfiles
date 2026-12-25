#!/usr/bin/python3 -I
"""Sandbox test of the face + password PAM stacks, no root needed.

pam_start_confdir() with a copy of /etc/pam.d, so the REAL modules run (pam_exec, pam_unix,
pam_faildelay, pam_deny, ...). The face scan is a scripted fake that returns a planned result
(0 = face match, 1 = no match). The conversation plays the user: it answers each password prompt
from a queue, the way the login screen sends what was typed when you press Enter. A second copy
of /etc/pam.d has pam_unix (auth only) replaced by a check for a made-up test password, so the
"typed the right password" path is tested without your real password. pam_gnome_keyring is
replaced by pam_permit in the sandbox, so your real keyring never sees a test password.

  tests/test_pam_stack.py gdm FILE         FILE = a rendered /etc/pam.d/gdm-password
                                           (install-gdm.sh makes one). pam_howdy becomes
                                           pam_debug returning Howdy's exact codes (auth: success =
                                           face, ignore = password typed or face failed,
                                           authinfo_unavail = no camera; setcred: always ignore),
                                           after a prompt line that plays the parallel password
                                           field of workaround = input.
  tests/test_pam_stack.py hyprlock [FILE]  default pam.d/hyprlock; the fake stands in for
                                           howdy-face-check. Then the repo's howdy-face-check
                                           --background runs under a fake hyprlock (a process
                                           named hyprlock), with a fake compare.py: no camera.
  Every successful login also runs pam_setcred twice, as GDM does: ESTABLISH (login screen,
  which refuses the login if it fails) and REINITIALIZE (lock screen).
  --live   also run the REAL face scan (camera on for a few seconds):
           gdm: real pam_howdy must show the password field at once, during the scan, and stop
           the scan as soon as Enter is pressed. hyprlock: howdy-face-check must stop the scan
           (camera off) within a second of SIGTERM.
"""
import configparser, ctypes, fcntl, os, re, shutil, subprocess, sys, tempfile, time
from ctypes import byref, c_char_p, c_int, c_void_p, POINTER
from pam import __internals as I

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))   # dotfiles/howdy
USER = os.environ["USER"]
TESTPW = "sandbox-test-pass"   # made up: only the sandbox copy of pam_unix accepts it
SCAN = r"^/usr/bin/python3 /usr/share/howdy/compare\.py"
libpam = ctypes.CDLL("libpam.so.0")
libpam.pam_start_confdir.argtypes = [c_char_p, c_char_p, POINTER(I.PamConv), c_char_p, POINTER(I.PamHandle)]
libpam.pam_authenticate.argtypes = [I.PamHandle, c_int]
libpam.pam_setcred.argtypes = [I.PamHandle, c_int]
libpam.pam_end.argtypes = [I.PamHandle, c_int]
libc = ctypes.CDLL(None)
libc.calloc.restype = c_void_p
libc.calloc.argtypes = [ctypes.c_size_t, ctypes.c_size_t]

args = [a for a in sys.argv[1:] if not a.startswith("--")]
LIVE = "--live" in sys.argv
mode = args[0] if args else "hyprlock"
stack_file = args[1] if len(args) > 1 else (os.path.join(HERE, "pam.d", "hyprlock") if mode == "hyprlock" else "")
if mode not in ("gdm", "hyprlock") or not stack_file:
    sys.exit("usage: test_pam_stack.py gdm FILE | hyprlock [FILE]  [--live]")

KEYRING = re.compile(r"^([ \t]*-?auth[ \t].*?)pam_gnome_keyring\.so.*$", re.M)


def no_keyring(text):
    """pam_permit in place of pam_gnome_keyring (auth lines): the sandbox must never try its test
    passwords on your real GNOME Keyring. Here both just succeed, in auth and in setcred."""
    return KEYRING.sub(r"\1pam_permit.so", text)


T = tempfile.mkdtemp(prefix="pamtest-")
REAL, KNOWN = os.path.join(T, "real"), os.path.join(T, "known")
for d in (REAL, KNOWN):
    shutil.copytree("/etc/pam.d", d, symlinks=True)
    for name in os.listdir(d):
        path = os.path.join(d, name)
        if os.path.isfile(path):   # follows symlinks
            text = open(path).read()
            if no_keyring(text) != text:
                os.unlink(path)
                open(path, "w").write(no_keyring(text))


def script(name, body):
    path = os.path.join(T, name)
    with open(path, "w") as f:
        f.write("#!/bin/sh\n" + body)
    os.chmod(path, 0o755)
    return path


plan, calls = os.path.join(T, "plan"), os.path.join(T, "calls")
fake_face = script("fake-face", f"""cat >/dev/null
r=$(head -n1 {plan}); sed -i 1d {plan}; echo x >>{calls}
exit ${{r:-1}}
""")
fake_unix = script("fake-unix", f"""p=$(tr -d '\\000'); [ "$p" = "{TESTPW}" ]
""")
for name in ("password-auth", "system-auth"):   # KNOWN: pam_unix (auth) accepts only TESTPW
    path = os.path.join(KNOWN, name)
    out, n = [], 0
    for line in open(path).read().splitlines():
        if line.split()[:2] == ["auth", "sufficient"] and "pam_unix.so" in line:
            # like "sufficient pam_unix.so": done on success, else go on. pam_permit stands in for
            # pam_unix's pam_setcred, which returns success (pam_exec's own returns PAM_IGNORE)
            out += [f"auth [success=ok default=1] pam_exec.so quiet expose_authtok {fake_unix}",
                    "auth sufficient pam_permit.so"]
            n += 1
            continue
        out.append(line)
    assert n == 1, f"{name}: expected one auth pam_unix line, found {n}"
    os.unlink(path)
    open(path, "w").write("\n".join(out) + "\n")

typed_helper = os.path.join(HERE, "libexec", "pam-password-typed")
face_helper = os.path.join(HERE, "libexec", "howdy-face-check")
TEXT = no_keyring(open(stack_file).read().replace("/usr/local/libexec/pam-password-typed", typed_helper))


reader = script("prompt-reader", "cat >/dev/null\n")
MISSING = os.path.join(T, "not-installed")


def service(howdy=None, prompt=True, check=fake_face):
    """howdy: None keeps the real pam_howdy; else the auth code pam_debug returns in its place,
    after a prompt line that plays Howdy's parallel password field (prompt=False: Howdy gives up
    before asking, e.g. lid closed or no face model). check: what runs in place of
    /usr/local/libexec/howdy-face-check (fake_face, MISSING or the repo's helper)."""
    out = []
    for line in TEXT.splitlines():
        if not line.lstrip().startswith("#"):
            if howdy and "pam_howdy.so" in line:
                if prompt:
                    out.append(f"auth [default=ignore] pam_exec.so quiet expose_authtok {reader}")
                line = line.replace("pam_howdy.so", f"pam_debug.so auth={howdy} cred=ignore")
            line = line.replace("/usr/local/libexec/howdy-face-check", check)
        out.append(line)
    return "\n".join(out) + "\n"


def scanning():
    return subprocess.run(["pgrep", "-f", SCAN], stdout=subprocess.DEVNULL).returncode == 0


class R(dict):
    __getattr__ = dict.get


def run(text, conf, faces=(), answers=(), setcred=False, delay=0.0, on_prompt=None):
    open(os.path.join(conf, "facetest"), "w").write(text)
    open(plan, "w").write("".join(f"{x}\n" for x in faces))
    open(calls, "w").close()
    prompts, notes, q, t0 = [], [], list(answers), time.time()

    @I.conv_func
    def conv(n, msgs, resp, _):
        asks = any(msgs[i].contents.msg_style in (I.PAM_PROMPT_ECHO_OFF, I.PAM_PROMPT_ECHO_ON) for i in range(n))
        if asks and q and q[0] is None:   # answer None: the lock screen cancels the prompt, as
            q.pop(0)                      # hyprlock does when SIGUSR1 (the face watcher) unlocked it
            prompts.append(round(time.time() - t0, 2))
            return 19                     # PAM_CONV_ERR
        r = ctypes.cast(libc.calloc(n, ctypes.sizeof(I.PamResponse)), POINTER(I.PamResponse))
        resp[0] = r
        for i in range(n):
            m = msgs[i].contents
            if m.msg_style in (I.PAM_PROMPT_ECHO_OFF, I.PAM_PROMPT_ECHO_ON):
                prompts.append(round(time.time() - t0, 2))
                if on_prompt:
                    on_prompt()
                time.sleep(delay)   # the user typing
                a = (q.pop(0) if q else "").encode()
                buf = libc.calloc(len(a) + 1, 1)
                ctypes.memmove(buf, a, len(a))
                r[i].resp = buf
            else:
                notes.append((m.msg or b"").decode(errors="replace"))
            r[i].resp_retcode = 0
        return 0

    h, c = I.PamHandle(), I.PamConv(conv, None)
    assert libpam.pam_start_confdir(b"facetest", USER.encode(), byref(c), conf.encode(), byref(h)) == 0
    rc = libpam.pam_authenticate(h, 0)
    secs = time.time() - t0
    # as GDM does: PAM_ESTABLISH_CRED after a login, PAM_REINITIALIZE_CRED after an unlock
    cred = (libpam.pam_setcred(h, 0x0002), libpam.pam_setcred(h, 0x0008)) if (setcred and rc == 0) else None
    libpam.pam_end(h, rc)
    return R(rc=rc, secs=round(secs, 2), prompts=prompts, scans=sum(1 for _ in open(calls)), setcred=cred, notes=notes)


ok = bad = 0


def check(name, cond, info=""):
    global ok, bad
    ok += bool(cond)
    bad += not cond
    print(f"{'PASS' if cond else 'FAIL'} {name:66s} {info}")


def brief(r):
    return f"rc={r.rc} {r.secs}s prompts={r.prompts} scans={r.scans}" + (f" setcred={r.setcred}" if r.setcred is not None else "")


print(f"stack ({mode}): {stack_file}")
OK2 = (0, 0)   # pam_setcred: login and lock screen
if mode == "gdm":
    FACE, TYPED = service("success"), service("ignore")
    r = run(FACE, REAL, answers=[""], setcred=True)
    check("face recognised -> logged in (Howdy presses Enter)", r.rc == 0 and len(r.prompts) == 1, brief(r))
    check("  ...pam_setcred works (login screen, lock screen)", r.setcred == OK2, brief(r))
    r = run(TYPED, KNOWN, answers=[TESTPW], setcred=True)
    check("password typed during the scan -> logged in, 1 prompt", r.rc == 0 and len(r.prompts) == 1, brief(r))
    check("  ...pam_setcred works (login screen, lock screen)", r.setcred == OK2, brief(r))
    r = run(TYPED, REAL, answers=["not-my-password"])
    check("wrong password -> rejected by the real pam_unix (fail delay)", r.rc != 0 and len(r.prompts) == 1 and r.secs >= 1.4, brief(r))
    r = run(TYPED, REAL, answers=[""])
    check("Enter on an empty field -> fails at once, GDM starts a fresh scan", r.rc != 0 and r.secs < 1.0 and len(r.prompts) == 1, brief(r))
    r = run(TYPED, REAL, answers=[" "])
    check("a single space counts as a password, not as empty", r.rc != 0 and r.secs >= 1.4, brief(r))
    r = run(service("authinfo_unavail", prompt=False), KNOWN, answers=[TESTPW], setcred=True)
    check("no camera / lid closed -> password works, 1 prompt, setcred", r.rc == 0 and len(r.prompts) == 1 and r.setcred == OK2, brief(r))
    r = run(service("auth_err"), KNOWN, answers=[TESTPW], setcred=True)
    check("Howdy error -> the typed password still logs in, setcred", r.rc == 0 and r.setcred == OK2, brief(r))
else:
    # No face scan ever runs inside this stack: hyprlock drops every key typed while PAM runs
    # ("checking"). An empty Enter only STARTS a scan beside the field and fails at once.
    F, M = service(), service(check=MISSING)
    r = run(F, KNOWN, [], [TESTPW], setcred=True)
    check("password typed -> unlocked, no face scan started, 1 prompt", r.rc == 0 and r.scans == 0 and len(r.prompts) == 1, brief(r))
    check("  ...pam_setcred works too", r.setcred == OK2, brief(r))
    r = run(F, REAL, [], ["not-my-password"])
    check("wrong password -> rejected by the real pam_unix (fail delay)", r.rc != 0 and r.scans == 0 and r.secs >= 1.4, brief(r))
    r = run(F, REAL, [0], [""])
    check("Enter on an empty field -> 1 scan started, fails at once (< 1 s)", r.rc != 0 and r.scans == 1 and r.secs < 1.0, brief(r))
    check("  ...PAM never unlocks without the password (a face match: SIGUSR1)", r.rc != 0, brief(r))
    r = run(F, REAL, [1], [""])
    check("  ...the same when starting the scan fails", r.rc != 0 and r.scans == 1 and r.secs < 1.0, brief(r))
    r = run(F, REAL, [0], [" "])
    check("a single space counts as a password (no scan)", r.rc != 0 and r.scans == 0, brief(r))
    r = run(F, REAL, [0], [None])
    check("a face scan unlocked it (prompt cancelled) -> ends, no new scan", r.rc != 0 and r.scans == 0 and r.secs < 0.5, brief(r))
    r = run(M, KNOWN, [], [TESTPW])
    check("face helper missing -> the password still works", r.rc == 0, brief(r))
    r = run(M, REAL, [], [""])
    check("face helper missing, empty Enter -> fails at once", r.rc != 0 and r.secs < 1.0, brief(r))
    r = run(service(check=face_helper), REAL, [], [""])
    check("repo's helper: empty Enter fails at once; caller not hyprlock: no scan", r.rc != 0 and r.secs < 1.0 and not scanning(), brief(r))

    # howdy-face-check --background itself: a private copy with a fake compare.py, config and
    # run folder, started by a fake hyprlock the way pam_exec starts it (as its child)
    B = os.path.join(T, "bg")
    os.makedirs(os.path.join(B, "run"))
    at = lambda name: os.path.join(B, name)
    open(at("howdy.ini"), "w").write("[core]\ndisabled = false\nabort_if_lid_closed = false\n")
    open(at("compare.py"), "w").write(f"""import os, sys, time
open({at("compare.pid")!r}, "w").write(str(os.getpid()))
secs, rc = open({at("plan")!r}).read().split()
time.sleep(float(secs))
sys.exit(int(rc))
""")
    text = open(face_helper).read()
    for old, new in (('CONFIG = "/etc/howdy/config.ini"', f"CONFIG = {at('howdy.ini')!r}"),
                     ('COMPARE = "/usr/share/howdy/compare.py"', f"COMPARE = {at('compare.py')!r}"),
                     ('RUN = f"/run/user/{os.getuid()}"', f"RUN = {at('run')!r}"),
                     ('syslog.openlog("howdy-face-check"', 'syslog.openlog("howdy-face-check-test"')):
        assert text.count(old) == 1, old
        text = text.replace(old, new)
    bg = at("howdy-face-check")
    open(bg, "w").write(text)
    os.chmod(bg, 0o755)
    open(at("fake-hyprlock.py"), "w").write(f"""import ctypes, os, signal, subprocess, sys, time
ctypes.CDLL(None).prctl(15, b"hyprlock", 0, 0, 0)   # PR_SET_NAME: /proc/PID/comm reads hyprlock
if sys.argv[2] == "handler":   # like hyprlock: SIGUSR1 = unlock
    def unlocked(*_):
        open({at("unlocked")!r}, "w").close()
        os._exit(0)
    signal.signal(signal.SIGUSR1, unlocked)
t = time.monotonic()
subprocess.run([{bg!r}, "--background"], env={{"PAM_USER": {USER!r}}}, stdin=subprocess.DEVNULL)
open({at("returned")!r}, "w").write(f"{{time.monotonic() - t:.3f}}")
time.sleep(float(sys.argv[1]))   # then the password unlocks it: hyprlock exits
""")

    def compare_running():
        try:
            return at("compare.py") in open(f"/proc/{int(open(at('compare.pid')).read())}/cmdline").read()
        except (OSError, ValueError):
            return False

    def bg_case(plan, hold, handler=True, busy=False, direct=False):
        for name in ("compare.pid", "unlocked", "returned", "run/howdy-face-last-ok"):
            if os.path.exists(at(name)):
                os.unlink(at(name))
        open(at("plan"), "w").write(plan)
        lock = open(at("run/howdy-face.lock"), "a")
        if busy:   # another scan has the camera
            fcntl.flock(lock, fcntl.LOCK_EX)
        t = time.monotonic()
        if direct:   # called by something that is not hyprlock
            p = subprocess.run([bg, "--background"], env={"PAM_USER": USER}, stdin=subprocess.DEVNULL, timeout=10)
            open(at("returned"), "w").write(f"{time.monotonic() - t:.3f}")
        else:
            p = subprocess.run([sys.executable, "-I", at("fake-hyprlock.py"), str(hold), "handler" if handler else "none"], timeout=20)
        secs = time.monotonic() - t
        time.sleep(0.4)   # the detached scan notices hyprlock is gone
        lock.close()
        return R(rc=p.returncode, secs=round(secs, 2), back=float(open(at("returned")).read()) if os.path.exists(at("returned")) else None,
                 unlocked=os.path.exists(at("unlocked")), started=os.path.exists(at("compare.pid")),
                 running=compare_running(), mark=os.path.exists(at("run/howdy-face-last-ok")))

    bb = lambda r: f"answered PAM in {r.back}s, hyprlock ran {r.secs}s, rc={r.rc}, scan started={r.started}, still on={r.running}"
    r = bg_case("0.5 0", 3)
    check("--background answers PAM at once (< 0.5 s), the scan runs on", r.back is not None and r.back < 0.5 and r.started, bb(r))
    check("  ...face matches -> hyprlock gets SIGUSR1 (unlocked), mark touched", r.unlocked and r.secs < 2.0 and r.mark and not r.running, bb(r))
    r = bg_case("0.3 13", 1.2)
    check("  ...too dark -> nothing happens, the password field stays", r.started and not r.unlocked and r.rc == 0, bb(r))
    r = bg_case("10 0", 0.8)
    check("  ...password first (hyprlock exits) -> the scan stops, camera off", r.started and not r.unlocked and not r.running, bb(r))
    r = bg_case("0.3 0", 0.8, busy=True)
    check("  ...a scan is already running -> no second scan", r.back is not None and r.back < 0.5 and not r.started, bb(r))
    r = bg_case("0.3 0", 1.2, handler=False)
    check("  ...hyprlock not catching SIGUSR1 yet -> not signalled (not killed)", r.started and r.rc == 0 and not r.unlocked, bb(r))
    r = bg_case("0.3 0", 0, direct=True)
    check("  ...caller is not hyprlock -> no scan, answers at once", r.back is not None and r.back < 0.5 and not r.started, bb(r))

if LIVE and mode == "gdm":
    cfg = configparser.ConfigParser(interpolation=None, strict=False)
    cfg.read("/etc/howdy/config.ini")
    w = cfg.get("core", "workaround", fallback="input")
    print(f"\nLIVE: real pam_howdy, workaround = {w} (camera on for a moment)")
    seen = []
    r = run(service(), REAL, [], [""], delay=1.0, on_prompt=lambda: seen.append(scanning()))
    time.sleep(0.5)
    first = r.prompts[0] if r.prompts else None
    check("password field shown at once (< 0.5 s), while the face scan runs",
          first is not None and first < 0.5 and seen[:1] == [True], f"field at {first}s, scan running then: {seen[:1]}")
    if r.rc == 0:
        print(f"INFO face matched before Enter ({r.secs}s): at GDM, Howdy presses Enter itself")
    elif first is not None:
        check("Enter stops the scan at once (< 1 s after Enter)", r.secs - first - 1.0 < 1.0, brief(r))
    check("  ...and the camera is released afterwards", not scanning())
if LIVE and mode == "hyprlock":
    print("\nLIVE: the repo's howdy-face-check (camera on for a moment)")
    p = subprocess.Popen([face_helper], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    was = scanning()
    t = time.time()
    p.terminate()
    try:
        p.wait(5)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
    dt = time.time() - t
    time.sleep(0.3)
    check("SIGTERM stops the scan within 1 s", was and dt < 1.0 and p.returncode == 143, f"scan was running: {was}, stopped in {dt:.2f}s, rc={p.returncode}")
    check("  ...and the camera is released", not scanning())

shutil.rmtree(T, ignore_errors=True)
print(f"== {ok} passed, {bad} failed")
sys.exit(1 if bad else 0)
