#!/bin/bash
#
# ntfy-send - send a notification to an ntfy server from the shell.
#
# Configuration is read from an env file (default /etc/ntfy-send/.env,
# override with NTFY_ENV_FILE). The file is parsed as data, never sourced
# or executed: only SERVER, TOKEN and DEFAULT_TOPIC are recognised.
#
# This script is the entrypoint; the implementation lives in lib/
# next to it (lib/help.sh, lib/validate.sh, lib/config.sh,
# lib/args.sh, lib/send.sh). The lib/ directory is part of the
# installation and must stay next to the real script: copying
# ntfy-send.sh on its own is not a supported installation.
#
# See README.md and docs/CONFIGURATION.md for details.

# Resolve the real script path first: the installed
# /usr/local/bin/ntfy-send is a symlink to /opt/ntfy-send/ntfy-send.sh,
# and VERSION and lib/ live next to the real script, not next to the
# symlink. This also covers a clone, an extracted release tarball,
# "bash ntfy-send.sh" and a PATH lookup (no slash in the name).
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
if [[ "$SCRIPT_PATH" != */* ]]; then
  SCRIPT_PATH="$(command -v "$SCRIPT_PATH" 2>/dev/null || printf '%s' "$SCRIPT_PATH")"
fi
if command -v readlink >/dev/null 2>&1; then
  RESOLVED="$(readlink -f "$SCRIPT_PATH" 2>/dev/null || true)"
  if [[ -n "$RESOLVED" ]]; then
    SCRIPT_PATH="$RESOLVED"
  else
    # readlink without -f (non-GNU): follow the chain by hand.
    while [[ -L "$SCRIPT_PATH" ]]; do
      TARGET="$(readlink "$SCRIPT_PATH" 2>/dev/null || true)"
      [[ -n "$TARGET" ]] || break
      case "$TARGET" in
        /*) SCRIPT_PATH="$TARGET" ;;
        *) SCRIPT_PATH="$(dirname "$SCRIPT_PATH")/$TARGET" ;;
      esac
    done
  fi
fi
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" >/dev/null 2>&1 && pwd)"

# Resolve the version: a VERSION file next to this script wins,
# otherwise "dev".
if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/VERSION" ]]; then
  VERSION="$(tr -d '[:space:]' < "$SCRIPT_DIR/VERSION" 2>/dev/null)"
  [[ -z "$VERSION" ]] && VERSION="dev"
else
  VERSION="dev"
fi

ENV_FILE="${NTFY_ENV_FILE:-/etc/ntfy-send/.env}"

SERVER=""
TOKEN=""
DEFAULT_TOPIC=""

# --version and --help need no configuration: answer them before the
# env file is loaded, so they work on a fresh system without a .env.
# Scanning stops at "--": after it, everything is a positional
# message. The first of -v/-h wins, as before. --version is answered
# here, so it also works when lib/ is missing; --help needs
# lib/help.sh and is printed after the libraries are loaded.
WANT_HELP=""
for arg in "$@"; do
  case "$arg" in
    --) break ;;
    -v|--version)
      echo "ntfy-send $VERSION"
      exit 0
      ;;
    -h|--help)
      WANT_HELP="1"
      break
      ;;
  esac
done

# Load the implementation libraries from lib/ next to the real
# script. A missing library is a broken installation: say so
# clearly instead of failing later with "command not found".
for lib_file in help.sh validate.sh config.sh args.sh send.sh; do
  if [[ -z "$SCRIPT_DIR" || ! -f "$SCRIPT_DIR/lib/$lib_file" ]]; then
    echo "Error: ntfy-send library not found: ${SCRIPT_DIR:-.}/lib/$lib_file" >&2
    echo "The lib/ directory belongs to the installation and must stay next to ntfy-send.sh; reinstall ntfy-send (see docs/INSTALL.md)." >&2
    exit 1
  fi
  # shellcheck disable=SC1090 # path is resolved above, checked to exist
  . "$SCRIPT_DIR/lib/$lib_file"
done

if [[ -n "$WANT_HELP" ]]; then
  print_usage
  exit 0
fi

load_config
parse_options "$@"
resolve_positional
send_notification
