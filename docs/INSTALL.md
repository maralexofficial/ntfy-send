# Installation, update and uninstallation

## Canonical paths

| Purpose | Canonical path |
|---|---|
| Program files | `/opt/ntfy-send/` (`ntfy-send.sh`, `ssh-login-notify.sh`, `install.sh`, `update.sh`, `uninstall.sh`, `VERSION`, `.env.example`) |
| `ntfy-send` command | `/usr/local/bin/ntfy-send` (symlink to `/opt/ntfy-send/ntfy-send.sh`) |
| `ssh-login-notify` command | `/usr/local/bin/ssh-login-notify` (symlink to `/opt/ntfy-send/ssh-login-notify.sh`) |
| Configuration (contains the token) | `/etc/ntfy-send/.env` (mode `0600`) |
| Update backups | `/opt/ntfy-send/backup/<timestamp>/` |
| SSH session state (login epochs) | `/run/ntfy-send/` (fallback `/tmp/ntfy-send/`) |
| Known SSH hosts | `/var/lib/ntfy-send/known-ips` |
| Ownership marker | `/opt/ntfy-send/.ntfy-send-install` (first line `ntfy-send:system:v1`) |

The marker proves the directory is an ntfy-send installation. The
installer and updater refuse to adopt or delete a directory without
it. Upgrades preserve the configuration and the history (backups).

> **Legacy path:** older manual installs used `/usr/bin/ntfy-send`
> and `/usr/bin/ssh-login-notify`. The installer does not touch them;
> `/usr/local/bin` comes first in the default `PATH`, so the new
> install wins. Remove the `/usr/bin` files once the new install is
> verified. `ssh-login-notify.sh` also falls back to
> `/usr/bin/ntfy-send` when `/usr/local/bin/ntfy-send` is missing.

## Installation

### Option A: one-command install (recommended)

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/install.sh | sudo bash
```

This downloads the repository tarball for `main`, installs the files
and verifies the install (see below). To install a specific version,
pin a tag or a full commit SHA:

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/v1.0.0/install.sh | sudo bash
```

### Option B: from a git clone

```bash
git clone https://github.com/maralexofficial/ntfy-send.git
cd ntfy-send
sudo ./install.sh
```

The installer detects the checkout in its own directory and installs
from it — no download is needed.

### What install.sh does

1. Refuses when `/opt/ntfy-send` is already installed (points at
   `update.sh`; `NTFY_SEND_ALLOW_REINSTALL=true` overrides this for
   an explicit full reinstall).
2. Copies the program files to `/opt/ntfy-send/` (scripts `0755`,
   `VERSION` and `.env.example` `0644`) and writes the ownership
   marker (`0600`).
3. Creates `/etc/ntfy-send/.env` from `.env.example` (`0600`) **only
   when it does not exist yet**; an existing `.env` is never
   overwritten.
4. Creates the symlinks in `/usr/local/bin/`.
5. Verifies the install: `ntfy-send --version` must print the
   installed version, and `ntfy-send --dry-run "test"` must succeed
   (the dry run sends nothing; it only proves the configuration
   parses and the command runs).

### After installing

```bash
sudo nano /etc/ntfy-send/.env   # set SERVER, TOKEN, DEFAULT_TOPIC
ntfy-send --dry-run "Test message"   # sends nothing
ntfy-send "Hello from ntfy-send"     # sends a real notification
```

For SSH notifications, add the hook to `/etc/pam.d/sshd` (see
[SSH login notifications](SSH.md)):

```text
session optional pam_exec.so /usr/local/bin/ssh-login-notify
```

## Updating

Use `update.sh`, never `install.sh`, to move an installed host to a
new version:

```bash
curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/update.sh | sudo bash
```

Or from a clone (the clone is the update source):

```bash
cd ntfy-send
sudo ./update.sh
```

What `update.sh` does:

1. Refuses when no installation exists (run `install.sh` first).
2. Shows `installed version -> new version`; when already up to date
   it exits `0` and changes nothing.
3. Refuses a downgrade unless `--allow-downgrade` is given
   (`update.sh 1.0.0 --allow-downgrade`).
4. Backs up the old program files and a copy of `.env` under
   `/opt/ntfy-send/backup/<timestamp>/`.
5. Replaces the program files, preserves `.env`, re-creates the
   symlinks.
6. Verifies with `--version` and `--dry-run`. On failure it prints
   the backup location; restore it manually if needed. It never
   deletes anything on failure.

To update to a specific ref: `sudo ./update.sh v1.0.0` or
`NTFY_SEND_REF=v1.0.0` for the piped form.

## Uninstallation

```bash
sudo /opt/ntfy-send/uninstall.sh
# or, after the symlinks are gone, the installed copy is gone too —
# keep the command above; there is no /usr/local/bin/ntfy-send-uninstall.
```

Default: removes the program files and the symlinks, **keeps**
`/etc/ntfy-send/.env` and the backups under
`/opt/ntfy-send/backup/`, so a later reinstall works without
re-entering the token.

Full removal (configuration and backups included):

```bash
sudo /opt/ntfy-send/uninstall.sh --purge --yes
```

`--purge` deletes the token. It needs `--purge` **and** `--yes`, or
an interactive confirmation on a terminal; without a terminal and
without `--yes` it refuses.

The uninstaller never touches `/etc/pam.d/sshd`: remove the
`pam_exec.so` line by hand. It also only removes symlinks that point
into `/opt/ntfy-send/`; anything else is left alone and warned about.

## Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `install.sh` refuses: "already installed" | Use `update.sh`. Only set `NTFY_SEND_ALLOW_REINSTALL=true` for a deliberate full reinstall. |
| `update.sh` refuses: "not installed" | No marker at `/opt/ntfy-send/.ntfy-send-install`. Run `install.sh`, or check that the paths were not moved by hand. |
| `update.sh` reports "already up to date" | Installed and new `VERSION` are equal. Nothing changed — this is the expected no-op. |
| Verification fails with a config error | `--dry-run` validates the `.env` (server URL, token present). Fix `/etc/ntfy-send/.env` and run `ntfy-send --dry-run "test"` again. |
| `ntfy-send --version` prints `dev` | The `VERSION` file next to the real script is missing. Reinstall or run `update.sh`; do not hand-edit the symlink. |
| `ntfy-send: command not found` after install | `/usr/local/bin` is not in `PATH` for this shell, or the symlink was removed. Check `ls -l /usr/local/bin/ntfy-send`. |

## Testing overrides

These exist so the installer can be tested without touching the real
system paths. They are not part of a normal install:

| Variable | Effect |
|---|---|
| `NTFY_SEND_ROOT` | Prefixes all paths, e.g. `/tmp/root` installs to `/tmp/root/opt/ntfy-send`. |
| `NTFY_SEND_INSTALL_DIR`, `NTFY_SEND_BIN_DIR`, `NTFY_SEND_CONFIG_DIR` | Override a single path (win over `NTFY_SEND_ROOT`). |
| `NTFY_SEND_TEST_INSTALL=true` | Skips the root check and the standard-path checks. |
| `NTFY_SEND_SOURCE_DIR` | Use this directory as the install/update source instead of the clone/download detection. |
| `NTFY_SEND_REF` | Git ref for the online download (default `main`). |
| `NTFY_SEND_ALLOW_REINSTALL=true` | Let `install.sh` overwrite an existing install. |
| `NTFY_SEND_ALLOW_DOWNGRADE=true` | Let `update.sh` downgrade (same as `--allow-downgrade`). |

Example (what the test suite does):

```bash
NTFY_SEND_ROOT=/tmp/ntfy-test NTFY_SEND_TEST_INSTALL=true ./install.sh
```
