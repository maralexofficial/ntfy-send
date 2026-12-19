# Changelog

All notable changes to this project are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [1.3.0] - 2026-12-19

### Changed

- Comment cleanup per the comment policy (docs/ authoritative,
  comments only why): file headers shortened to purpose, invariant
  and docs reference, section banners and what-comments removed,
  test suites carry a short scenario header. No behaviour change.
  `scripts/guard.py` now warns on header blocks over 10 lines.

- `ntfy-send.sh` split by responsibility: the entrypoint (101 lines)
  resolves the real script path (symlink, PATH, clone, extracted
  tarball), answers `--version` without configuration, and sources
  `lib/help.sh`, `lib/validate.sh`, `lib/config.sh`, `lib/args.sh`
  and `lib/send.sh`. CLI flags, help text, env parsing as data,
  validation, `--dry-run` with redacted token, stdin message, exit
  codes and error texts are unchanged. **Breaking (manual copies):**
  `lib/` belongs to the installation and must stay next to
  `ntfy-send.sh`; copying the script on its own no longer works and
  fails with a clear "library not found" error. `install.sh`,
  `update.sh`, `migrate.sh` and `uninstall.sh` install, back up and
  remove `lib/` with the other program files; updating from 1.2.x
  installs `lib/`, rolling back to 1.2.x removes it again (kept in
  the update backup). The release tarball ships `lib/` (mode
  `0644`); `bootstrap.sh` and the script assets are unchanged.
  `ntfy-send.sh` is no longer on the code-guard allowlist.


- Test suites share one harness (`tests/lib/harness.sh`: counters,
  temp dir, assert helpers, summary) instead of five copies, and
  the `run`/`channel` sections moved to topic files under
  `tests/run/` and `tests/channel/`, sourced in order by the
  unchanged entry points `bash tests/run.sh` and
  `bash tests/channel.sh`. Test counts and output are unchanged.
  Code-guard thresholds tightened to warn 250 / fail 400 lines
  with the duplicate cap lowered 14 -> 0; the single-file installer
  entry points (`bootstrap.sh`, `install.sh`, `update.sh`,
  `migrate.sh`) are allowlisted with reason and expiry in
  `guard.json`.

- `bootstrap.sh` derives the repository slug from the `origin` of
  the local git clone it runs in or near (https, ssh and SSH-alias
  remote forms) when `NTFY_SEND_REPO` is not set, so a fork clone
  downloads from the fork on both the stable and the dev channel.
  `NTFY_SEND_REPO` always wins; without a clone, or with an origin
  that does not parse as `owner/repo`, the documented default
  `maralexofficial/ntfy-send` is used.

## [1.2.1] - 2026-12-15

### Changed

- Maintenance release: neutral wording in the code-guard workflow
  comment and restored executable bits on the release tooling.
  No functional changes; `bootstrap.sh` install/update/migrate
  behave exactly as in 1.2.0.

## [1.2.0] - 2026-12-15

### Added

- `bootstrap.sh`: the one online entry point and release-channel
  mechanism (`bash bootstrap.sh install|update|migrate`), following
  the wireguard-installer pattern. It downloads the latest stable
  release by default (SHA-256 verified, fail-closed),
  `--version vX.Y.Z` pins a release (update rollback),
  `--channel dev` follows `main` unverified, and the legacy
  `NTFY_SEND_REF`/positional ref override keeps working. Selection
  flags/environment are consumed by `bootstrap.sh` and never
  forwarded. `bootstrap.sh` is also a release asset
  (`releases/latest/download/bootstrap.sh`) and is covered by
  `SHA256SUMS` next to the tarball, together with `install.sh`,
  `update.sh` and `migrate.sh` as assets.

### Changed

- **Breaking (one-liners):** `install.sh`, `update.sh` and
  `migrate.sh` are local-tree only now; the channel logic that was
  duplicated verbatim in all three moved into `bootstrap.sh`. The
  old piped one-liners (`main/install.sh | sudo bash`, likewise
  `update.sh`/`migrate.sh`) no longer work — piped without a local
  tree the scripts refuse with a pointer at the new form:
  `curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install`
  (likewise `update` / `migrate --yes`). From a git clone,
  `bash install.sh` / `bash update.sh` / `bash migrate.sh` keep
  working unchanged. Installed trees now also carry `bootstrap.sh`
  in `/opt/ntfy-send/`.

- `scripts/build-release.sh`: the single release build for the
  workflow and manual releases. Verifies tag/`VERSION`/`CHANGELOG.md`
  agreement, builds the tarball from an explicit runtime allowlist
  (files in the tarball root, normalized modes, reproducible bytes),
  writes `SHA256SUMS` and extracts `RELEASE-NOTES.md` from the
  changelog. `tests/build-release.sh` covers it hermetically.

## [1.1.1] - 2026-12-14

### Fixed

- Unreadable env file (e.g. a normal user hitting the root-only
  `/etc/ntfy-send/.env`) now fails with a clear message naming the
  file and the way out (`sudo`, or `NTFY_ENV_FILE` with an own env
  file) instead of a raw Bash `Permission denied` line.
- `-v` is now accepted as an alias for `--version` (and, like
  `--version`/`--help`, needs no configuration).

## [1.1.0] - 2026-12-14

### Changed

- Development-vs.-production standard: the online download in
  `install.sh`, `update.sh` and `migrate.sh` now defaults to the
  latest stable GitHub Release, SHA-256 verified against the
  release `SHA256SUMS` asset, instead of the `main` branch.
  `--version vX.Y.Z` pins a release (in `update.sh` also the
  explicit rollback, allowed without `--allow-downgrade`),
  `--channel dev` follows `main` unverified, and
  `NTFY_SEND_CHANNEL` / `NTFY_SEND_VERSION` / `NTFY_SEND_REPO` are
  the environment equivalents. No stable release, missing assets
  or a checksum mismatch fails closed with no silent `main`
  fallback. `NTFY_SEND_REF` stays as a legacy unverified override.
  Running from a git clone is unchanged (the clone is the source).
  See `docs/INSTALL.md`.

### Added

- `tests/channel.sh`: hermetic mock-GitHub tests for the channel
  selection (stable latest, pin, dev, fail-closed cases, checksum
  mismatch, env overrides, pinned rollback, migrate online).
- Code-structure guard: `scripts/guard.py` + `guard.json`
  (warn 300 / fail 500 lines for this small shell project).

- `migrate.sh`: moves a legacy manual installation
  (`/usr/bin/ntfy-send`, `/usr/bin/ssh-login-notify`, legacy PAM
  line) to the canonical layout — dry-run preview, confirmation
  (default no, `--yes` for piped runs), backup under
  `/opt/ntfy-send/backup/migrate-<timestamp>/`, `.env` preserved
  byte-for-byte, only the PAM line rewritten, old files moved into
  the backup after verification, never deleted outright. See
  `docs/INSTALL.md`.
## [1.0.0] - 2026-12-10

### Added

- `install.sh`, `update.sh` and `uninstall.sh` (docker-watchdog
  style): canonical install under `/opt/ntfy-send`, symlinks in
  `/usr/local/bin`, config `/etc/ntfy-send/.env` (`0600`, never
  overwritten), ownership marker, version no-op and downgrade guard
  in `update.sh`, backups under `/opt/ntfy-send/backup/<timestamp>/`,
  `--purge` removal in `uninstall.sh`. See `docs/INSTALL.md`.
- SSH session duration: the logout message ends with `Session lasted
  2h 13m.` when the login was recorded (state in `/run/ntfy-send/`,
  fallback `/tmp/ntfy-send/`).
- Root logins are urgent (priority 5) and flagged as `ROOT` in title
  and message; root logouts keep priority 2 with the `root` tag.
- New-IP warning: the first login from an unknown remote host sends
  a priority-4 warning, tags it `new-ip` and records the host in
  `/var/lib/ntfy-send/known-ips` (disable with
  `NTFY_NEW_IP_WARNING=false`).
- New `ntfy-send` options: `--click=URL`, `--delay=VALUE`, `--markdown`,
  `--attach=URL`, `--icon=URL`, `--actions=VALUE`, `--dry-run` and
  `--version`; full `--help` output.
- Message from stdin: `ntfy-send -` or piped input with no message argument.
- Priority names for `--prio`: `min`, `low`, `default`, `high`, `max`,
  `urgent` (mapped to 1-5).
- `VERSION` file (`1.0.0`).
- `docs/CONFIGURATION.md`, `docs/USAGE.md`, `docs/SECURITY.md`,
  `docs/SSH.md`; README rewritten to the docker-watchdog template.
- `tests/run.sh` with a mock `curl` (no network needed) and
  `.github/workflows/ci.yml` (ShellCheck, `bash -n`, tests).
- `.github/workflows/release.yml`: pushing a tag `v*` (matching
  `VERSION`) runs the checks and tests, builds
  `ntfy-send-<version>.tar.gz` + `SHA256SUMS` and publishes the
  GitHub Release; see `docs/RELEASING.md`.

### Changed

- The env file is now parsed as data, never sourced: only `SERVER`,
  `TOKEN` and `DEFAULT_TOPIC` are recognised, unknown keys are ignored,
  quoted values and `export ` prefixes are supported. This fixes the
  previous `source "$ENV_FILE"` code-execution risk.
- Validation: `SERVER` must be an `http(s)` URL, topics must match
  `^[A-Za-z0-9_-]{1,64}$`, `--prio` accepts 1-5 or a name, and CR/LF
  characters are rejected in all header values (header injection).
- `curl` now uses `--connect-timeout 5 --max-time 15` and canonical
  `X-*` headers (`X-Title`, `X-Priority`, `X-Tags`, `X-Click`,
  `X-Delay`, `X-Markdown`, `X-Attach`, `X-Icon`, `X-Actions`).
- `ssh-login-notify.sh`: the timestamp is now part of the message, the
  service (`PAM_SERVICE`) and tty (`PAM_TTY`) are included,
  `NTFY_SEND_BIN` overrides the `ntfy-send` path (default is now
  `/usr/local/bin/ntfy-send` with a legacy `/usr/bin/ntfy-send`
  fallback), missing/non-executable `ntfy-send` and failed
  deliveries are logged with `logger -t ssh-login-notify`, unknown
  `PAM_TYPE` values exit 0.
- Canonical paths moved from `/usr/bin` to `/opt/ntfy-send` plus
  symlinks in `/usr/local/bin` (see `docs/INSTALL.md`); the old
  `/usr/bin` locations are legacy and are migrated by
  `migrate.sh`, not touched by `install.sh`.
- `ntfy-send --version` now resolves the symlink to the real script,
  so the installed command reports the real version instead of
  `dev`.
- `tests/install.sh` covers install/update/uninstall and
  `tests/migrate.sh` covers migration from a legacy-install fixture,
  both against temporary paths; `docs/INSTALL.md` and `docs/SSH.md`
  document the
  new behaviour. Failed logins are deliberately NOT reported from
  the PAM hook (see `docs/SSH.md` for the reasoning).
- `.env.example` is now commented and contains placeholders only.
- `.gitignore` ignores `.env` and `*.log`.

### Fixed

- README typos: `.ENV` is now `.env`, "enviremont" fixed; the empty
  Preface / Quick Overview / Usage sections are filled in.
- A lone `-` as the message argument was rejected as an unknown
  option; it is now the stdin marker again (found by the test suite:
  65 passed / 6 failed before the fix, 71 passed / 0 failed after).

## History (before this changelog)

- 2026-10-18 — Improve error handling for command-line options
  (`9a24c41`).
- 2026-10-18 — Improve error handling in `ntfy-send.sh` (`1a7a1f7`).
- 2026-10-18 — Add custom topic support to `ntfy-send.sh` (`3f56458`).
- 2026-10-18 — Add `TOKEN` variable to `.env.example` (`824de8b`).
- 2026-10-18 — Replace basic auth with `Bearer $TOKEN` authorization
  (`852fbd6`).
- 2025-01-15 — Repository created; initial `ntfy-send.sh`,
  `ssh-login-notify.sh` and README.
