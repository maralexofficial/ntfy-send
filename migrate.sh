#!/usr/bin/env bash
set -uo pipefail

# ntfy-send migration from a legacy manual installation.
#
# Entry paths (exactly one of these applies):
#   1. Already migrated: the canonical installation exists and no
#      legacy /usr/bin files or legacy PAM line remain. This script
#      prints that and exits 0 without changing anything.
#   2. No legacy installation: neither /usr/bin/ntfy-send nor
#      /usr/bin/ssh-login-notify nor a legacy PAM line was found.
#      This script exits non-zero and points at install.sh.
#   3. Legacy installation found: preview the migration, ask for
#      confirmation (default: no), back everything up, install the
#      canonical layout, rewrite the PAM line, verify, and only then
#      move the old /usr/bin files into the backup.
#
# Legacy layout (old README):
#   /usr/bin/ntfy-send, /usr/bin/ssh-login-notify
#   /etc/ntfy-send/.env
#   session optional pam_exec.so /usr/bin/ssh-login-notify
# Canonical layout:
#   /opt/ntfy-send/, symlinks in /usr/local/bin/,
#   /etc/ntfy-send/.env (preserved byte-for-byte, mode 0600)
#
# Usage: migrate.sh [--channel stable|dev] [--version vX.Y.Z]
#                   [--dry-run] [--yes] [ref]
#   Online default is the latest stable GitHub Release, SHA-256
#   verified; --version pins a release, --channel dev follows main
#   unverified, and no stable release fails closed. The positional
#   ref / $NTFY_SEND_REF is a legacy unverified override. Ignored
#   from a git clone.
#   --dry-run  Print exactly what would happen; change nothing.
#   --yes      Skip the confirmation (required when stdin is piped
#              and no terminal is available, e.g. curl | sudo bash
#              without a controlling terminal).
#
# Testing overrides (see docs/INSTALL.md): NTFY_SEND_ROOT,
# NTFY_SEND_INSTALL_DIR / NTFY_SEND_BIN_DIR / NTFY_SEND_CONFIG_DIR,
# NTFY_SEND_OLD_BIN_DIR, NTFY_SEND_CONFIG_FILE, NTFY_SEND_PAM_FILE,
# NTFY_SEND_TEST_INSTALL=true, NTFY_SEND_SOURCE_DIR,
# NTFY_SEND_MIGRATE_TIMESTAMP.

REPO_SLUG="${NTFY_SEND_REPO:-maralexofficial/ntfy-send}"
ROOT="${NTFY_SEND_ROOT:-}"
INSTALL_DIR="${NTFY_SEND_INSTALL_DIR:-${ROOT}/opt/ntfy-send}"
BIN_DIR="${NTFY_SEND_BIN_DIR:-${ROOT}/usr/local/bin}"
CONFIG_DIR="${NTFY_SEND_CONFIG_DIR:-${ROOT}/etc/ntfy-send}"
CONFIG_FILE="${NTFY_SEND_CONFIG_FILE:-$CONFIG_DIR/.env}"
OLD_BIN_DIR="${NTFY_SEND_OLD_BIN_DIR:-${ROOT}/usr/bin}"
PAM_FILE="${NTFY_SEND_PAM_FILE:-${ROOT}/etc/pam.d/sshd}"
REF="${NTFY_SEND_REF:-}"
CHANNEL="${NTFY_SEND_CHANNEL:-stable}"
VERSION_PIN="${NTFY_SEND_VERSION:-}"
SOURCE_SELECTION_EXPLICIT=false
if [[ -n "${NTFY_SEND_CHANNEL:-}" || -n "${NTFY_SEND_VERSION:-}" || -n "$REF" ]]; then
  SOURCE_SELECTION_EXPLICIT=true
fi
SOURCE_FROM_RELEASE=false
TEST_MIGRATE="${NTFY_SEND_TEST_INSTALL:-false}"
SOURCE_DIR_OVERRIDE="${NTFY_SEND_SOURCE_DIR:-}"
MARKER="$INSTALL_DIR/.ntfy-send-install"
MARKER_LINE="ntfy-send:system:v1"
OLD_NTFY="$OLD_BIN_DIR/ntfy-send"
OLD_SSH="$OLD_BIN_DIR/ssh-login-notify"
TIMESTAMP="${NTFY_SEND_MIGRATE_TIMESTAMP:-$(date +%Y%m%d-%H%M%S)}"
BACKUP_DIR="$INSTALL_DIR/backup/migrate-$TIMESTAMP"
TEMP_DIR=""
DRY_RUN=false
YES=false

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

cleanup() {
  if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
trap cleanup EXIT
trap 'warn "Migration aborted by INT."; exit 130' INT
trap 'warn "Migration aborted by TERM."; exit 143' TERM

usage() {
  cat <<'EOF'
Usage: migrate.sh [--channel stable|dev] [--version vX.Y.Z]
                  [--dry-run] [--yes] [ref]

Migrate a legacy manual ntfy-send installation to the canonical layout.

Entry paths:
  Already migrated   Canonical install present, no legacy files or PAM
                     line left: prints a message, exits 0, changes nothing.
  No legacy install  No /usr/bin/ntfy-send, /usr/bin/ssh-login-notify or
                     legacy PAM line found: exits non-zero and points
                     at install.sh for a fresh installation.
  Legacy install     Preview, confirm (default: no), back up, install
                     /opt/ntfy-send + /usr/local/bin symlinks, preserve
                     /etc/ntfy-send/.env, rewrite the PAM line to
                     /usr/local/bin/ssh-login-notify, verify, then move
                     the old /usr/bin files into the backup.

Options:
  --channel stable|dev
             Online source channel (default: stable = latest stable
             GitHub Release, SHA-256 verified; no stable release
             fails closed, never a silent main fallback. dev = main
             branch, unverified, development only).
  --version vX.Y.Z
             Migrate to exactly that stable release (pin),
             SHA-256 verified.
  ref        Legacy positional git ref, unverified; overrides the
             channel selection. Prefer --version.
             Channel/version/ref are ignored from a git clone.
  --dry-run  Print exactly what would happen; change nothing.
  --yes      Skip the confirmation. Required when stdin is piped and
             no terminal is available.
  -h, --help Show this help.
EOF
}

REF_FROM_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DRY_RUN=true; shift ;;
    --yes) YES=true; shift ;;
    --channel) [[ $# -ge 2 ]] || fail "--channel needs a value: stable or dev."; CHANNEL="$2"; SOURCE_SELECTION_EXPLICIT=true; shift 2 ;;
    --channel=*) CHANNEL="${1#--channel=}"; SOURCE_SELECTION_EXPLICIT=true; shift ;;
    --version) [[ $# -ge 2 ]] || fail "--version needs a value: vX.Y.Z."; VERSION_PIN="$2"; SOURCE_SELECTION_EXPLICIT=true; shift 2 ;;
    --version=*) VERSION_PIN="${1#--version=}"; SOURCE_SELECTION_EXPLICIT=true; shift ;;
    --*) fail "Unknown option: $1. See migrate.sh --help." ;;
    *) [[ -z "$REF_FROM_ARG" ]] || fail "Only one ref may be given: $1"; REF_FROM_ARG="$1"; shift ;;
  esac
done
if [[ -n "$REF_FROM_ARG" ]]; then REF="$REF_FROM_ARG"; SOURCE_SELECTION_EXPLICIT=true; fi
validate_source_selection
[[ "$TIMESTAMP" =~ ^[A-Za-z0-9._-]+$ ]] || fail "Invalid migration timestamp: $TIMESTAMP"

if [[ "$(uname -s)" != "Linux" ]]; then fail "ntfy-send currently supports Linux only."; fi

if [[ "$TEST_MIGRATE" != "true" ]]; then
  [[ "$INSTALL_DIR" == "/opt/ntfy-send" ]] || fail "Refusing a non-standard installation directory outside test mode: $INSTALL_DIR"
  [[ "$BIN_DIR" == "/usr/local/bin" && "$CONFIG_DIR" == "/etc/ntfy-send" ]] || fail "Refusing overridden system paths outside test mode."
  [[ "$OLD_BIN_DIR" == "/usr/bin" && "$PAM_FILE" == "/etc/pam.d/sshd" && "$CONFIG_FILE" == "/etc/ntfy-send/.env" ]] || fail "Refusing overridden legacy/PAM/config paths outside test mode."
  if [[ "$(id -u)" -ne 0 ]]; then
    fail "Run the migration as root: curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/migrate.sh | sudo bash -s -- --yes"
  fi
fi
# The canonical installer owns <config-dir>/.env; a config override is
# therefore only supported as a differently located .env file.
[[ "${CONFIG_FILE##*/}" == ".env" ]] || fail "NTFY_SEND_CONFIG_FILE must point at a file named .env: $CONFIG_FILE"
CONFIG_DIR="$(dirname -- "$CONFIG_FILE")"

for command_name in bash tar install ln readlink grep sed; do
  command -v "$command_name" >/dev/null 2>&1 || fail "Required command not found: $command_name"
done

# --- Detection ---------------------------------------------------------------
pam_has_old_line() {
  [[ -f "$PAM_FILE" ]] && grep -Eq 'pam_exec\.so[[:space:]]+/usr/bin/ssh-login-notify([[:space:]]|$)' "$PAM_FILE"
}
pam_has_new_line() {
  [[ -f "$PAM_FILE" ]] && grep -Eq 'pam_exec\.so[[:space:]]+/usr/local/bin/ssh-login-notify([[:space:]]|$)' "$PAM_FILE"
}
marker_valid() {
  [[ -f "$MARKER" && ! -L "$MARKER" && "$(head -n 1 "$MARKER" 2>/dev/null)" == "$MARKER_LINE" ]]
}
canonical_symlinks_ok() {
  [[ -L "$BIN_DIR/ntfy-send" && "$(readlink "$BIN_DIR/ntfy-send")" == "$INSTALL_DIR/ntfy-send.sh" && -x "$BIN_DIR/ntfy-send" ]] \
    && [[ -L "$BIN_DIR/ssh-login-notify" && "$(readlink "$BIN_DIR/ssh-login-notify")" == "$INSTALL_DIR/ssh-login-notify.sh" && -x "$BIN_DIR/ssh-login-notify" ]]
}
# A legacy file is only moved when it is a regular file (never a
# symlink) and carries markers of the script it claims to be.
looks_like_ours() {
  local path="$1" kind="$2"
  [[ -f "$path" && ! -L "$path" ]] || return 1
  case "$kind" in
    ntfy-send)
      grep -Eq 'DEFAULT_TOPIC|NTFY_ENV_FILE|/etc/ntfy-send' "$path" \
        && grep -Eq 'curl|Authorization: Bearer' "$path" ;;
    ssh-login-notify)
      grep -Eq 'PAM_TYPE|PAM_USER' "$path" \
        && grep -Eq 'ntfy-send|ssh' "$path" ;;
    *) return 1 ;;
  esac
}
describe_old_file() {
  local path="$1" kind="$2"
  if [[ -L "$path" ]]; then
    printf '%s (symlink to %s; not recognised as ours, will be left in place)' "$path" "$(readlink "$path")"
  elif [[ -f "$path" ]]; then
    if looks_like_ours "$path" "$kind"; then
      printf '%s (legacy %s; will be moved into the backup after verification)' "$path" "$kind"
    else
      printf '%s (regular file without %s markers; not recognised as ours, will be left in place)' "$path" "$kind"
    fi
  elif [[ -e "$path" ]]; then
    printf '%s (not a regular file; will be left in place)' "$path"
  else
    printf '%s (not present)' "$path"
  fi
}

OLD_NTFY_PRESENT=false; [[ -e "$OLD_NTFY" || -L "$OLD_NTFY" ]] && OLD_NTFY_PRESENT=true
OLD_SSH_PRESENT=false; [[ -e "$OLD_SSH" || -L "$OLD_SSH" ]] && OLD_SSH_PRESENT=true
PAM_OLD=false; pam_has_old_line && PAM_OLD=true
PAM_NEW=false; pam_has_new_line && PAM_NEW=true
LEGACY_FOUND=false
if [[ "$OLD_NTFY_PRESENT" == "true" || "$OLD_SSH_PRESENT" == "true" || "$PAM_OLD" == "true" ]]; then
  LEGACY_FOUND=true
fi

# Entry path 1: already migrated (canonical install, nothing legacy left).
if marker_valid && canonical_symlinks_ok && [[ "$LEGACY_FOUND" != "true" ]]; then
  success "ntfy-send is already migrated: $INSTALL_DIR with symlinks in $BIN_DIR. Nothing changed."
  exit 0
fi

# Entry path 2: no legacy installation to migrate.
if [[ "$LEGACY_FOUND" != "true" ]]; then
  if marker_valid; then
    fail "No legacy installation found, but a canonical installation exists at $INSTALL_DIR with missing or wrong symlinks. Run update.sh to repair/update it; migrate.sh changes nothing."
  fi
  fail "No legacy ntfy-send installation found (looked for $OLD_NTFY, $OLD_SSH and a legacy PAM line in $PAM_FILE). For a fresh installation run install.sh instead: curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/install.sh | sudo bash"
fi

# Refuse an unsafe canonical directory before creating any backup in it.
[[ "$INSTALL_DIR" == /* && "$INSTALL_DIR" != "/" && "$INSTALL_DIR" != "/opt" && "$INSTALL_DIR" != "/usr" && "$INSTALL_DIR" != "/usr/local" && "$INSTALL_DIR" != "/var" && "$INSTALL_DIR" != "/etc" ]] || fail "Unsafe installation directory path: $INSTALL_DIR"
[[ "${INSTALL_DIR##*/}" == "ntfy-send" ]] || fail "Installation directory must be named ntfy-send."
[[ ! -L "$INSTALL_DIR" ]] || fail "Refusing a symlinked installation directory: $INSTALL_DIR"
if [[ -e "$INSTALL_DIR" && ! -d "$INSTALL_DIR" ]]; then fail "Installation path exists but is not a directory: $INSTALL_DIR"; fi
if [[ -d "$INSTALL_DIR" ]] && ! marker_valid; then
  for entry in "$INSTALL_DIR"/* "$INSTALL_DIR"/.*; do
    [[ -e "$entry" ]] || continue
    case "${entry##*/}" in
      .|..) continue ;;
      ntfy-send.sh|ssh-login-notify.sh|install.sh|update.sh|uninstall.sh|migrate.sh|VERSION|.env.example|.ntfy-send-install|backup) ;;
      *) fail "Refusing to migrate into a non-ntfy-send directory: $INSTALL_DIR (unexpected entry: ${entry##*/}). Nothing changed." ;;
    esac
  done
fi
if [[ -e "$BACKUP_DIR" ]]; then
  fail "Migration backup directory already exists: $BACKUP_DIR. Nothing changed; re-run in a second or set NTFY_SEND_MIGRATE_TIMESTAMP."
fi

print_preview() {
  info "Legacy ntfy-send installation found. Migration preview:"
  info "  Old file: $(describe_old_file "$OLD_NTFY" ntfy-send)"
  info "  Old file: $(describe_old_file "$OLD_SSH" ssh-login-notify)"
  if [[ -f "$CONFIG_FILE" ]]; then
    info "  Configuration: $CONFIG_FILE (preserved byte-for-byte, mode set to 0600)"
  else
    info "  Configuration: $CONFIG_FILE (not present; install.sh will create it from .env.example)"
  fi
  if [[ "$PAM_OLD" == "true" ]]; then
    info "  PAM file: $PAM_FILE"
    info "    - session optional pam_exec.so /usr/bin/ssh-login-notify"
    info "    + session optional pam_exec.so /usr/local/bin/ssh-login-notify"
    info "    (only that line is rewritten; every other line stays untouched)"
  elif [[ -f "$PAM_FILE" && "$PAM_NEW" == "true" ]]; then
    info "  PAM file: $PAM_FILE (already points at /usr/local/bin/ssh-login-notify; unchanged)"
  elif [[ -f "$PAM_FILE" ]]; then
    info "  PAM file: $PAM_FILE (no ssh-login-notify line; none will be added automatically)"
    info "    Add it by hand if you want SSH notifications:"
    info "      session optional pam_exec.so /usr/local/bin/ssh-login-notify"
  else
    info "  PAM file: $PAM_FILE (not present; it will not be created)"
    info "    For SSH notifications add to /etc/pam.d/sshd:"
    info "      session optional pam_exec.so /usr/local/bin/ssh-login-notify"
  fi
  info "  Backup first: $BACKUP_DIR (old files, .env and PAM file; .env backup mode 0600)"
  info "  Source: $(describe_source_selection) (online download; a git clone is its own source)"
  info "  Install: $INSTALL_DIR with symlinks $BIN_DIR/ntfy-send and $BIN_DIR/ssh-login-notify (via install.sh)"
  info "  Verify: ntfy-send --version, ntfy-send --dry-run with the preserved .env, ssh-login-notify executable, PAM line"
  info "  Then move recognised old files to $BACKUP_DIR/moved-from-usr-bin/ (never deleted outright)"
}

if [[ "$DRY_RUN" == "true" ]]; then
  print_preview
  success "Dry run: nothing was changed."
  exit 0
fi

print_preview

# Confirmation: default No. Piped stdin (curl | sudo bash) reads from
# the controlling terminal when there is one; without any terminal the
# migration refuses instead of looping on empty input.
if [[ "$YES" != "true" ]]; then
  answer=""
  if [[ -t 0 ]]; then
    printf 'Migrate this installation now? [y/N] '
    read -r answer || answer=""
  elif { exec 3<>/dev/tty; } 2>/dev/null; then
    printf 'Migrate this installation now? [y/N] ' >&3
    read -r answer <&3 || answer=""
    exec 3>&-
  else
    fail "Migration needs confirmation, but stdin is piped and no terminal is available. Re-run with --yes to migrate without asking: curl -fsSL https://raw.githubusercontent.com/maralexofficial/ntfy-send/main/migrate.sh | sudo bash -s -- --yes"
  fi
  case "$answer" in
    y|Y|yes|YES) ;;
    *) info "Aborted. Nothing was changed."; exit 0 ;;
  esac
fi

# --- Resolve the source (same detection as install.sh) -----------------------
SOURCE_ROOT=""
if [[ -n "$SOURCE_DIR_OVERRIDE" ]]; then
  SOURCE_ROOT="$SOURCE_DIR_OVERRIDE"
else
  SCRIPT_PATH="${BASH_SOURCE[0]:-}"
  if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    SCRIPT_DIR="$(cd -- "$(dirname -- "$SCRIPT_PATH")" && pwd -P)"
    if [[ -f "$SCRIPT_DIR/ntfy-send.sh" && -f "$SCRIPT_DIR/install.sh" && -f "$SCRIPT_DIR/.env.example" && -f "$SCRIPT_DIR/VERSION" ]]; then
      SOURCE_ROOT="$SCRIPT_DIR"
    fi
  fi
fi
if [[ -n "$SOURCE_ROOT" && "$SOURCE_SELECTION_EXPLICIT" == "true" ]]; then
  info "Local source detected: channel/version selection ($(describe_source_selection)) is ignored; the local tree is the migration source."
fi
if [[ -z "$SOURCE_ROOT" ]]; then
  download_source
fi
for required in ntfy-send.sh ssh-login-notify.sh .env.example VERSION install.sh update.sh uninstall.sh migrate.sh; do
  [[ -f "$SOURCE_ROOT/$required" ]] || fail "Required file missing in source: $required. Nothing was changed."
done
NEW_VERSION="$(tr -d '[:space:]' < "$SOURCE_ROOT/VERSION")"
[[ "$NEW_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Invalid version in source VERSION file: '$NEW_VERSION'. Nothing was changed."

# --- Backup first -------------------------------------------------------------
info "Backing up the legacy installation to $BACKUP_DIR"
install -d -m 0755 "$INSTALL_DIR" "$INSTALL_DIR/backup" || fail "Could not create $INSTALL_DIR/backup. Nothing was migrated."
install -d -m 0700 "$BACKUP_DIR" || fail "Could not create backup directory: $BACKUP_DIR"
backup_copy() {
  local src="$1" name="$2"
  if [[ -e "$src" || -L "$src" ]]; then
    cp -a -- "$src" "$BACKUP_DIR/$name" || fail "Backup failed for $src. Migration stopped; old installation left in place. Backup (partial): $BACKUP_DIR"
  fi
}
backup_copy "$OLD_NTFY" "ntfy-send"
backup_copy "$OLD_SSH" "ssh-login-notify"
backup_copy "$CONFIG_FILE" ".env"
[[ -f "$BACKUP_DIR/.env" ]] && chmod 0600 "$BACKUP_DIR/.env"
backup_copy "$PAM_FILE" "sshd"

# --- Install the canonical layout via install.sh ------------------------------
# Reusing install.sh keeps one installer implementation: it copies the
# program files, writes the marker, creates .env only when missing and
# never overwrites an existing one, creates the symlinks and verifies
# with --version + --dry-run. A pre-existing canonical marker (partial
# earlier attempt) is reinstalled explicitly; the .env is preserved.
ALLOW_REINSTALL=false
marker_valid && ALLOW_REINSTALL=true
info "Installing the canonical layout (ntfy-send $NEW_VERSION) via install.sh..."
if ! NTFY_SEND_ROOT="$ROOT" \
     NTFY_SEND_INSTALL_DIR="$INSTALL_DIR" \
     NTFY_SEND_BIN_DIR="$BIN_DIR" \
     NTFY_SEND_CONFIG_DIR="$CONFIG_DIR" \
     NTFY_SEND_TEST_INSTALL="$TEST_MIGRATE" \
     NTFY_SEND_SOURCE_DIR="$SOURCE_ROOT" \
     NTFY_SEND_ALLOW_REINSTALL="$ALLOW_REINSTALL" \
     NTFY_SEND_CHANNEL=stable NTFY_SEND_VERSION='' NTFY_SEND_REF='' \
     bash "$SOURCE_ROOT/install.sh"; then
  fail "Canonical installation or its verification failed. The legacy files and the PAM line were left in place. Backup: $BACKUP_DIR — fix the reported problem (usually $CONFIG_FILE) and re-run migrate.sh."
fi

# The preserved .env must still be byte-identical to the backup copy.
if [[ -f "$BACKUP_DIR/.env" ]]; then
  cmp -s "$BACKUP_DIR/.env" "$CONFIG_FILE" \
    || fail "Verification failed: $CONFIG_FILE changed during installation. Legacy files left in place. Backup: $BACKUP_DIR"
  chmod 0600 "$CONFIG_FILE" || fail "Could not set mode 0600 on $CONFIG_FILE. Backup: $BACKUP_DIR"
fi

# --- Rewrite only the legacy PAM line -----------------------------------------
if [[ "$PAM_OLD" == "true" ]]; then
  PAM_DIR="$(dirname -- "$PAM_FILE")"
  PAM_TMP="$(mktemp "$PAM_DIR/.sshd.ntfy-send.XXXXXX")" \
    || fail "Could not create a temporary file next to $PAM_FILE. Legacy files left in place. Backup: $BACKUP_DIR"
  if ! sed -E '/pam_exec\.so[[:space:]]+\/usr\/bin\/ssh-login-notify([[:space:]]|$)/ s#/usr/bin/ssh-login-notify#/usr/local/bin/ssh-login-notify#g' "$PAM_FILE" > "$PAM_TMP"; then
    rm -f -- "$PAM_TMP"
    fail "Could not rewrite $PAM_FILE. Legacy files left in place. Backup: $BACKUP_DIR"
  fi
  # Write through the existing inode so owner and mode are preserved.
  if ! cat "$PAM_TMP" > "$PAM_FILE"; then
    rm -f -- "$PAM_TMP"
    fail "Could not write $PAM_FILE. Legacy files left in place. Backup: $BACKUP_DIR"
  fi
  rm -f -- "$PAM_TMP"
  info "PAM line updated in $PAM_FILE: /usr/bin/ssh-login-notify -> /usr/local/bin/ssh-login-notify"
elif [[ -f "$PAM_FILE" && "$PAM_NEW" != "true" ]]; then
  warn "No ssh-login-notify line in $PAM_FILE; none was added. Add it by hand for SSH notifications:"
  warn "  session optional pam_exec.so /usr/local/bin/ssh-login-notify"
elif [[ ! -f "$PAM_FILE" ]]; then
  warn "$PAM_FILE does not exist; it was not created. For SSH notifications add to /etc/pam.d/sshd:"
  warn "  session optional pam_exec.so /usr/local/bin/ssh-login-notify"
fi

# --- Verification ---------------------------------------------------------------
verify_fail() {
  # Restore the PAM file when we changed it, so a failed migration
  # leaves the working legacy hook in place.
  if [[ "$PAM_OLD" == "true" && -f "$BACKUP_DIR/sshd" ]]; then
    cat "$BACKUP_DIR/sshd" > "$PAM_FILE" 2>/dev/null \
      && warn "Restored the original $PAM_FILE from the backup."
  fi
  fail "Verification failed: $1 Legacy files were left in place. Backup: $BACKUP_DIR"
}
INSTALLED_VERSION="$("$BIN_DIR/ntfy-send" --version 2>/dev/null)" \
  || verify_fail "$BIN_DIR/ntfy-send --version did not run."
[[ "$INSTALLED_VERSION" == "ntfy-send $NEW_VERSION" ]] \
  || verify_fail "installed version is '$INSTALLED_VERSION', expected 'ntfy-send $NEW_VERSION'."
NTFY_ENV_FILE="$CONFIG_FILE" "$BIN_DIR/ntfy-send" --dry-run "ntfy-send migration test" >/dev/null 2>&1 \
  || verify_fail "$BIN_DIR/ntfy-send --dry-run did not succeed with $CONFIG_FILE."
[[ -x "$BIN_DIR/ssh-login-notify" ]] \
  || verify_fail "$BIN_DIR/ssh-login-notify is not executable."
if [[ "$PAM_OLD" == "true" ]]; then
  pam_has_new_line || verify_fail "$PAM_FILE does not point at /usr/local/bin/ssh-login-notify."
  if pam_has_old_line; then
    verify_fail "$PAM_FILE still contains a legacy /usr/bin/ssh-login-notify line."
  fi
fi

# --- Move recognised legacy files into the backup ------------------------------
MOVED_ANY=false
move_old_file() {
  local path="$1" kind="$2"
  [[ -e "$path" || -L "$path" ]] || return 0
  if looks_like_ours "$path" "$kind"; then
    install -d -m 0700 "$BACKUP_DIR/moved-from-usr-bin" \
      || fail "Could not create $BACKUP_DIR/moved-from-usr-bin. Canonical install is verified and active; $path was left in place."
    mv -- "$path" "$BACKUP_DIR/moved-from-usr-bin/$kind" \
      || fail "Could not move $path into the backup. Canonical install is verified and active; remove $path by hand when ready. Backup: $BACKUP_DIR"
    MOVED_ANY=true
    info "Moved legacy file into the backup: $path -> $BACKUP_DIR/moved-from-usr-bin/$kind"
  else
    warn "Left $path in place: it is not recognised as an ntfy-send legacy file. Remove it by hand if it is yours."
  fi
}
move_old_file "$OLD_NTFY" ntfy-send
move_old_file "$OLD_SSH" ssh-login-notify

success "Migration complete: ntfy-send $NEW_VERSION is installed at $INSTALL_DIR."
info "Configuration preserved: $CONFIG_FILE (mode 0600)"
info "Backup of the legacy installation: $BACKUP_DIR"
if [[ "$MOVED_ANY" == "true" ]]; then
  info "Legacy /usr/bin files were moved, not deleted: $BACKUP_DIR/moved-from-usr-bin/"
fi
info "Test: ntfy-send --dry-run \"Test message\"   (sends nothing)"
