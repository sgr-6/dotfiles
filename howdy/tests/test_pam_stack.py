#!/usr/bin/python3 -I
"""Sandbox test of the hyprlock PAM stack, no root needed.

Uses pam_start_confdir() with a copy of /etc/pam.d, so the REAL modules run (pam_exec, pam_unix,
pam_faildelay, ...), but pam_howdy is replaced by a scripted fake that returns a planned sequence
of face results. The conversation plays the user: it answers password prompts from a queue, the
way hyprlock submits what you typed when you press Enter.

  tests/test_pam_stack.py [--stack FILE] [--setcred]   logic tests (fake face results); default pam.d/hyprlock;\n                                     --setcred also checks pam_setcred after a face login (GDM needs it)
  tests/test_pam_stack.py --live     plus: first scan forced to fail, then the REAL pam_howdy re-scan
                                     after an empty Enter (look at the screen)
"""
import ctypes, os, shutil, subprocess, sys, tempfile, time
from ctypes import byref, c_char_p, c_int, c_void_p, POINTER
from pam import __internals as I

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))   # dotfiles/howdy
USER = os.environ["USER"]
libpam = ctypes.CDLL("libpam.so.0")
libpam.pam_start_confdir.argtypes = [c_char_p, c_char_p, POINTER(I.PamConv), c_char_p, POINTER(I.PamHandle)]
libpam.pam_authenticate.argtypes = [I.PamHandle, c_int]
libpam.pam_end.argtypes = [I.PamHandle, c_int]
libpam.pam_setcred.argtypes = [I.PamHandle, c_int]
SETCRED = []
libpam.pam_strerror.argtypes = [I.PamHandle, c_int]; libpam.pam_strerror.restype = c_char_p
helper = ctypes.CDLL(None)

T = tempfile.mkdtemp(prefix="pamtest-")
conf = os.path.join(T, "pam.d")
shutil.copytree("/etc/pam.d", conf, symlinks=True)
plan = os.path.join(T, "plan"); calls = os.path.join(T, "calls")
fake = os.path.join(T, "fake-howdy")
with open(fake, "w") as f:   # pops the next planned result: 0 = face match, 1 = no match
    f.write(f"""#!/bin/sh
r=$(head -n1 {plan}); sed -i 1d {plan}; echo x >>{calls}
exit ${{r:-1}}
""")
os.chmod(fake, 0o755)
empty = os.path.join(HERE, "libexec", "pam-empty-authtok")
# --stack FILE tests another service file (e.g. a rendered gdm-password); default: pam.d/hyprlock
stack_file = sys.argv[sys.argv.index("--stack") + 1] if "--stack" in sys.argv else os.path.join(HERE, "pam.d", "hyprlock")
new = open(stack_file).read().replace("/usr/local/libexec/pam-empty-authtok", empty)
old = None if "--stack" in sys.argv else "auth sufficient pam_howdy.so\nauth include login\n"   # before the empty-Enter rule


def stack(text, fake_all=True, fake_first=False):
    lines, seen = [], 0
    for l in text.splitlines():
        if "pam_howdy.so" in l and not l.lstrip().startswith("#"):
            seen += 1
            if fake_all or (fake_first and seen == 1):
                l = l.replace("pam_howdy.so", f"pam_exec.so quiet {fake}")
        lines.append(l)
    return "\n".join(lines) + "\n"


def run(service_text, faces, answers):
    open(os.path.join(conf, "hyprtest"), "w").write(service_text)
    open(plan, "w").write("".join(f"{x}\n" for x in faces)); open(calls, "w").close()
    prompts = []; t0 = time.time(); q = list(answers)

    @I.conv_func
    def conv(n, msgs, resp, _):
        addr = helper.calloc(n, ctypes.sizeof(I.PamResponse))
        r = ctypes.cast(addr, POINTER(I.PamResponse)); resp[0] = r
        for i in range(n):
            if msgs[i].contents.msg_style in (I.PAM_PROMPT_ECHO_OFF, I.PAM_PROMPT_ECHO_ON):
                prompts.append(round(time.time() - t0, 2))
                a = (q.pop(0) if q else "").encode()
                buf = helper.calloc(len(a) + 1, 1); ctypes.memmove(buf, a, len(a))
                r[i].resp = ctypes.cast(buf, c_char_p).value and buf or buf
            r[i].resp_retcode = 0
        return 0

    h = I.PamHandle(); c = I.PamConv(conv, None)
    rc = libpam.pam_start_confdir(b"hyprtest", USER.encode(), byref(c), conf.encode(), byref(h))
    assert rc == 0, rc
    rc = libpam.pam_authenticate(h, 0)
    dt = time.time() - t0
    cred = libpam.pam_setcred(h, 0x0002) if rc == 0 else None   # PAM_ESTABLISH_CRED, as GDM does at login
    libpam.pam_end(h, rc)
    SETCRED.append(cred)
    return rc, dt, prompts, sum(1 for _ in open(calls))


helper.calloc.restype = c_void_p; helper.calloc.argtypes = [ctypes.c_size_t, ctypes.c_size_t]
I.PamResponse._fields_  # noqa
ok = bad = 0


def check(name, cond, info):
    global ok, bad
    ok += bool(cond); bad += (not cond)
    print(f"{'PASS' if cond else 'FAIL'} {name:58s} {info}")


S = stack(new); O = stack(old) if old else None
print(f"stack: {stack_file}")
r = run(S, [0], [])
check("face matches at lock -> unlocked, no prompt", r[0] == 0 and r[2] == [] and r[3] == 1, r)
if "--setcred" in sys.argv:
    check("  ...login can establish credentials (GDM pam_setcred)", SETCRED[-1] == 0, f"setcred={SETCRED[-1]}")
r = run(S, [1, 0], [""])
check("face fails, empty Enter -> re-scan -> unlocked", r[0] == 0 and len(r[2]) == 1 and r[3] == 2, r)
if "--setcred" in sys.argv:
    check("  ...login can establish credentials (GDM pam_setcred)", SETCRED[-1] == 0, f"setcred={SETCRED[-1]}")
check("  ...with no failure delay (< 1 s)", r[1] < 1.0, f"{r[1]:.2f}s")
r = run(S, [1, 1], [""])
check("face fails twice -> fails (password still required)", r[0] != 0 and len(r[2]) == 1 and r[3] == 2, r)
r = run(S, [1, 0], ["not-my-password"])
check("typed (wrong) password -> no re-scan, pam_unix rejects", r[0] != 0 and r[3] == 1, r)
check("  ...pam_unix reuses the typed password (1 prompt)", len(r[2]) == 1, r[2])
r = run(S, [1, 0], [" "])
check("a single space is a password, not 'empty'", r[0] != 0 and r[3] == 1, r)
if O:
    r = run(O, [1, 0], [""])
    check("OLD stack, same case: empty Enter fails after the delay (PAM randomises it, ~1.5-2.5 s)", r[0] != 0 and r[1] >= 1.4 and r[3] == 1, f"{r[1]:.2f}s")

if "--live" in sys.argv:
    print("\nLIVE: first scan forced to fail, then the REAL Howdy re-scan after an empty Enter. Look at the screen.")
    L = stack(new, fake_all=False, fake_first=True)
    for i in range(3):
        r = run(L, [1], [""])
        check(f"live re-scan {i+1}: real pam_howdy unlocks", r[0] == 0 and len(r[2]) == 1, f"{r[1]:.2f}s after Enter")
        time.sleep(1)

shutil.rmtree(T, ignore_errors=True)
print(f"== {ok} passed, {bad} failed")
sys.exit(1 if bad else 0)
