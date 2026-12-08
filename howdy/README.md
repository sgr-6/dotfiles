# Howdy face unlock: lock-screen PAM stack

System files for face unlock on hyprlock. They live in `/etc`, so this folder is **not** a stow
package: install it with `sudo ./install-pam.sh`.

| File | Installed to | What it does |
| --- | --- | --- |
| `pam.d/hyprlock` | `/etc/pam.d/hyprlock` | Face scan when the lock screen starts; if that fails, Enter on an **empty** field re-scans at once (no "try again", no 2 s failure delay). A typed password goes straight to the normal password check. |
| `libexec/pam-empty-authtok` | `/usr/local/libexec/pam-empty-authtok` | Tells PAM whether the submitted field was empty. Counts bytes only; never stores or prints the password. |
| `install-pam.sh` | | Sandbox test with the real PAM modules, backup to `/var/backups/howdy/<stamp>`, install, verify, auto-restore on failure. `--dry-run` shows the diff. |
| `tests/test_pam_stack.py` | | Runs the stack without root via `pam_start_confdir()` and a copy of `/etc/pam.d`, with a scripted fake Howdy. `--live` also checks the real Howdy re-scan (look at the screen). |

Face unlock is only in the lock screen's stack. `sudo`, GDM and the TTY login stay password-only:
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
