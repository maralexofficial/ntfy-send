# Installation, migration, update and uninstallation

## Canonical paths

| Purpose | Canonical path |
|---|---|
| Program files | `/opt/ntfy-send/` (`ntfy-send.sh`, `lib/*.sh`, `ssh-login-notify.sh`, `bootstrap.sh`, `install.sh`, `update.sh`, `uninstall.sh`, `migrate.sh`, `VERSION`, `.env.example`) |
| `ntfy-send` command | `/usr/local/bin/ntfy-send` (symlink to `/opt/ntfy-send/ntfy-send.sh`) |
| `ssh-login-notify` command | `/usr/local/bin/ssh-login-notify` (symlink to `/opt/ntfy-send/ssh-login-notify.sh`) |
| Configuration (contains the token) | `/etc/ntfy-send/.env` (mode `0600`) |
| Update backups | `/opt/ntfy-send/backup/<timestamp>/` |
| Migration backups | `/opt/ntfy-send/backup/migrate-<timestamp>/` |
| SSH session state (login epochs) | `/run/ntfy-send/` (fallback `/tmp/ntfy-send/`) |
| Known SSH hosts | `/var/lib/ntfy-send/known-ips` |
| Ownership marker | `/opt/ntfy-send/.ntfy-send-install` (first line `ntfy-send:system:v1`) |

The marker proves the directory is an ntfy-send installation. The
installer and updater refuse to adopt or delete a directory without
it. Upgrades preserve the configuration and the history (backups).

`ntfy-send.sh` is the entrypoint and sources its implementation
from `lib/` next to the real script (`lib/help.sh`,
`lib/validate.sh`, `lib/config.sh`, `lib/args.sh`, `lib/send.sh`).
The `lib/` directory belongs to the installation: copying
`ntfy-send.sh` on its own is not a supported installation, and a
missing library is reported with a clear error (only `--version`
works without `lib/`). Install, update, migrate and uninstall
handle `lib/` together with the other program files.

> **Legacy path:** older manual installs used `/usr/bin/ntfy-send`
> and `/usr/bin/ssh-login-notify`. Do not install over them with
> `install.sh` — that would leave two installations side by side
> while PAM keeps calling the old script. Use `migrate.sh` instead
> (see [Migrating an existing installation](#migrating-an-existing-installation)).
> `ssh-login-notify.sh` also falls back to `/usr/bin/ntfy-send` when
> `/usr/local/bin/ntfy-send` is missing.

## Release channels: stable by default, dev only on request

Development happens on `main`; production runs tagged releases. A
push to `main` never changes an installed host by itself. Online
install/update/migrate therefore go through `bootstrap.sh` — the
one release-channel mechanism — which defaults to the **latest
stable GitHub Release**, verified against the release `SHA256SUMS`
asset before anything is installed, and then runs
`install.sh`/`update.sh`/`migrate.sh` from the extracted tree:

| Selection | Payload | Verified |
|---|---|---|
| *(default)* | Latest stable GitHub Release | SHA-256 against `SHA256SUMS` |
| `--version vX.Y.Z` | Exactly that stable release (pin; in `bootstrap.sh update` also the explicit rollback) | SHA-256 against `SHA256SUMS` |
| `--channel dev` | `main` branch archive | No — development state, not for production |
| `NTFY_SEND_REF=<ref>` (or positional `ref` in `bootstrap.sh update`/`migrate`) | That git ref archive | No — legacy expert override, overrides the channel selection |

Environment equivalents: `NTFY_SEND_CHANNEL=stable|dev`,
`NTFY_SEND_VERSION=vX.Y.Z`, and `NTFY_SEND_REPO=owner/repo` for a
fork. Without `NTFY_SEND_REPO`, `bootstrap.sh` derives the
`owner/repo` slug from the `origin` of the git clone it runs in or
near (https, ssh and SSH-alias remote forms), so a fork clone
downloads from the fork; without a clone, or with an origin that
does not parse as `owner/repo`, it uses the documented default
`maralexofficial/ntfy-send`. `NTFY_SEND_REPO` always wins. `--version` cannot be combined with `--channel dev`, and
invalid channel/version values are rejected before anything changes.

**Fail-closed:** when no stable release exists, the release has no
`ntfy-send-<version>.tar.gz` + `SHA256SUMS` assets, the checksum does
not match, or the GitHub API is unreachable, `bootstrap.sh` aborts with a
clear message and changes nothing. It never falls back to `main`
silently — following `main` always needs the explicit
`--channel dev`.

Note the one-liner shape: `bootstrap.sh` itself is fetched from the
latest release (`releases/latest/download/bootstrap.sh`), and the
installed payload is that verified stable release. Selection
flags/environment are consumed by `bootstrap.sh` and never
forwarded. `install.sh`, `update.sh` and `migrate.sh` are
local-tree only: from a git clone the clone is the source, and
piped on their own they refuse with a pointer at `bootstrap.sh`
(the old `main/install.sh | sudo bash` one-liners no longer work).

## Installation

### Option A: one-command install (recommended)

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install
```

This installs the latest stable release (SHA-256 verified), installs
the files and verifies the install (see below). To install a
specific release, pin it:

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install --version v1.0.0
```

To install the development state from `main` instead (unverified,
not for production):

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install --channel dev
```

### Option B: from a git clone

```bash
git clone https://github.com/maralexofficial/ntfy-send.git
cd ntfy-send
sudo bash install.sh
```

The installer detects the checkout in its own directory and installs
from it — no download is needed.

### What install.sh does

1. Refuses when `/opt/ntfy-send` is already installed (points at
   `update.sh`; `NTFY_SEND_ALLOW_REINSTALL=true` overrides this for
   an explicit full reinstall).
2. Copies the program files to `/opt/ntfy-send/` (scripts `0755`,
   `lib/*.sh`, `VERSION` and `.env.example` `0644`) and writes the
   ownership marker (`0600`).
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

## Migrating an existing installation

Installations from before the canonical layout (the old README told
you to copy the scripts to `/usr/bin/` by hand) are migrated with
`migrate.sh`, not with `install.sh` or `update.sh`. The three entry
paths stay separate: `install.sh` is for a fresh host, `migrate.sh`
moves a legacy manual install to the canonical layout, and
`update.sh` moves a canonical install to a newer version.

Preview first (changes nothing), then migrate. The payload defaults
to the latest stable release, SHA-256 verified; `--version vX.Y.Z`
pins a release and `--channel dev` follows `main` unverified (see
[Release channels](#release-channels-stable-by-default-dev-only-on-request)):

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- migrate --dry-run
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- migrate --yes
```

Or from a clone:

```bash
cd ntfy-send
sudo bash migrate.sh --dry-run
sudo bash migrate.sh
```

What `migrate.sh` does, in order:

1. Detects the legacy installation (`/usr/bin/ntfy-send`,
   `/usr/bin/ssh-login-notify`, `/etc/ntfy-send/.env`, and the PAM
   line in `/etc/pam.d/sshd`). When the canonical install already
   exists and nothing legacy remains, it exits `0` and changes
   nothing. When no legacy installation exists, it exits non-zero
   and points at `bootstrap.sh install`.
2. Prints a preview and asks for confirmation (default: no).
   `--dry-run` prints the preview and changes nothing. When stdin
   is piped and no terminal is available, it refuses and tells you
   to re-run with `--yes` instead of guessing.
3. Backs up the old `/usr/bin` files, `.env` and `/etc/pam.d/sshd`
   under `/opt/ntfy-send/backup/migrate-<timestamp>/` (the `.env`
   backup is mode `0600`).
4. Installs the canonical layout via `install.sh`, preserving the
   existing `/etc/ntfy-send/.env` byte-for-byte and setting its
   mode to `0600`.
5. Rewrites only the legacy PAM line in `/etc/pam.d/sshd` from
   `/usr/bin/ssh-login-notify` to `/usr/local/bin/ssh-login-notify`;
   every other line stays untouched. When no such line exists, none
   is added silently — the script prints the exact line to add.
6. Verifies the migrated install (`ntfy-send --version`,
   `ntfy-send --dry-run` with the preserved `.env`,
   `ssh-login-notify` executable, PAM line). On failure it reports
   the backup location and leaves the legacy files in place.
7. Only after verification, moves recognised legacy `/usr/bin`
   files into `backup/migrate-<timestamp>/moved-from-usr-bin/`.
   They are never deleted outright. A file that does not look like
   an ntfy-send legacy file (for example a symlink to somewhere
   unexpected) is warned about and left in place.

## Updating

Use `bootstrap.sh update` online (or `bash update.sh` from a
clone), never `install.sh`, to move an installed host to a new
version:

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update
```

This updates to the latest stable release (SHA-256 verified). Pin a
release with `--version vX.Y.Z`, or follow `main` unverified with
`--channel dev` (see
[Release channels](#release-channels-stable-by-default-dev-only-on-request)).

Or from a clone (the clone is the update source):

```bash
cd ntfy-send
sudo bash update.sh
```

What `update.sh` does:

1. Refuses when no installation exists (run `install.sh` first).
2. Shows `installed version -> new version`; when already up to date
   it exits `0` and changes nothing.
3. Refuses a downgrade unless `--allow-downgrade` is given, or the
   older release is pinned with `--version` (explicit rollback, see
   below).
4. Backs up the old program files (including `lib/`, when the old
   version has one) and a copy of `.env` under
   `/opt/ntfy-send/backup/<timestamp>/`.
5. Replaces the program files (including `lib/`), preserves `.env`,
   re-creates the symlinks. Updating from a pre-`lib/` version
   (1.2.x, standalone `ntfy-send.sh`) installs `lib/`; rolling back
   to such a version removes `lib/` again (it stays in the backup),
   so no leftover library disturbs the old standalone script.
6. Verifies with `--version` and `--dry-run`. On failure it prints
   the backup location; restore it manually if needed. It never
   deletes anything on failure.

### Rollback to an older release

Pinning an older stable release is the explicit rollback path — it
is allowed without `--allow-downgrade`, and the backup and
verification steps still run:

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update --version v1.0.0
```

A downgrade that is *not* pinned this way (dev channel, legacy ref,
clone) is still refused unless `--allow-downgrade` is given.

Compatibility note: `bootstrap.sh` always downloads the tarball and
runs the installer/updater of the *same* version from it, so the
update and rollback paths above always pair matching files. Do not
mix them by hand: an old (1.2.x) `install.sh`/`update.sh` does not
know `lib/` and would install a new `ntfy-send.sh` without its
libraries, which then fails with a clear "library not found" error
until `lib/` is installed by a matching installer.

The legacy positional ref still works for experts
(`bash bootstrap.sh update <ref> --allow-downgrade`, or
`NTFY_SEND_REF=<ref>`), but it downloads that git
ref unverified; prefer `--version`.

## Uninstallation

```bash
sudo bash /opt/ntfy-send/uninstall.sh
# or, after the symlinks are gone, the installed copy is gone too —
# keep the command above; there is no /usr/local/bin/ntfy-send-uninstall.
```

Default: removes the program files (including `lib/`) and the symlinks, **keeps**
`/etc/ntfy-send/.env` and the backups under
`/opt/ntfy-send/backup/`, so a later reinstall works without
re-entering the token.

Full removal (configuration and backups included):

```bash
sudo bash /opt/ntfy-send/uninstall.sh --purge --yes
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
| `ntfy-send` reports "library not found" | `lib/` next to the real script is missing or incomplete (for example `ntfy-send.sh` was copied on its own, or an old installer installed a new script). Reinstall or update with a matching installer so `lib/` is installed with it. |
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
| `NTFY_SEND_SOURCE_DIR` | Use this directory as the install/update source instead of the local-tree detection (set by `bootstrap.sh` for the extracted payload). |
| `NTFY_SEND_CHANNEL` | `bootstrap.sh` source channel: `stable` (default, latest stable release, SHA-256 verified) or `dev` (`main`, unverified). Same as `--channel`. |
| `NTFY_SEND_VERSION` | Pin a stable release `vX.Y.Z` for the `bootstrap.sh` download. Same as `--version`. |
| `NTFY_SEND_REPO` | GitHub repository slug `owner/repo` for the `bootstrap.sh` download. Wins over the slug derived from the local clone's `origin`; without either, the default is `maralexofficial/ntfy-send`. |
| `NTFY_SEND_REF` | Legacy expert override: git ref for the `bootstrap.sh` download, unverified; overrides the channel selection. |
| `NTFY_SEND_ALLOW_REINSTALL=true` | Let `install.sh` overwrite an existing install. |
| `NTFY_SEND_ALLOW_DOWNGRADE=true` | Let `update.sh` downgrade (same as `--allow-downgrade`). |
| `NTFY_SEND_OLD_BIN_DIR` | Legacy binary directory for `migrate.sh` (default `/usr/bin`, prefixed by `NTFY_SEND_ROOT`). |
| `NTFY_SEND_CONFIG_FILE` | `.env` file path for `migrate.sh` (must be named `.env`; default `/etc/ntfy-send/.env`). |
| `NTFY_SEND_PAM_FILE` | PAM file for `migrate.sh` (default `/etc/pam.d/sshd`, prefixed by `NTFY_SEND_ROOT`). |
| `NTFY_SEND_MIGRATE_TIMESTAMP` | Fixed timestamp for the migration backup directory name (tests). |

Example (what the test suite does):

```bash
NTFY_SEND_ROOT=/tmp/ntfy-test NTFY_SEND_TEST_INSTALL=true bash install.sh
```
