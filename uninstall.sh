#!/usr/bin/env bash
set -Eeuo pipefail

# ntfy-send uninstaller.
#
# Default (no flags): removes the program files (including lib/)
# under /opt/ntfy-send and
# the symlinks in /usr/local/bin. The configuration /etc/ntfy-send/.env
# and any backups under /opt/ntfy-send/backup/ are KEPT, so a later
# reinstall keeps working without re-entering the token.
#
#   uninstall.sh --purge [--yes]
#     additionally removes the configuration and the backups. This
#     deletes the token: it needs --purge AND --yes, or an interactive
#     confirmation on a terminal. It never deletes silently.
#
# The PAM line in /etc/pam.d/sshd is never touched by this script —
# remove it by hand (see docs/INSTALL.md). Only symlinks that point
# into the install directory are removed; nothing else is deleted.
#
# Testing overrides (see docs/INSTALL.md): NTFY_SEND_ROOT,
# NTFY_SEND_INSTALL_DIR / NTFY_SEND_BIN_DIR / NTFY_SEND_CONFIG_DIR,
# NTFY_SEND_TEST_INSTALL=true.

ROOT="${NTFY_SEND_ROOT:-}"
INSTALL_DIR="${NTFY_SEND_INSTALL_DIR:-${ROOT}/opt/ntfy-send}"
BIN_DIR="${NTFY_SEND_BIN_DIR:-${ROOT}/usr/local/bin}"
CONFIG_DIR="${NTFY_SEND_CONFIG_DIR:-${ROOT}/etc/ntfy-send}"
CONFIG_FILE="$CONFIG_DIR/.env"
TEST_UNINSTALL="${NTFY_SEND_TEST_INSTALL:-false}"
MARKER="$INSTALL_DIR/.ntfy-send-install"
MARKER_LINE="ntfy-send:system:v1"

PURGE=false
YES=false

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
  printf 'Usage: uninstall.sh [--purge] [--yes]\n'
  printf '  --purge  Also remove the configuration (%s) and backups.\n' "$CONFIG_FILE"
  printf '  --yes    Confirm --purge without asking (non-interactive use).\n'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --purge) PURGE=true; shift ;;
    --yes) YES=true; shift ;;
    --*) fail "Unknown option: $1. See uninstall.sh --help." ;;
    *) fail "Unexpected argument: $1. See uninstall.sh --help." ;;
  esac
done

if [[ "$(uname -s)" != "Linux" ]]; then fail "ntfy-send currently supports Linux only."; fi

if [[ "$TEST_UNINSTALL" != "true" ]]; then
  [[ "$INSTALL_DIR" == "/opt/ntfy-send" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
  [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/ntfy-send" ]] || fail "Refusing overridden system paths outside test mode."
  if [[ "$(id -u)" -ne 0 ]]; then
    fail "Run the uninstaller as root: sudo uninstall.sh"
  fi
fi

if [[ ! -f "$MARKER" || "$(head -n 1 "$MARKER")" != "$MARKER_LINE" ]]; then
  if [[ ! -e "$INSTALL_DIR" ]]; then
    info "ntfy-send is not installed at $INSTALL_DIR. Nothing to do."
    exit 0
  fi
  fail "Refusing to remove $INSTALL_DIR: no valid ownership marker (not an ntfy-send installation)."
fi

if [[ "$PURGE" == "true" && "$YES" != "true" ]]; then
  if [[ -t 0 ]]; then
    printf 'This deletes the configuration %s (including the token) and all backups under %s. Continue? [y/N] ' "$CONFIG_FILE" "$INSTALL_DIR/backup"
    read -r answer
    case "$answer" in
      y|Y|yes|YES) ;;
      *) info "Aborted. Nothing was removed."; exit 0 ;;
    esac
  else
    fail "--purge needs --yes when there is no terminal to confirm on."
  fi
fi

# --- Symlinks (only ours: they must point into the install directory) -------
for link in "$BIN_DIR/ntfy-send" "$BIN_DIR/ssh-login-notify"; do
  if [[ -L "$link" ]]; then
    target="$(readlink "$link")"
    if [[ "$target" == "$INSTALL_DIR/"* ]]; then
      rm -f -- "$link"
      info "Removed symlink: $link"
    else
      warn "Kept $link: it does not point into $INSTALL_DIR (target: $target)."
    fi
  fi
done

# --- Program files -----------------------------------------------------------
# uninstall.sh itself is removed last: bash still reads the running
# script from its (now unlinked) inode on Linux, but deleting it last
# keeps the failure mode obvious if that ever changes.
for installed_file in ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh update.sh migrate.sh VERSION .env.example .ntfy-send-install; do
  rm -f -- "$INSTALL_DIR/$installed_file"
done
rm -f -- "$INSTALL_DIR/uninstall.sh"
# Libraries belong to the installation. Only the known files are
# removed; a foreign file in lib/ keeps the directory (and with it
# the install directory) in place, like a kept backup does.
if [[ -L "$INSTALL_DIR/lib" ]]; then
  rm -f -- "$INSTALL_DIR/lib"
elif [[ -d "$INSTALL_DIR/lib" ]]; then
  for lib_file in help.sh validate.sh config.sh args.sh send.sh; do
    rm -f -- "$INSTALL_DIR/lib/$lib_file"
  done
  rmdir "$INSTALL_DIR/lib" 2>/dev/null || true
fi

if [[ "$PURGE" == "true" ]]; then
  rm -rf -- "$INSTALL_DIR"
  rm -rf -- "$CONFIG_DIR"
  success "ntfy-send removed completely (program files, configuration and backups)."
else
  if [[ -d "$INSTALL_DIR/backup" ]]; then
    info "Kept backups: $INSTALL_DIR/backup"
  fi
  # Remove the install directory only when nothing is left in it.
  rmdir "$INSTALL_DIR" 2>/dev/null || true
  if [[ -f "$CONFIG_FILE" ]]; then
    info "Kept configuration: $CONFIG_FILE"
  fi
  success "ntfy-send removed (program files and symlinks)."
fi

info "Remember to remove the pam_exec.so line from /etc/pam.d/sshd if you no longer want SSH notifications."
