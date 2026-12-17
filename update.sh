#!/usr/bin/env bash
set -Eeuo pipefail

# ntfy-send updater.
#
# Updates an existing system installation in place. This is the only
# supported way to move an installed host from one version to another:
# re-running install.sh on an existing installation is refused.
#
# What update.sh does, in order:
#   1. Refuses when no installation (ownership marker) exists.
#   2. Shows installed version -> new version; already up to date
#      exits 0 without changing anything.
#   3. Refuses a downgrade unless --allow-downgrade is given or an
#      older release is pinned with --version (explicit rollback).
#   4. Backs up the old program files (including lib/, when the old
#      version has one) and a copy of .env under
#      /opt/ntfy-send/backup/<timestamp>/.
#   5. Replaces the program files (including lib/, which belongs to
#      the installation), preserving .env, and re-creates the
#      symlinks. Updating from a pre-lib version (1.2.x, standalone
#      ntfy-send.sh) installs lib/; rolling back to such a version
#      removes lib/ again (it is in the backup), so no leftover
#      library can disturb the old standalone script.
#   6. Verifies the update with --version and a --dry-run (no real
#      notification is sent). On failure it reports the backup
#      location for a manual restore.
# No user data is deleted and no secret is written to any log.
#
# Usage: bash update.sh [--allow-downgrade]
#   Local-tree only: run from a git clone, or let bootstrap.sh
#   download and verify the release payload and run this script
#   from the extracted tree (bootstrap.sh update [--version vX.Y.Z]
#   [--channel dev] [ref]). A verified pinned release is signalled
#   by bootstrap.sh via NTFY_SEND_PINNED_RELEASE and allows the
#   explicit rollback downgrade. Piped on its own, or run from the
#   installed directory without a source tree, this script refuses
#   and points at bootstrap.sh.
#
# Testing overrides (see docs/INSTALL.md): NTFY_SEND_ROOT,
# NTFY_SEND_INSTALL_DIR / NTFY_SEND_BIN_DIR / NTFY_SEND_CONFIG_DIR,
# NTFY_SEND_TEST_INSTALL=true, NTFY_SEND_SOURCE_DIR.

ROOT="${NTFY_SEND_ROOT:-}"
INSTALL_DIR="${NTFY_SEND_INSTALL_DIR:-${ROOT}/opt/ntfy-send}"
BIN_DIR="${NTFY_SEND_BIN_DIR:-${ROOT}/usr/local/bin}"
CONFIG_DIR="${NTFY_SEND_CONFIG_DIR:-${ROOT}/etc/ntfy-send}"
CONFIG_FILE="$CONFIG_DIR/.env"
PINNED_RELEASE="${NTFY_SEND_PINNED_RELEASE:-}"
ALLOW_DOWNGRADE="${NTFY_SEND_ALLOW_DOWNGRADE:-false}"
TEST_UPDATE="${NTFY_SEND_TEST_INSTALL:-false}"
SOURCE_DIR_OVERRIDE="${NTFY_SEND_SOURCE_DIR:-}"
MARKER="$INSTALL_DIR/.ntfy-send-install"
MARKER_LINE="ntfy-send:system:v1"
BACKUP_DIR=""

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

updater_error_trap() {
  local exit_code=$?
  trap - ERR
  fail "Update stopped after an unexpected command failure (exit code $exit_code). Review the preceding output."
}
updater_signal_trap() {
  local signal="$1" exit_code="$2"
  trap - "$signal"
  warn "Update aborted by $signal."
  exit "$exit_code"
}
trap updater_error_trap ERR
trap 'updater_signal_trap INT 130' INT
trap 'updater_signal_trap TERM 143' TERM

usage() {
  cat <<'EOF'
Usage: bash update.sh [--allow-downgrade]

Update an existing ntfy-send installation in place from the local
tree this script runs in (git clone or extracted release payload).

Online updates go through bootstrap.sh, the one release-channel
mechanism (stable by default, SHA-256 verified; --version vX.Y.Z
pins a release and is the explicit rollback, --channel dev follows
main unverified, a positional ref is the legacy unverified
override):
  curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update

Options:
  --allow-downgrade
                   Allow updating to an older version than the
                   installed one (not needed for a pinned release
                   via bootstrap.sh update --version vX.Y.Z).
EOF
}

# Parse a small, fixed argument list. Anything else is rejected so a
# typo cannot silently change what is updated.
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --allow-downgrade) ALLOW_DOWNGRADE=true; shift ;;
    --channel|--channel=*|--version|--version=*)
      fail "Source selection moved to bootstrap.sh: curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update $1" ;;
    --*) fail "Unknown option: $1. See bash update.sh --help." ;;
    *) fail "Unexpected argument: $1. A legacy ref is given to bootstrap.sh: bash bootstrap.sh update $1" ;;
  esac
done
if [[ -n "$PINNED_RELEASE" && ! "$PINNED_RELEASE" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  fail "Invalid NTFY_SEND_PINNED_RELEASE: $PINNED_RELEASE (expected vX.Y.Z, set by bootstrap.sh)"
fi

# compare_versions A B: prints -1 if A < B, 0 if equal, 1 if A > B.
# Only plain MAJOR.MINOR.PATCH is accepted.
compare_versions() {
  local a="$1" b="$2" i a_part b_part
  local -a a_parts b_parts
  IFS='.' read -r -a a_parts <<< "$a"
  IFS='.' read -r -a b_parts <<< "$b"
  for i in 0 1 2; do
    a_part="${a_parts[$i]:-0}"
    b_part="${b_parts[$i]:-0}"
    [[ "$a_part" =~ ^[0-9]+$ && "$b_part" =~ ^[0-9]+$ ]] || fail "Invalid version component in '$a' or '$b'."
    if [[ "$a_part" -lt "$b_part" ]]; then printf '%s' '-1'; return 0; fi
    if [[ "$a_part" -gt "$b_part" ]]; then printf '%s' '1'; return 0; fi
  done
  printf '%s' '0'
}

if [[ "$(uname -s)" != "Linux" ]]; then fail "ntfy-send currently supports Linux only."; fi

if [[ "$TEST_UPDATE" != "true" ]]; then
  [[ "$INSTALL_DIR" == "/opt/ntfy-send" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
  [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/ntfy-send" ]] || fail "Refusing overridden system paths outside test mode."
  if [[ "$(id -u)" -ne 0 ]]; then
    fail "Run the updater as root: curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update"
  fi
fi

for command_name in bash tar install ln readlink; do
  command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done

# --- Require an existing installation ----------------------------------------
if [[ ! -f "$MARKER" || "$(head -n 1 "$MARKER")" != "$MARKER_LINE" ]]; then
  fail "ntfy-send is not installed at $INSTALL_DIR (no ownership marker). Run install.sh first."
fi
[[ -f "$INSTALL_DIR/VERSION" ]] || fail "Installed VERSION file is missing: $INSTALL_DIR/VERSION"
INSTALLED_VERSION="$(tr -d '[:space:]' < "$INSTALL_DIR/VERSION")"
[[ "$INSTALLED_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid installed version: '$INSTALLED_VERSION'"

# --- Resolve the source ------------------------------------------------------
# 1. Explicit override (tests, bootstrap.sh). 2. The directory this
#    script runs from, when it holds a checkout AND is not the
#    installed directory itself (the installed copy is the old
#    version, never the update source). No download here: online
#    entry is bootstrap.sh.
SOURCE_ROOT=""
if [[ -n "$SOURCE_DIR_OVERRIDE" ]]; then
  SOURCE_ROOT="$SOURCE_DIR_OVERRIDE"
else
  SCRIPT_PATH="${BASH_SOURCE[0]:-}"
  if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
    INSTALL_REAL="$(cd -- "$INSTALL_DIR" && pwd -P)"
    if [[ "$SCRIPT_DIR" != "$INSTALL_REAL" && -x "$SCRIPT_DIR/ntfy-send.sh" && -f "$SCRIPT_DIR/.env.example" && -f "$SCRIPT_DIR/VERSION" ]]; then
      SOURCE_ROOT="$SCRIPT_DIR"
    fi
  fi
fi

if [[ -z "$SOURCE_ROOT" ]]; then
  fail "No local ntfy-send source tree found. update.sh is local-tree only and the installed copy is never its own update source; for online updates use bootstrap.sh: curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- update"
fi

for required in ntfy-send.sh ssh-login-notify.sh .env.example VERSION bootstrap.sh install.sh update.sh uninstall.sh migrate.sh; do
  [[ -f "$SOURCE_ROOT/$required" ]] || fail "Required file missing in source: $required"
done
# A source whose ntfy-send.sh loads lib/*.sh must ship all of them;
# a pre-lib source (1.2.x rollback) ships none and needs none.
SOURCE_HAS_LIB=false
if grep -q 'lib/help\.sh' "$SOURCE_ROOT/ntfy-send.sh"; then
  SOURCE_HAS_LIB=true
  for required in lib/help.sh lib/validate.sh lib/config.sh lib/args.sh lib/send.sh; do
    [[ -f "$SOURCE_ROOT/$required" ]] || fail "Required file missing in source: $required"
  done
fi

NEW_VERSION="$(tr -d '[:space:]' < "$SOURCE_ROOT/VERSION")"
[[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid version in source VERSION file: '$NEW_VERSION'"

info "Installed version: $INSTALLED_VERSION"
info "New version:       $NEW_VERSION"

COMPARISON="$(compare_versions "$NEW_VERSION" "$INSTALLED_VERSION")"
if [[ "$COMPARISON" == "0" ]]; then
  success "ntfy-send is already up to date ($INSTALLED_VERSION). Nothing changed."
  exit 0
fi
if [[ "$COMPARISON" == "-1" && "$ALLOW_DOWNGRADE" != "true" ]]; then
  if [[ "$PINNED_RELEASE" == "v$NEW_VERSION" ]]; then
    info "Explicit rollback to pinned release $PINNED_RELEASE: downgrade from $INSTALLED_VERSION to $NEW_VERSION allowed by the pin."
  else
    fail "Refusing downgrade from $INSTALLED_VERSION to $NEW_VERSION. Pin the older release with bootstrap.sh update --version v$NEW_VERSION for an explicit rollback, or pass --allow-downgrade if you really mean it."
  fi
fi

# --- Backup ------------------------------------------------------------------
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$INSTALL_DIR/backup/$TIMESTAMP"
info "Backing up the current installation to $BACKUP_DIR"
install -d -m 0755 "$BACKUP_DIR"
for backup_file in ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh update.sh uninstall.sh migrate.sh VERSION .env.example .ntfy-send-install; do
  if [[ -f "$INSTALL_DIR/$backup_file" ]]; then
    cp -a "$INSTALL_DIR/$backup_file" "$BACKUP_DIR/$backup_file"
  fi
done
if [[ -e "$INSTALL_DIR/lib" || -L "$INSTALL_DIR/lib" ]]; then
  cp -a "$INSTALL_DIR/lib" "$BACKUP_DIR/lib"
fi
if [[ -f "$CONFIG_FILE" ]]; then
  cp -a "$CONFIG_FILE" "$BACKUP_DIR/.env"
  chmod 0600 "$BACKUP_DIR/.env" 2>/dev/null || true
fi

# --- Replace program files (the .env is never touched) -----------------------
for script in ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh update.sh uninstall.sh migrate.sh; do
  install -m 0755 "$SOURCE_ROOT/$script" "$INSTALL_DIR/$script"
done
# Libraries: replace lib/ as a whole (backed up above). A pre-lib
# rollback source leaves no lib/ behind.
if [[ -L "$INSTALL_DIR/lib" ]]; then rm -f -- "$INSTALL_DIR/lib"; fi
rm -rf -- "$INSTALL_DIR/lib"
if [[ "$SOURCE_HAS_LIB" == "true" ]]; then
  install -d -m 0755 "$INSTALL_DIR/lib"
  for lib_file in help.sh validate.sh config.sh args.sh send.sh; do
    install -m 0644 "$SOURCE_ROOT/lib/$lib_file" "$INSTALL_DIR/lib/$lib_file"
  done
fi
install -m 0644 "$SOURCE_ROOT/VERSION" "$INSTALL_DIR/VERSION"
install -m 0644 "$SOURCE_ROOT/.env.example" "$INSTALL_DIR/.env.example"

ln -sf "$INSTALL_DIR/ntfy-send.sh" "$BIN_DIR/ntfy-send"
ln -sf "$INSTALL_DIR/ssh-login-notify.sh" "$BIN_DIR/ssh-login-notify"

# --- Verification ------------------------------------------------------------
INSTALLED_AFTER="$("$BIN_DIR/ntfy-send" --version 2>/dev/null)" || fail "Verification failed: $BIN_DIR/ntfy-send --version did not run. Backup at $BACKUP_DIR — restore it manually if needed."
[[ "$INSTALLED_AFTER" == "ntfy-send $NEW_VERSION" ]] || fail "Verification failed: installed version is '$INSTALLED_AFTER', expected 'ntfy-send $NEW_VERSION'. Backup at $BACKUP_DIR — restore it manually if needed."
NTFY_ENV_FILE="$CONFIG_FILE" "$BIN_DIR/ntfy-send" --dry-run "ntfy-send test" >/dev/null 2>&1 || fail "Verification failed: $BIN_DIR/ntfy-send --dry-run did not succeed. Check $CONFIG_FILE. Backup at $BACKUP_DIR — restore it manually if needed."
[[ -x "$BIN_DIR/ssh-login-notify" ]] || fail "Verification failed: $BIN_DIR/ssh-login-notify is not executable. Backup at $BACKUP_DIR."

success "ntfy-send updated: $INSTALLED_VERSION -> $NEW_VERSION."
info "Backup of the previous installation: $BACKUP_DIR"
info "Configuration was preserved: $CONFIG_FILE"
