# Howdy face unlock: PAM stacks for hyprlock, GDM and the GNOME lock screen

System files for face unlock on the hyprlock lock screen, the GDM login screen and the GNOME lock
screen. They live in `/etc`, so this folder is **not** a stow package: use the install scripts.

| File | Installed to | What it does |
| --- | --- | --- |
| `pam.d/hyprlock` | `/etc/pam.d/hyprlock` | Face scan when the lock screen starts; if that fails, Enter on an **empty** field re-scans at once (no "try again", no 2 s failure delay). A typed password goes straight to the normal password check. |
| `libexec/pam-empty-authtok` | `/usr/local/libexec/pam-empty-authtok` | Tells PAM whether the submitted field was empty. Counts bytes only; never stores or prints the password. |
| `gdm/howdy-block.pam` | inserted into `/etc/pam.d/gdm-password` | Face block for the GDM login screen and GNOME lock screen (see below). |
| `install-gdm.sh` | | Inserts / updates / removes that block, with the same sandbox test, backup and auto-restore. |
| `install-pam.sh` | | Sandbox test with the real PAM modules, backup to `/var/backups/howdy/<stamp>`, install, verify, auto-restore on failure. `--dry-run` shows the diff. |
| `tests/test_pam_stack.py` | | Runs the stack without root via `pam_start_confdir()` and a copy of `/etc/pam.d`, with a scripted fake Howdy. `--live` also checks the real Howdy re-scan (look at the screen). |

## GNOME: login screen and lock screen

```bash
sudo ./install-gdm.sh --dry-run   # show the change
sudo ./install-gdm.sh             # install
sudo ./install-gdm.sh --remove    # take it out again
```

GNOME has one PAM service, `gdm-password`, for both the GDM login screen (for every session,
Hyprland included) and the GNOME lock screen. The `gdm` package owns that file, so the installer
does not replace it: it inserts the marked block from `gdm/howdy-block.pam` after the
`pam_selinux_permit` line (as Howdy's `README.fedora` says), with the same empty-Enter re-scan.
It runs the sandbox test against the exact result, backs up, verifies, and restores on failure.
Re-running is safe; `--remove` restores the original file byte for byte.

- At login GDM also calls `pam_setcred`, and `pam_howdy` returns `PAM_IGNORE` there, so a plain
  `sufficient pam_howdy.so` makes GDM drop every face login and scan again (camera on/off loop,
  then a timeout). The block therefore follows each `pam_howdy` line with `sufficient pam_permit.so`,
  reachable only when that `pam_howdy` line succeeded. `test_pam_stack.py --setcred` checks it.
- **Login by face does not unlock GNOME Keyring**, so apps that keep secrets there (Wi-Fi,
  browsers, Electron apps) ask for your password once after a face login. A password login
  still unlocks it.
- The notification is the `gnome-face` stow package: `gnome-face-notice` watches the screen
  shield over D-Bus (no polling) and shows a GNOME notification when GDM approved a face.
- Needs the `howdy-selinux` module (installed with Howdy on Fedora) for GDM to reach the camera.

## Scope

Face unlock is only in the lock screens and the GDM login screen. `sudo` and the TTY login stay password-only:
the webcam has no IR, so a photo of you can likely fool it.

If the helper is ever missing or fails, `pam_exec` skips the re-scan and the password check runs,
so the password always still works.

## Requirements

- Howdy (Fedora: COPR `alvarogarinf/howdy`) with your face enrolled
- `hyprlock.conf`: `general { ignore_empty_input = false }`, so an empty Enter reaches PAM
- `python3-pam` for the test

The user-side scripts are in the `hypr` package: `hyprlock-face-notify.sh` (lock wrapper and
"Face unlock successful" notice) and `hyprlock-face-retry.sh` (re-scan after resume, from hypridle).

Face models (`/etc/howdy/models/*.dat`) are biometric data and are deliberately **not** in this
public repository.
