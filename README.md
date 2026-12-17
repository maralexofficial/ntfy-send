# ntfy-send

A lightweight ntfy addon that sends notifications to your ntfy server
directly from the shell.

Perfect for:

- 🔔 System notifications
- 🖥️ Server monitoring
- 🔐 SSH login alerts
- ⚙️ Automation & scripting

Example:

```bash
ntfy-send alerts "Disk full" "Only 2 GB left on /" --prio=high --tags=warning,disk
```

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Canonical paths](#canonical-paths)
- [Configuration](#configuration)
- [CLI reference](#cli-reference)
- [Usage examples](#usage-examples)
- [SSH login notifications](#ssh-login-notifications)
- [Uninstallation](#uninstallation)
- [Development and releases](#development-and-releases)
- [Documentation](#documentation)
- [License](#license)

## Features

- Send a notification with one command: message, optional topic and title.
- Priority as a number (`1`–`5`) or a name (`min`, `low`, `default`,
  `high`, `max`, `urgent`).
- Tags, click URL, delivery delay, Markdown, attachment, icon and
  ntfy actions via options.
- Message from an argument or from stdin (pipe a command into it).
- `--dry-run` prints the request without sending it (token redacted).
- SSH login/logout notifications via a PAM hook
  (`ssh-login-notify.sh`), with session duration, root-login urgency
  and a new-IP warning.
- Installer, migrator, updater and uninstaller (`install.sh`,
  `migrate.sh`, `update.sh`, `uninstall.sh`): canonical install
  under `/opt/ntfy-send` with
  symlinks in `/usr/local/bin`, version checks, backups and
  configuration preservation.
- Configuration parsed as data, never executed as shell code.
- Input validation: server URL, topic names, priorities and header
  values are checked; CR/LF header injection is rejected.
- Clear errors on stderr and a non-zero exit code on failure; `curl`
  timeouts so a hung server never blocks a script.

## Requirements

- Linux with Bash 4.4 or newer.
- `curl` for sending notifications.
- An ntfy server and an access token for it.
- `logger` (util-linux) for `ssh-login-notify.sh` failure logging —
  present on virtually every Linux system.

## Installation

### Option A: one-command install (recommended)

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install
```

`bootstrap.sh` is the one online entry point: it downloads the
**latest stable GitHub Release** by default, SHA-256 verified
against the release `SHA256SUMS`, and runs the installer from the
extracted tree. Pin a release with
`sudo bash -s -- install --version v1.0.0`, or follow the
development state on `main` (unverified, not for production) with
`sudo bash -s -- install --channel dev`. When no stable release
exists the bootstrap fails closed instead of silently falling back
to `main`. `install.sh`/`update.sh`/`migrate.sh` themselves are
local-tree only (git clone or extracted payload).
See [Installation](docs/INSTALL.md).

### Option B: from a git clone

```bash
git clone https://github.com/maralexofficial/ntfy-send.git
cd ntfy-send
sudo bash install.sh
```

`install.sh` copies the program files (including `lib/`, the
libraries `ntfy-send.sh` sources — they belong to the installation,
so copying `ntfy-send.sh` on its own is not a supported install)
to `/opt/ntfy-send/`, links
them into `/usr/local/bin/`, creates `/etc/ntfy-send/.env` from
`.env.example` only when it does not exist yet, and verifies the
install with `--version` and `--dry-run`. Re-running it over an
existing install is refused — use `bootstrap.sh update` (or
`bash update.sh` from a clone) for updates. An
existing legacy manual install (`/usr/bin/ntfy-send`) is moved to
the canonical layout with `migrate.sh` instead — see
[Migrating an existing installation](docs/INSTALL.md#migrating-an-existing-installation).

### Configure and test

```bash
sudo nano /etc/ntfy-send/.env
ntfy-send --dry-run "Test message"
ntfy-send "Hello from ntfy-send"
ntfy-send --version
```

Set at least `SERVER`, `TOKEN` and `DEFAULT_TOPIC` in
`/etc/ntfy-send/.env`. See [Configuration](#configuration). The first
`ntfy-send` command sends nothing; the second sends a real
notification to the default topic.

To update an installed host later:

```bash
curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update
```

`bootstrap.sh update` updates to the latest stable release by
default (SHA-256 verified; `--version vX.Y.Z` pins a release and
doubles as the explicit rollback, `--channel dev` follows `main`
unverified).
It shows old → new version, does nothing when already up to date,
refuses unpinned downgrades unless `--allow-downgrade` is given,
backs up the old files under `/opt/ntfy-send/backup/<timestamp>/`
and preserves `.env`. See [Installation, migration, update and
uninstallation](docs/INSTALL.md).

## Canonical paths

| Purpose | Canonical path |
|---|---|
| Program files | `/opt/ntfy-send/` (`ntfy-send.sh`, `lib/*.sh`, `ssh-login-notify.sh`, `bootstrap.sh`, `install.sh`, `migrate.sh`, `update.sh`, `uninstall.sh`, `VERSION`) |
| `ntfy-send` command | `/usr/local/bin/ntfy-send` (symlink) |
| `ssh-login-notify` command | `/usr/local/bin/ssh-login-notify` (symlink) |
| Configuration (contains the token) | `/etc/ntfy-send/.env` |
| Update backups | `/opt/ntfy-send/backup/<timestamp>/` |
| SSH session state (login epochs) | `/run/ntfy-send/` (fallback `/tmp/ntfy-send/`) |
| Known SSH hosts | `/var/lib/ntfy-send/known-ips` |
| PAM hook | `/etc/pam.d/sshd` (one `pam_exec.so` line, see below) |

Older manual installs used `/usr/bin/ntfy-send` and
`/usr/bin/ssh-login-notify`. Move them to the canonical layout with
`migrate.sh` (backup, preserved `.env`, PAM line rewritten, old
files moved into the backup) — see
[Migrating an existing installation](docs/INSTALL.md#migrating-an-existing-installation).

## Configuration

```dotenv
TOKEN=tk_replace_with_your_token
SERVER=https://ntfy.example.net
DEFAULT_TOPIC=alerts
```

| Variable | Required | Description |
|---|---|---|
| `SERVER` | Yes | ntfy server URL, e.g. `https://ntfy.example.net`. |
| `TOKEN` | Yes | ntfy access token (Bearer authentication). |
| `DEFAULT_TOPIC` | When no topic is given | Default topic. |

The env file path defaults to `/etc/ntfy-send/.env` and can be
overridden with the `NTFY_ENV_FILE` environment variable. The file is
parsed as data, never sourced — only the three keys above are
recognised. Keep it at `0600`: it contains the token.

See the [configuration reference](docs/CONFIGURATION.md) for parsing
rules, validation and permissions.

## CLI reference

```text
ntfy-send [topic|DEFAULT] [title] "message" [options]
```

| Option | Description |
|---|---|
| `--topic=NAME` | Publish to topic `NAME` (overrides the positional topic). |
| `--prio=VALUE` | Priority `1`–`5` or `min`, `low`, `default`, `high`, `max`, `urgent`. |
| `--tags=LIST` | Comma-separated tags, e.g. `--tags=warning,disk`. |
| `--click=URL` | URL opened when the notification is clicked. |
| `--delay=VALUE` | Delivery delay, e.g. `30s`, `5m`, `1h`. |
| `--markdown` | Render the message as Markdown. |
| `--attach=URL` | URL of an attachment. |
| `--icon=URL` | URL of an icon. |
| `--actions=VALUE` | ntfy actions, e.g. `"view, Open, https://example.com"`. |
| `--dry-run` | Print the request without sending it (token redacted). |
| `--version` | Print the version and exit. |
| `-h`, `--help` | Print the full help and exit. |

The message can also come from stdin: `ntfy-send -` or piped input
with no message argument. See the [usage guide](docs/USAGE.md) for
the full reference, examples and exit codes.

## Usage examples

```bash
# Simple message to the default topic
ntfy-send "Backup finished"

# Topic, title, priority and tags
ntfy-send alerts "Disk full" "Only 2 GB left on /" --prio=high --tags=warning,disk

# Explicit default topic
ntfy-send DEFAULT "Deploy done" "Version 1.2.3 is live" --tags=deploy

# Custom topic via option
ntfy-send --topic=alerts --prio=5 --tags=urgent "Something broke"

# Message from stdin
echo "Server rebooted" | ntfy-send alerts "Reboot"

# Clickable, delayed, Markdown notification
ntfy-send alerts "Deploy" "See the **release notes**." \
  --click=https://example.com/releases --delay=5m --markdown

# Check what would be sent, without sending anything
ntfy-send --dry-run "Test message"
```

## SSH login notifications

`ssh-login-notify.sh` sends a notification on every SSH login
(priority 3, tags `login,ssh`) and logout (priority 2, tags
`logout,ssh`). Add the hook at the end of `/etc/pam.d/sshd`:

```text
session optional pam_exec.so /usr/local/bin/ssh-login-notify
```

`optional` means a missing or failing script never blocks a login.
Failures are logged with `logger -t ssh-login-notify`.

Extras, all best-effort and never login-blocking:

- **Session duration:** the logout message ends with `Session
  lasted 2h 13m.` when the login was recorded (state in
  `/run/ntfy-send/`, fallback `/tmp/ntfy-send/`).
- **Root logins:** priority 5 (`urgent`), tags include `root`, title
  and message flag them as `ROOT`.
- **New-IP warning:** the first login from an unknown remote host
  sends a priority-4 warning, tags it `new-ip` and records the host
  in `/var/lib/ntfy-send/known-ips`. Disable with
  `NTFY_NEW_IP_WARNING=false`.

Failed logins are deliberately **not** reported from the PAM hook —
a `pam_exec` auth hook cannot tell a failed attempt from a
successful one (see [SSH login notifications](docs/SSH.md) for the
reasoning and the `fail2ban`/`journalctl` alternative).

> **Warning:** keep a second, already-open SSH session while editing
> `/etc/pam.d/sshd`. A mistake in a PAM file can lock out SSH access.

See [SSH login notifications](docs/SSH.md).

## Uninstallation

```bash
sudo bash /opt/ntfy-send/uninstall.sh
```

This removes the program files (including `lib/`) and the symlinks and keeps
`/etc/ntfy-send/.env` and the backups, so a later reinstall works
without re-entering the token. For a full removal (configuration
and backups included):

```bash
sudo bash /opt/ntfy-send/uninstall.sh --purge --yes
```

Then remove the `pam_exec.so` line from `/etc/pam.d/sshd` again.
See [Installation, migration, update and uninstallation](docs/INSTALL.md).

## Development and releases

Run the checks:

```bash
bash -n ntfy-send.sh lib/*.sh ssh-login-notify.sh bootstrap.sh install.sh migrate.sh update.sh uninstall.sh scripts/build-release.sh tests/run.sh tests/install.sh tests/migrate.sh tests/channel.sh tests/build-release.sh tests/lib/harness.sh tests/run/*.sh tests/channel/*.sh
shellcheck ntfy-send.sh lib/*.sh ssh-login-notify.sh bootstrap.sh install.sh migrate.sh update.sh uninstall.sh scripts/build-release.sh tests/run.sh tests/install.sh tests/migrate.sh tests/channel.sh tests/build-release.sh tests/lib/harness.sh tests/run/*.sh tests/channel/*.sh
bash tests/run.sh
bash tests/install.sh
bash tests/migrate.sh
bash tests/channel.sh
bash tests/build-release.sh
python3 scripts/guard.py .
```

`tests/run.sh` uses a mock `curl` placed earlier in `PATH`, so it
needs no network and no real ntfy server. `tests/install.sh` runs
the installer, updater and uninstaller against temporary paths
(never the real `/opt` or `/usr/local/bin`), and `tests/migrate.sh`
runs the migration against a legacy-install fixture in a temporary
root, and `tests/channel.sh` exercises the `bootstrap.sh`
stable/dev/pin download selection against a mock GitHub API
(no network), and
`tests/build-release.sh` builds the release artifact into temp
directories and checks its contents, modes and reproducibility.
All suites share one harness (`tests/lib/harness.sh`); the
`run` and `channel` sections live in `tests/run/<topic>.sh` and
`tests/channel/<topic>.sh` and are sourced by their entry points
in order, so `bash tests/run.sh` and `bash tests/channel.sh`
still run the complete suites. CI runs the same
checks on every push
(`.github/workflows/ci.yml`).

Releases are tag-driven: pushing a tag `v*` (matching `VERSION`)
triggers the Release workflow, which runs the checks and tests and
then calls `bash scripts/build-release.sh` to build
`ntfy-send-<version>.tar.gz` + `bootstrap.sh` + `SHA256SUMS` before publishing the
GitHub Release. A manual release uses exactly the same build
script, so both paths produce identical artifacts. See [docs/RELEASING.md](docs/RELEASING.md)
and [CHANGELOG.md](CHANGELOG.md).

## Documentation

- [Installation, migration, update and uninstallation](docs/INSTALL.md)
- [Configuration reference](docs/CONFIGURATION.md)
- [Usage and CLI reference](docs/USAGE.md)
- [Security](docs/SECURITY.md)
- [SSH login notifications](docs/SSH.md)
- [Changelog](CHANGELOG.md)

## License

MIT. See [LICENSE](LICENSE).
