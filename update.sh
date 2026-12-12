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
#   3. Refuses a downgrade unless --allow-downgrade is given.
#   4. Backs up the old program files and a copy of .env under
#      /opt/ntfy-send/backup/<timestamp>/.
#   5. Replaces the program files, preserving .env, and re-creates
#      the symlinks.
#   6. Verifies the update with --version and a --dry-run (no real
#      notification is sent). On failure it reports the backup
#      location for a manual restore.
# No user data is deleted and no secret is written to any log.
#
# Usage: update.sh [ref] [--allow-downgrade]
#   ref               Git ref to update from (default: main, or
#                     $NTFY_SEND_REF). Ignored when the update runs
#                     from a git clone (the clone is the source).
#
# Testing overrides (see docs/INSTALL.md): NTFY_SEND_ROOT,
# NTFY_SEND_INSTALL_DIR / NTFY_SEND_BIN_DIR / NTFY_SEND_CONFIG_DIR,
# NTFY_SEND_TEST_INSTALL=true, NTFY_SEND_SOURCE_DIR.

REPOSITORY="https://github.com/maralexofficial/ntfy-send"
ROOT="${NTFY_SEND_ROOT:-}"
INSTALL_DIR="${NTFY_SEND_INSTALL_DIR:-${ROOT}/opt/ntfy-send}"
BIN_DIR="${NTFY_SEND_BIN_DIR:-${ROOT}/usr/local/bin}"
CONFIG_DIR="${NTFY_SEND_CONFIG_DIR:-${ROOT}/etc/ntfy-send}"
CONFIG_FILE="$CONFIG_DIR/.env"
REF="${NTFY_SEND_REF:-main}"
ALLOW_DOWNGRADE="${NTFY_SEND_ALLOW_DOWNGRADE:-false}"
TEST_UPDATE="${NTFY_SEND_TEST_INSTALL:-false}"
SOURCE_DIR_OVERRIDE="${NTFY_SEND_SOURCE_DIR:-}"
MARKER="$INSTALL_DIR/.ntfy-send-install"
MARKER_LINE="ntfy-send:system:v1"
TEMP_DIR=""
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

cleanup() {
  if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
trap cleanup EXIT

usage() {
  printf 'Usage: update.sh [ref] [--allow-downgrade]\n'
  printf '  ref               Git ref to update from (default: main).\n'
  printf '  --allow-downgrade Allow updating to an older version than the installed one.\n'
}

# Parse a small, fixed argument list. Anything else is rejected so a
# typo cannot silently change what is updated.
REF_FROM_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --allow-downgrade) ALLOW_DOWNGRADE=true; shift ;;
    --*) fail "Unknown option: $1. See update.sh --help." ;;
    *) [[ -z "$REF_FROM_ARG" ]] || fail "Only one ref may be given: $1"; REF_FROM_ARG="$1"; shift ;;
  esac
done
[[ -n "$REF_FROM_ARG" ]] && REF="$REF_FROM_ARG"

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
    fail "Run the updater as root: curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/update.sh | sudo bash"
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
# 1. Explicit override (tests). 2. The directory this script runs from,
#    when it holds a checkout AND is not the installed directory itself
#    (the installed copy is the old version, never the update source).
# 3. Download the tarball for $REF.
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
  command -v curl >/dev/null 2>&1 || fail "curl is required for online updates."
  info "Downloading ntfy-send from GitHub ($REF)..."
  TEMP_DIR="$(mktemp -d)"
  mkdir -p "$TEMP_DIR/source"
  ARCHIVE="$TEMP_DIR/ntfy-send.tar.gz"
  [[ "$REF" =~ ^[A-Za-z0-9._/-]+$ && "$REF" != *".."* ]] || fail "Invalid source ref: $REF"
  curl --fail --silent --show-error --location "$REPOSITORY/archive/$REF.tar.gz" -o "$ARCHIVE" || fail "Could not download the repository archive from GitHub."
  tar -xzf "$ARCHIVE" --strip-components=1 -C "$TEMP_DIR/source" || fail "Could not extract the downloaded repository archive."
  SOURCE_ROOT="$TEMP_DIR/source"
fi

for required in ntfy-send.sh ssh-login-notify.sh .env.example VERSION install.sh update.sh uninstall.sh migrate.sh; do
  [[ -f "$SOURCE_ROOT/$required" ]] || fail "Required file missing in source: $required"
done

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
  fail "Refusing downgrade from $INSTALLED_VERSION to $NEW_VERSION. Pass --allow-downgrade if you really mean it."
fi

# --- Backup ------------------------------------------------------------------
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$INSTALL_DIR/backup/$TIMESTAMP"
info "Backing up the current installation to $BACKUP_DIR"
install -d -m 0755 "$BACKUP_DIR"
for backup_file in ntfy-send.sh ssh-login-notify.sh install.sh update.sh uninstall.sh migrate.sh VERSION .env.example .ntfy-send-install; do
  if [[ -f "$INSTALL_DIR/$backup_file" ]]; then
    cp -a "$INSTALL_DIR/$backup_file" "$BACKUP_DIR/$backup_file"
  fi
done
if [[ -f "$CONFIG_FILE" ]]; then
  cp -a "$CONFIG_FILE" "$BACKUP_DIR/.env"
  chmod 0600 "$BACKUP_DIR/.env" 2>/dev/null || true
fi

# --- Replace program files (the .env is never touched) -----------------------
for script in ntfy-send.sh ssh-login-notify.sh install.sh update.sh uninstall.sh migrate.sh; do
  install -m 0755 "$SOURCE_ROOT/$script" "$INSTALL_DIR/$script"
done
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
