#!/usr/bin/env bash
set -Eeuo pipefail

# ntfy-send installer.
#
# Installs ntfy-send system-wide:
#   program files  /opt/ntfy-send/ (ntfy-send.sh, ssh-login-notify.sh,
#                  install.sh, update.sh, uninstall.sh, migrate.sh, VERSION)
#   symlinks       /usr/local/bin/ntfy-send,
#                  /usr/local/bin/ssh-login-notify
#   configuration  /etc/ntfy-send/.env (0600, created from .env.example
#                  only when missing, never overwritten)
#
# Run from a git clone, or piped from GitHub:
#   curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/install.sh | sudo bash
# The piped script itself comes from main, but the installed payload
# defaults to the latest stable GitHub Release, SHA-256 verified
# (--version vX.Y.Z pins a release, --channel dev installs main
# unverified; no stable release fails closed, never a main fallback).
# From a git clone the clone is the source and the channel selection
# is ignored. See docs/INSTALL.md.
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

REPO_SLUG="${NTFY_SEND_REPO:-maralexofficial/ntfy-send}"
ROOT="${NTFY_SEND_ROOT:-}"
INSTALL_DIR="${NTFY_SEND_INSTALL_DIR:-${ROOT}/opt/ntfy-send}"
BIN_DIR="${NTFY_SEND_BIN_DIR:-${ROOT}/usr/local/bin}"
CONFIG_DIR="${NTFY_SEND_CONFIG_DIR:-${ROOT}/etc/ntfy-send}"
CONFIG_FILE="$CONFIG_DIR/.env"
REF="${NTFY_SEND_REF:-}"
CHANNEL="${NTFY_SEND_CHANNEL:-stable}"
VERSION_PIN="${NTFY_SEND_VERSION:-}"
SOURCE_SELECTION_EXPLICIT=false
if [[ -n "${NTFY_SEND_CHANNEL:-}" || -n "${NTFY_SEND_VERSION:-}" || -n "$REF" ]]; then
  SOURCE_SELECTION_EXPLICIT=true
fi
SOURCE_FROM_RELEASE=false
ALLOW_REINSTALL="${NTFY_SEND_ALLOW_REINSTALL:-false}"
TEST_INSTALL="${NTFY_SEND_TEST_INSTALL:-false}"
SOURCE_DIR_OVERRIDE="${NTFY_SEND_SOURCE_DIR:-}"
MARKER="$INSTALL_DIR/.ntfy-send-install"
MARKER_LINE="ntfy-send:system:v1"
TEMP_DIR=""

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

# --- Release channel bootstrap (duplicated verbatim on purpose) -------------
# install.sh, update.sh and migrate.sh must each work standalone when
# piped from GitHub (curl ... | sudo bash): a piped script cannot source
# shared code before the payload is downloaded and verified. This block
# is therefore identical in all three scripts; change it in all three.
# guard.json caps duplicate_fail_blocks at the exact current count so
# new duplication still fails the guard.
#
# Source selection (online mode only; a git clone is its own source):
#   default          latest stable GitHub Release, SHA-256 verified
#   --version vX.Y.Z that exact release, SHA-256 verified (pin/rollback)
#   --channel dev    main branch archive, unverified (development only)
#   NTFY_SEND_REF    legacy explicit git ref archive, unverified
# No stable release, a missing asset or a checksum mismatch fails
# closed: there is never a silent fallback to main.
validate_source_selection() {
  [[ "$REPO_SLUG" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$REPO_SLUG" != *".."* ]] \
    || fail "Invalid repository slug: $REPO_SLUG (expected owner/repo, set via NTFY_SEND_REPO)"
  case "$CHANNEL" in
    stable|dev) ;;
    *) fail "Invalid channel: $CHANNEL (expected stable or dev; use --channel stable|dev or NTFY_SEND_CHANNEL)" ;;
  esac
  if [[ -n "$VERSION_PIN" ]]; then
    [[ "$VERSION_PIN" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || fail "Invalid version: $VERSION_PIN (expected vX.Y.Z, e.g. --version v1.0.0)"
    if [[ "$CHANNEL" == "dev" ]]; then
      fail "--version $VERSION_PIN pins a stable release and cannot be combined with --channel dev."
    fi
    CHANNEL="stable"
  fi
  if [[ -n "$REF" ]]; then
    [[ "$REF" =~ ^[A-Za-z0-9._/-]+$ && "$REF" != *".."* ]] || fail "Invalid source ref: $REF"
  fi
}

describe_source_selection() {
  if [[ -n "$REF" ]]; then
    printf 'git ref %s (unverified, legacy override)' "$REF"
  elif [[ -n "$VERSION_PIN" ]]; then
    printf 'stable release %s (pinned, SHA-256 verified)' "$VERSION_PIN"
  elif [[ "$CHANNEL" == "dev" ]]; then
    printf 'dev channel (main branch, unverified)'
  else
    printf 'latest stable release (SHA-256 verified)'
  fi
}

# download_source: fetch the payload into $TEMP_DIR/source and set
# SOURCE_ROOT. SOURCE_FROM_RELEASE is true only for a verified
# stable-release payload.
download_source() {
  command -v curl >/dev/null 2>&1 || fail "curl is required for online installation."
  TEMP_DIR="$(mktemp -d)"
  mkdir -p "$TEMP_DIR/source"
  local archive="$TEMP_DIR/ntfy-send.tar.gz"
  info "Source: $(describe_source_selection)"
  if [[ -n "$REF" ]]; then
    warn "NTFY_SEND_REF=$REF overrides the channel selection: downloading that git ref unverified (legacy expert override)."
    info "Downloading ntfy-send from GitHub (ref $REF)..."
    curl --fail --silent --show-error --location \
      "https://github.com/$REPO_SLUG/archive/$REF.tar.gz" -o "$archive" \
      || fail "Could not download the repository archive for ref $REF from GitHub. Nothing was changed."
    tar -xzf "$archive" --strip-components=1 -C "$TEMP_DIR/source" \
      || fail "Could not extract the downloaded repository archive. Nothing was changed."
  elif [[ "$CHANNEL" == "dev" ]]; then
    warn "Dev channel: downloading the main branch, unverified. This is a development state, not a release."
    info "Downloading ntfy-send from GitHub (dev channel, main)..."
    curl --fail --silent --show-error --location \
      "https://github.com/$REPO_SLUG/archive/main.tar.gz" -o "$archive" \
      || fail "Could not download the main branch archive from GitHub. Nothing was changed."
    tar -xzf "$archive" --strip-components=1 -C "$TEMP_DIR/source" \
      || fail "Could not extract the downloaded repository archive. Nothing was changed."
  else
    download_release_payload "$archive"
  fi
  SOURCE_ROOT="$TEMP_DIR/source"
}

download_release_payload() {
  local archive="$1" api_url release_json tag version asset_name
  local tarball_url sums_url expected actual payload_version
  command -v sha256sum >/dev/null 2>&1 \
    || fail "sha256sum is required to verify the stable release download. Nothing was changed."
  if [[ -n "$VERSION_PIN" ]]; then
    api_url="https://api.github.com/repos/$REPO_SLUG/releases/tags/$VERSION_PIN"
  else
    api_url="https://api.github.com/repos/$REPO_SLUG/releases/latest"
  fi
  release_json="$TEMP_DIR/release.json"
  info "Resolving stable release from GitHub ($REPO_SLUG)..."
  if ! curl --fail --silent --show-error --location \
      -H "Accept: application/vnd.github+json" "$api_url" -o "$release_json"; then
    if [[ -n "$VERSION_PIN" ]]; then
      fail "Release $VERSION_PIN was not found for $REPO_SLUG (or the GitHub API is unreachable). Refusing to fall back to main; nothing was changed. Check the version, or use --channel dev explicitly for the development state."
    fi
    fail "No stable release found for $REPO_SLUG (or the GitHub API is unreachable). Refusing to fall back to main; nothing was changed. Use --channel dev explicitly for the development state."
  fi
  tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$release_json" | head -n 1)"
  [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || fail "GitHub release response has no valid tag_name ('$tag'). Refusing to continue; nothing was changed."
  if [[ -n "$VERSION_PIN" && "$tag" != "$VERSION_PIN" ]]; then
    fail "GitHub returned release $tag instead of the pinned $VERSION_PIN. Refusing to continue; nothing was changed."
  fi
  version="${tag#v}"
  asset_name="ntfy-send-$version.tar.gz"
  tarball_url="$(grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' "$release_json" | sed 's/.*"\([^"]*\)"$/\1/' | grep -F "/$asset_name" | head -n 1 || true)"
  sums_url="$(grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' "$release_json" | sed 's/.*"\([^"]*\)"$/\1/' | grep -F '/SHA256SUMS' | head -n 1 || true)"
  if [[ "$tarball_url" != https://* || "$sums_url" != https://* ]]; then
    fail "Release $tag does not provide both $asset_name and SHA256SUMS assets. Refusing to install an unverified payload; nothing was changed."
  fi
  info "Downloading ntfy-send $tag (stable release)..."
  curl --fail --silent --show-error --location "$tarball_url" -o "$archive" \
    || fail "Could not download $asset_name from release $tag. Nothing was changed."
  curl --fail --silent --show-error --location "$sums_url" -o "$TEMP_DIR/SHA256SUMS" \
    || fail "Could not download SHA256SUMS from release $tag. Nothing was changed."
  expected="$(awk -v name="$asset_name" '$2 == name || $2 == "*" name { print $1; exit }' "$TEMP_DIR/SHA256SUMS")"
  [[ "$expected" =~ ^[0-9a-fA-F]{64}$ ]] \
    || fail "SHA256SUMS in release $tag has no valid checksum for $asset_name. Refusing to install; nothing was changed."
  actual="$(sha256sum "$archive" | awk '{ print $1 }')"
  if [[ "${actual,,}" != "${expected,,}" ]]; then
    fail "Checksum mismatch for $asset_name (expected $expected, got $actual). Refusing to install; nothing was changed."
  fi
  success "SHA-256 checksum verified for $asset_name."
  tar -xzf "$archive" -C "$TEMP_DIR/source" \
    || fail "Could not extract the downloaded release archive. Nothing was changed."
  payload_version=""
  if [[ -f "$TEMP_DIR/source/VERSION" ]]; then
    payload_version="$(tr -d '[:space:]' < "$TEMP_DIR/source/VERSION")"
  fi
  [[ "$payload_version" == "$version" ]] \
    || fail "Release $tag payload contains VERSION '$payload_version'. Refusing to install; nothing was changed."
  # shellcheck disable=SC2034 # read by update.sh (rollback allowance)
  SOURCE_FROM_RELEASE=true
}
# --- End of duplicated release channel bootstrap ----------------------------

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

cleanup() {
  if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: install.sh [--channel stable|dev] [--version vX.Y.Z]

Install ntfy-send system-wide (/opt/ntfy-send, symlinks in
/usr/local/bin, config /etc/ntfy-send/.env).

Online source selection (ignored when run from a git clone):
  (default)        Latest stable GitHub Release, SHA-256 verified.
                   No stable release fails closed; there is no
                   silent fallback to main.
  --version vX.Y.Z Install exactly that stable release (pin),
                   SHA-256 verified.
  --channel dev    Install the main branch, unverified. Development
                   state only, not for production.
Environment: NTFY_SEND_CHANNEL, NTFY_SEND_VERSION, NTFY_SEND_REPO
(owner/repo), NTFY_SEND_REF (legacy explicit git ref, unverified,
overrides the channel selection).
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --channel) [[ $# -ge 2 ]] || fail "--channel needs a value: stable or dev."; CHANNEL="$2"; SOURCE_SELECTION_EXPLICIT=true; shift 2 ;;
    --channel=*) CHANNEL="${1#--channel=}"; SOURCE_SELECTION_EXPLICIT=true; shift ;;
    --version) [[ $# -ge 2 ]] || fail "--version needs a value: vX.Y.Z."; VERSION_PIN="$2"; SOURCE_SELECTION_EXPLICIT=true; shift 2 ;;
    --version=*) VERSION_PIN="${1#--version=}"; SOURCE_SELECTION_EXPLICIT=true; shift ;;
    *) fail "Unknown argument: $1. See install.sh --help." ;;
  esac
done
validate_source_selection

if [[ "$(uname -s)" != "Linux" ]]; then fail "ntfy-send currently supports Linux only."; fi

if [[ "$TEST_INSTALL" != "true" ]]; then
  [[ "$INSTALL_DIR" == "/opt/ntfy-send" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
  [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/ntfy-send" ]] || fail "Refusing overridden system paths outside test mode."
  if [[ "$(id -u)" -ne 0 ]]; then
    fail "Run the installer as root: curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/install.sh | sudo bash"
  fi
fi

for command_name in bash tar install ln readlink; do
  command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done

# --- Resolve the source ------------------------------------------------------
# 1. Explicit override (tests). 2. The directory this script runs from,
#    when it holds a checkout (git clone). 3. Download the tarball.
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

if [[ -n "$SOURCE_ROOT" && "$SOURCE_SELECTION_EXPLICIT" == "true" ]]; then
  info "Local source detected: channel/version selection ($(describe_source_selection)) is ignored; the local tree is the install source."
fi
if [[ -z "$SOURCE_ROOT" ]]; then
  download_source
fi

for required in ntfy-send.sh ssh-login-notify.sh .env.example VERSION install.sh update.sh uninstall.sh migrate.sh; do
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
      ntfy-send.sh|ssh-login-notify.sh|install.sh|update.sh|uninstall.sh|migrate.sh|VERSION|.env.example|.ntfy-send-install|backup) ;;
      *) fail "Refusing to adopt a non-ntfy-send directory: $INSTALL_DIR (unexpected entry: ${entry##*/})" ;;
    esac
  done
fi

info "Installing ntfy-send $NEW_VERSION to $INSTALL_DIR"
install -d -m 0755 "$INSTALL_DIR"
install -d -m 0755 "$BIN_DIR"
install -d -m 0755 "$CONFIG_DIR"

# --- Program files -----------------------------------------------------------
for script in ntfy-send.sh ssh-login-notify.sh install.sh update.sh uninstall.sh migrate.sh; do
  install -m 0755 "$SOURCE_ROOT/$script" "$INSTALL_DIR/$script"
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
info "  Update later with update.sh, remove with uninstall.sh (see docs/INSTALL.md)."
