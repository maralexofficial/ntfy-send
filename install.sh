#!/usr/bin/env bash
set -Eeuo pipefail

# ntfy-send installer.
#
# Installs ntfy-send system-wide:
#   program files  /opt/ntfy-send/ (ntfy-send.sh, lib/*.sh,
#                  ssh-login-notify.sh, bootstrap.sh, install.sh,
#                  update.sh, uninstall.sh, migrate.sh, VERSION)
#                  lib/ belongs to the installation: ntfy-send.sh
#                  sources lib/*.sh next to the real script.
#   symlinks       /usr/local/bin/ntfy-send,
#                  /usr/local/bin/ssh-login-notify
#   configuration  /etc/ntfy-send/.env (0600, created from .env.example
#                  only when missing, never overwritten)
#
# Local-tree only: run from a git clone (bash install.sh) or let
# bootstrap.sh download and verify the release payload and run this
# script from the extracted tree:
#   curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install
# Piped on its own without a local tree, this script refuses and
# points at bootstrap.sh. See docs/INSTALL.md.
#
# Re-running install.sh over an existing installation is refused by
# default: use update.sh for updates. Set NTFY_SEND_ALLOW_REINSTALL=true
# only for an explicit full reinstall.
#
# Testing overrides (see docs/INSTALL.md): NTFY_SEND_ROOT prefixes all
# paths, NTFY_SEND_INSTALL_DIR / NTFY_SEND_BIN_DIR /
# NTFY_SEND_CONFIG_DIR override single paths, NTFY_SEND_TEST_INSTALL=true
# skips the root and standard-path checks, NTFY_SEND_SOURCE_DIR forces a
# source directory instead of the clone/download detection.

ROOT="${NTFY_SEND_ROOT:-}"
INSTALL_DIR="${NTFY_SEND_INSTALL_DIR:-${ROOT}/opt/ntfy-send}"
BIN_DIR="${NTFY_SEND_BIN_DIR:-${ROOT}/usr/local/bin}"
CONFIG_DIR="${NTFY_SEND_CONFIG_DIR:-${ROOT}/etc/ntfy-send}"
CONFIG_FILE="$CONFIG_DIR/.env"
ALLOW_REINSTALL="${NTFY_SEND_ALLOW_REINSTALL:-false}"
TEST_INSTALL="${NTFY_SEND_TEST_INSTALL:-false}"
SOURCE_DIR_OVERRIDE="${NTFY_SEND_SOURCE_DIR:-}"
MARKER="$INSTALL_DIR/.ntfy-send-install"
MARKER_LINE="ntfy-send:system:v1"

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

installer_error_trap() {
  local exit_code=$?
  trap - ERR
  fail "Installation stopped after an unexpected command failure (exit code $exit_code). Review the preceding output."
}
installer_signal_trap() {
  local signal="$1" exit_code="$2"
  trap - "$signal"
  warn "Installation aborted by $signal."
  exit "$exit_code"
}
trap installer_error_trap ERR
trap 'installer_signal_trap INT 130' INT
trap 'installer_signal_trap TERM 143' TERM

usage() {
  cat <<'EOF'
Usage: bash install.sh

Install ntfy-send system-wide (/opt/ntfy-send, symlinks in
/usr/local/bin, config /etc/ntfy-send/.env) from the local tree
this script runs in (git clone or extracted release payload).

Online installation goes through bootstrap.sh, the one
release-channel mechanism (stable by default, SHA-256 verified;
--version vX.Y.Z pins a release, --channel dev installs main
unverified):
  curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --channel|--channel=*|--version|--version=*)
      fail "Source selection moved to bootstrap.sh: curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install $1" ;;
    *) fail "Unknown argument: $1. See bash install.sh --help." ;;
  esac
done

if [[ "$(uname -s)" != "Linux" ]]; then fail "ntfy-send currently supports Linux only."; fi

if [[ "$TEST_INSTALL" != "true" ]]; then
  [[ "$INSTALL_DIR" == "/opt/ntfy-send" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
  [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/ntfy-send" ]] || fail "Refusing overridden system paths outside test mode."
  if [[ "$(id -u)" -ne 0 ]]; then
    fail "Run the installer as root: curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install"
  fi
fi

for command_name in bash tar install ln readlink; do
  command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done

# --- Resolve the source ------------------------------------------------------
# 1. Explicit override (tests, bootstrap.sh). 2. The directory this
#    script runs from, when it holds a checkout (git clone) or an
#    extracted release payload. There is no download here: online
#    entry is bootstrap.sh.
SOURCE_ROOT=""
if [[ -n "$SOURCE_DIR_OVERRIDE" ]]; then
  SOURCE_ROOT="$SOURCE_DIR_OVERRIDE"
else
  SCRIPT_PATH="${BASH_SOURCE[0]:-}"
  if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
    if [[ -x "$SCRIPT_DIR/ntfy-send.sh" && -f "$SCRIPT_DIR/.env.example" && -f "$SCRIPT_DIR/VERSION" ]]; then
      SOURCE_ROOT="$SCRIPT_DIR"
    fi
  fi
fi

if [[ -z "$SOURCE_ROOT" ]]; then
  fail "No local ntfy-send tree found next to install.sh. install.sh is local-tree only; for online installation use bootstrap.sh: curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install"
fi

for required in ntfy-send.sh lib/help.sh lib/validate.sh lib/config.sh lib/args.sh lib/send.sh ssh-login-notify.sh .env.example VERSION bootstrap.sh install.sh update.sh uninstall.sh migrate.sh; do
  [[ -f "$SOURCE_ROOT/$required" ]] || fail "Required file missing in source: $required"
done
[[ -x "$SOURCE_ROOT/ntfy-send.sh" ]] || fail "ntfy-send.sh is not executable in the source."
[[ -x "$SOURCE_ROOT/ssh-login-notify.sh" ]] || fail "ssh-login-notify.sh is not executable in the source."

NEW_VERSION="$(tr -d '[:space:]' < "$SOURCE_ROOT/VERSION")"
[[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid version in source VERSION file: '$NEW_VERSION'"

# --- Safety checks on the install directory ---------------------------------
[[ "$INSTALL_DIR" == /* && "$INSTALL_DIR" != "/" && "$INSTALL_DIR" != "/opt" && "$INSTALL_DIR" != "/usr" && "$INSTALL_DIR" != "/usr/local" && "$INSTALL_DIR" != "/var" && "$INSTALL_DIR" != "/etc" ]] || fail "Unsafe installation directory path: $INSTALL_DIR"
[[ "${INSTALL_DIR##*/}" == "ntfy-send" ]] || fail "Installation directory must be named ntfy-send."
[[ ! -L "$INSTALL_DIR" ]] || fail "Refusing a symlinked installation directory: $INSTALL_DIR"
if [[ -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ]]; then fail "Installation path exists but is not a directory: $INSTALL_DIR"; fi

if [[ -f "$MARKER" ]]; then
  if [[ "$(head -n 1 "$MARKER")" == "$MARKER_LINE" && "$ALLOW_REINSTALL" != "true" ]]; then
    fail "ntfy-send is already installed at $INSTALL_DIR (version $(tr -d '[:space:]' < "$INSTALL_DIR/VERSION" 2>/dev/null || echo unknown)). Use update.sh to update it instead of re-running install.sh. Set NTFY_SEND_ALLOW_REINSTALL=true only if you really mean a full reinstall."
  fi
  [[ "$(head -n 1 "$MARKER")" == "$MARKER_LINE" ]] || fail "Installation ownership marker is invalid: $MARKER"
elif [[ -d "$INSTALL_DIR" ]]; then
  # An existing directory without our marker is adopted only when it
  # holds nothing but our own files (or a leftover backup/ directory
  # from an uninstall that kept the backups). Anything else is refused,
  # so the installer never writes into an unrelated directory.
  for entry in "$INSTALL_DIR"/* "$INSTALL_DIR"/.*; do
    [[ -e "$entry" ]] || continue
    case "${entry##*/}" in
      .|..) continue ;;
      ntfy-send.sh|ssh-login-notify.sh|bootstrap.sh|install.sh|update.sh|uninstall.sh|migrate.sh|VERSION|.env.example|.ntfy-send-install|backup|lib) ;;
      *) fail "Refusing to adopt a non-ntfy-send directory: $INSTALL_DIR (unexpected entry: ${entry##*/})" ;;
    esac
  done
fi

if [[ -e "$INSTALL_DIR/lib" || -L "$INSTALL_DIR/lib" ]]; then
  [[ -d "$INSTALL_DIR/lib" && ! -L "$INSTALL_DIR/lib" ]] || fail "Refusing a symlinked or non-directory lib path: $INSTALL_DIR/lib"
  if [[ ! -f "$MARKER" ]]; then
    for entry in "$INSTALL_DIR/lib"/* "$INSTALL_DIR/lib"/.*; do
      [[ -e "$entry" ]] || continue
      case "${entry##*/}" in
        .|..|help.sh|validate.sh|config.sh|args.sh|send.sh) ;;
        *) fail "Refusing to adopt a non-ntfy-send directory: $INSTALL_DIR (unexpected entry: lib/${entry##*/})" ;;
      esac
    done
  fi
fi

info "Installing ntfy-send $NEW_VERSION to $INSTALL_DIR"
install -d -m 0755 "$INSTALL_DIR"
install -d -m 0755 "$BIN_DIR"
install -d -m 0755 "$CONFIG_DIR"

# --- Program files -----------------------------------------------------------
for script in ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh update.sh uninstall.sh migrate.sh; do
  install -m 0755 "$SOURCE_ROOT/$script" "$INSTALL_DIR/$script"
done
# Libraries: replace lib/ as a whole so no stale file from an older
# version survives a reinstall (the directory was validated above).
rm -rf -- "$INSTALL_DIR/lib"
install -d -m 0755 "$INSTALL_DIR/lib"
for lib_file in help.sh validate.sh config.sh args.sh send.sh; do
  install -m 0644 "$SOURCE_ROOT/lib/$lib_file" "$INSTALL_DIR/lib/$lib_file"
done
install -m 0644 "$SOURCE_ROOT/VERSION" "$INSTALL_DIR/VERSION"
install -m 0644 "$SOURCE_ROOT/.env.example" "$INSTALL_DIR/.env.example"

if [[ -e "$MARKER" || -L "$MARKER" ]]; then
  [[ -f "$MARKER" && ! -L "$MARKER" && "$(head -n 1 "$MARKER")" == "$MARKER_LINE" ]] || fail "Installation ownership marker is invalid: $MARKER"
else
  printf '%s\nsource=%s\n' "$MARKER_LINE" "system" > "$MARKER"
  chmod 0600 "$MARKER"
fi

# --- Configuration (never overwrite an existing .env) -----------------------
if [[ -f "$CONFIG_FILE" ]]; then
  info "Keeping existing configuration: $CONFIG_FILE"
else
  install -m 0600 "$SOURCE_ROOT/.env.example" "$CONFIG_FILE"
  info "Created $CONFIG_FILE from .env.example — edit SERVER, TOKEN and DEFAULT_TOPIC."
fi
chmod 0600 "$CONFIG_FILE" 2>/dev/null || true

# --- Symlinks ----------------------------------------------------------------
ln -sf "$INSTALL_DIR/ntfy-send.sh" "$BIN_DIR/ntfy-send"
ln -sf "$INSTALL_DIR/ssh-login-notify.sh" "$BIN_DIR/ssh-login-notify"

# --- Legacy location ---------------------------------------------------------
if [[ -z "$ROOT" && ( -e /usr/bin/ntfy-send || -e /usr/bin/ssh-login-notify ) ]]; then
  warn "A legacy manual install exists under /usr/bin. Run migrate.sh to move it to the canonical layout cleanly (backup, PAM line, old files moved); until then /usr/local/bin wins in the default PATH."
fi

# --- Verification ------------------------------------------------------------
INSTALLED_VERSION="$("$BIN_DIR/ntfy-send" --version 2>/dev/null)" || fail "Verification failed: $BIN_DIR/ntfy-send --version did not run."
[[ "$INSTALLED_VERSION" == "ntfy-send $NEW_VERSION" ]] || fail "Verification failed: installed version is '$INSTALLED_VERSION', expected 'ntfy-send $NEW_VERSION'."
NTFY_ENV_FILE="$CONFIG_FILE" "$BIN_DIR/ntfy-send" --dry-run "ntfy-send test" >/dev/null 2>&1 || fail "Verification failed: $BIN_DIR/ntfy-send --dry-run did not succeed. Check $CONFIG_FILE."
[[ -x "$BIN_DIR/ssh-login-notify" ]] || fail "Verification failed: $BIN_DIR/ssh-login-notify is not executable."

success "ntfy-send $NEW_VERSION installed."
info "Next steps:"
info "  1. Edit $CONFIG_FILE (SERVER, TOKEN, DEFAULT_TOPIC)."
info "  2. Test: ntfy-send --dry-run \"Test message\"   (sends nothing)"
info "         ntfy-send \"Hello from ntfy-send\"       (sends a real notification)"
info "  3. SSH notifications: add to /etc/pam.d/sshd:"
info "       session optional pam_exec.so /usr/local/bin/ssh-login-notify"
info "  Update later via bootstrap.sh update (or bash update.sh from a clone), remove with uninstall.sh (see docs/INSTALL.md)."
