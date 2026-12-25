# Howdy face unlock: PAM stacks for hyprlock, GDM and the GNOME lock screen

Face unlock on the GDM login screen, the GNOME lock screen and the hyprlock lock screen, with
**face and password at the same time**: the password field is there at once, the face scan runs
beside it, and whichever is first logs you in. A dark room, a timeout or no match never hides
the field; typing the password during the scan just works.

The system files live in `/etc` and `/usr/local/libexec`, so this folder is **not** a stow
package: use the install scripts.

| File | Installed to | What it does |
| --- | --- | --- |
| `gdm/howdy-block.pam` | inserted into `/etc/pam.d/gdm-password` | Face block for the GDM login screen and GNOME lock screen (see below). |
| `pam.d/hyprlock` | `/etc/pam.d/hyprlock` | Password at once; Enter on an **empty** field starts a face scan *beside* the field and fails at once. No scan ever runs inside PAM. |
| `libexec/pam-password-typed` | `/usr/local/libexec/` | Tells PAM whether a password was typed or the field was sent empty. Counts bytes only; never stores or prints the password. |
| `libexec/howdy-face-check` | `/usr/local/libexec/` | One Howdy face scan as you (hyprlock runs as you, not root). Stops the scan and frees the camera at once on SIGTERM. `--background` (for PAM) answers at once and scans in a detached child that unlocks hyprlock with `SIGUSR1`. |
| `install-gdm.sh` | | Inserts / updates / removes the GDM block and sets Howdy's `workaround = input`. |
| `install-pam.sh` | | Installs the hyprlock stack and both helpers. |
| `tests/test_pam_stack.py` | | Runs a stack without root via `pam_start_confdir()` and a copy of `/etc/pam.d`: Howdy's exact return codes, a scripted fake face scan, and `pam_setcred` the way GDM calls it. |

Both installers run the sandbox test first, back up to `/var/backups/howdy/<stamp>`, verify, and
restore on any failure. `--dry-run` shows the change and touches nothing.

```bash
sudo ./install-gdm.sh   # GDM login screen + GNOME lock screen
sudo ./install-pam.sh   # hyprlock
```

## GNOME: login screen and lock screen

GNOME has one PAM service, `gdm-password`, for both the GDM login screen (for every session,
Hyprland included) and the GNOME lock screen. The `gdm` package owns that file, so the installer
does not replace it: it inserts the marked block after the `pam_selinux_permit` line (as Howdy's
`README.fedora` says). `--remove` restores the original file byte for byte.

The installer sets `[core] workaround = input` in `/etc/howdy/config.ini`. With it, `pam_howdy`
asks for the password **while** it scans (with `off`, the default here before, the field only
appeared after the scan had failed):

| What happens | Result |
| --- | --- |
| face recognised | Howdy presses Enter for you through `/dev/uinput` (GDM authenticates as root), you're in |
| password typed first | the scan stops; `pam_unix` checks the password, and it unlocks GNOME Keyring |
| face fails (dark, timeout, no match) | the password field simply stays |
| Enter on an **empty** field | fails at once (no 2 s delay); GDM starts over with a fresh scan and field |

- After a login GDM calls `pam_setcred`, which replays the stack with each module's stored auth
  result, and refuses the login if it fails (after an unlock it ignores the result). Two traps,
  both handled by the block's line order and checked by the sandbox test after face and
  password logins, for the login screen and the lock screen:
  - `pam_howdy` returns `PAM_IGNORE` in setcred, so a plain `sufficient pam_howdy.so` gives
    setcred no result: GDM drops every face login and scans again (camera on/off loop). A face
    match therefore jumps to `sufficient pam_permit.so`, which nothing else reaches.
  - With `workaround = input`, a typed password makes `pam_howdy` return `PAM_IGNORE` in auth too.
    If that took a jump (`default=1`), the replay would count the jump as the stack's result and
    setcred would end in `PAM_IGNORE`: GDM would refuse every password login. So `PAM_IGNORE`
    maps to `ignore`, which leads to the typed-password check. The test plays pam_howdy with
    `pam_debug` returning exactly these codes.
- **Login by face does not unlock GNOME Keyring**, so apps that keep secrets there (Wi-Fi,
  browsers, Electron apps) ask for your password once after a face login. A password login
  still unlocks it.
- An empty Enter counts as a failed try. On the login screen GNOME goes back to the user list
  after `org.gnome.login-screen allowed-failures` (3) of them; the lock screen has no limit.
- The notification is the `gnome-face` stow package: `gnome-face-notice` watches the screen
  shield over D-Bus (no polling) and shows a GNOME notification when GDM approved a face.
- Needs the `howdy-selinux` module (installed with Howdy on Fedora) for GDM to reach the camera.

## Hyprland: hyprlock

hyprlock runs PAM as you, and `/dev/uinput` is root-only, so `pam_howdy` with
`workaround = input` could not press Enter after a match. So `pam_howdy` is not in this stack:

- `/etc/pam.d/hyprlock` asks for the password at once. A typed password goes to `pam_unix`
  (one prompt).
- **No face scan ever runs inside PAM.** While PAM runs, hyprlock shows "checking" and throws
  away every key typed meanwhile. The first version scanned inside PAM on an empty Enter; in the
  dark that kept hyprlock "checking" for 12 s (its scan waited for the camera behind the
  watcher's, then took 6 s to say "too dark"), and the password typed meanwhile never reached
  the field.
- Enter on an **empty** field ("scan my face again") runs `howdy-face-check --background`, which
  answers at once, so that Enter fails at once (no 2 s delay) and the field is free again. Its
  detached child scans, unlocks hyprlock with `SIGUSR1` on a match (only once hyprlock catches
  it; through a pidfd, so never another process), and stops the scan as soon as hyprlock exits.
  It starts nothing when a scan is already running, or when its caller is not hyprlock.
- The face scan beside the password field is user-side, in the `hypr` stow package:
  `hyprlock-face-notify.sh` (the lock command of hypridle and `LockScreen.sh`) starts hyprlock and
  `hyprlock-face-watch.sh`, which runs `howdy-face-check` and unlocks hyprlock with `SIGUSR1` on a
  match (hyprlock's own unlock signal). If the password is first, the wrapper stops every scan
  still running (also one hypridle started), so the camera goes off at once. On a face unlock it
  shows "Face unlock successful".
- On `SIGUSR1` hyprlock cancels its waiting password prompt. `conv_err=die` on the stack's first
  line ends PAM right there; without it PAM went on to a second face scan with the screen already
  unlocked (camera on again for a few seconds, hyprlock slow to exit). The cancelled prompt logs
  one harmless `pam_exec(hyprlock:auth): conversation failed` line per face unlock.
- hypridle runs the watcher again after resume from suspend (`--resume`, waits for the camera)
  and when you come back to the lock screen after 30 s without input (`--return`). Locking for
  suspend does not scan (the camera is powering down). hypridle 0.1.8 skips a rule's `on-resume`
  when its `on-timeout` is empty, so that rule has `on-timeout = true`.
- The watcher sends `SIGUSR1` only once hyprlock catches it (`SigCgt` in `/proc`); before that the
  signal would kill hyprlock instead of unlocking it.
- Needs `general { ignore_empty_input = false }` in `hyprlock.conf`, so an empty Enter reaches PAM.

## Scope

Face unlock is only in the lock screens and the GDM login screen. `sudo` and the TTY login stay
password-only: the webcam has no IR, so a photo of you can likely fool it. If a helper is ever
missing or fails, the password check still runs, so the password always works.

## Testing

```bash
tests/test_pam_stack.py hyprlock               # logic, fake face results, real PAM modules, and
                                               # --background under a fake hyprlock (no camera)
tests/test_pam_stack.py gdm RENDERED-FILE      # install-gdm.sh renders and tests it itself
tests/test_pam_stack.py gdm RENDERED-FILE --live   # plus the real pam_howdy (camera on briefly)
tests/test_pam_stack.py hyprlock --live        # plus the real howdy-face-check
```

The "right password" cases use a second sandbox copy of `/etc/pam.d` in which `pam_unix` accepts
only a made-up test password, so no real password is ever needed or used. `pam_gnome_keyring`
is replaced by `pam_permit` in both copies, so your keyring never sees a test password.

## Requirements

- Howdy (Fedora: COPR `alvarogarinf/howdy`) with your face enrolled
- `python3-pam` for the test

Face models (`/etc/howdy/models/*.dat`) are biometric data and are deliberately **not** in this
public repository.
