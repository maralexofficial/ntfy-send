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
#   4. Backs up the old program files and a copy of .env under
#      /opt/ntfy-send/backup/<timestamp>/.
#   5. Replaces the program files, preserving .env, and re-creates
#      the symlinks.
#   6. Verifies the update with --version and a --dry-run (no real
#      notification is sent). On failure it reports the backup
#      location for a manual restore.
# No user data is deleted and no secret is written to any log.
#
# Usage: update.sh [--channel stable|dev] [--version vX.Y.Z]
#                  [--allow-downgrade] [ref]
#   Online default is the latest stable GitHub Release, SHA-256
#   verified; --version pins a release, --channel dev follows main
#   unverified, and no stable release fails closed. The positional
#   ref / $NTFY_SEND_REF is a legacy unverified override. Ignored
#   when the update runs from a git clone (the clone is the source).
#
# Testing overrides (see docs/INSTALL.md): NTFY_SEND_ROOT,
# NTFY_SEND_INSTALL_DIR / NTFY_SEND_BIN_DIR / NTFY_SEND_CONFIG_DIR,
# NTFY_SEND_TEST_INSTALL=true, NTFY_SEND_SOURCE_DIR.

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
  cat <<'EOF'
Usage: update.sh [--channel stable|dev] [--version vX.Y.Z]
                 [--allow-downgrade] [ref]

Update an existing ntfy-send installation in place.

Online source selection (ignored when run from a git clone):
  (default)        Latest stable GitHub Release, SHA-256 verified.
                   No stable release fails closed; there is no
                   silent fallback to main.
  --version vX.Y.Z Update to exactly that stable release (pin),
                   SHA-256 verified. Pinning an older release is
                   an explicit rollback and is allowed without
                   --allow-downgrade (backup and verify still run).
  --channel dev    Update to the main branch, unverified.
                   Development state only, not for production.
  --allow-downgrade
                   Allow updating to an older version than the
                   installed one (not needed for a --version pin).
  ref              Legacy positional git ref, unverified; overrides
                   the channel selection. Prefer --version.
Environment: NTFY_SEND_CHANNEL, NTFY_SEND_VERSION, NTFY_SEND_REPO
(owner/repo), NTFY_SEND_REF (legacy explicit git ref, unverified).
EOF
}

# Parse a small, fixed argument list. Anything else is rejected so a
# typo cannot silently change what is updated.
REF_FROM_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --allow-downgrade) ALLOW_DOWNGRADE=true; shift ;;
    --channel) [[ $# -ge 2 ]] || fail "--channel needs a value: stable or dev."; CHANNEL="$2"; SOURCE_SELECTION_EXPLICIT=true; shift 2 ;;
    --channel=*) CHANNEL="${1#--channel=}"; SOURCE_SELECTION_EXPLICIT=true; shift ;;
    --version) [[ $# -ge 2 ]] || fail "--version needs a value: vX.Y.Z."; VERSION_PIN="$2"; SOURCE_SELECTION_EXPLICIT=true; shift 2 ;;
    --version=*) VERSION_PIN="${1#--version=}"; SOURCE_SELECTION_EXPLICIT=true; shift ;;
    --*) fail "Unknown option: $1. See update.sh --help." ;;
    *) [[ -z "$REF_FROM_ARG" ]] || fail "Only one ref may be given: $1"; REF_FROM_ARG="$1"; shift ;;
  esac
done
if [[ -n "$REF_FROM_ARG" ]]; then REF="$REF_FROM_ARG"; SOURCE_SELECTION_EXPLICIT=true; fi
validate_source_selection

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

if [[ -n "$SOURCE_ROOT" && "$SOURCE_SELECTION_EXPLICIT" == "true" ]]; then
  info "Local source detected: channel/version selection ($(describe_source_selection)) is ignored; the local tree is the update source."
fi
if [[ -z "$SOURCE_ROOT" ]]; then
  download_source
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
  if [[ -n "$VERSION_PIN" && "$SOURCE_FROM_RELEASE" == "true" ]]; then
    info "Explicit rollback to pinned release $VERSION_PIN: downgrade from $INSTALLED_VERSION to $NEW_VERSION allowed by the pin."
  else
    fail "Refusing downgrade from $INSTALLED_VERSION to $NEW_VERSION. Pin the older release with --version v$NEW_VERSION for an explicit rollback, or pass --allow-downgrade if you really mean it."
  fi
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
