#!/usr/bin/env bash
set -Eeuo pipefail

# ntfy-send bootstrap: the one release-channel mechanism for online
# install/update/migrate (development/production standard).
#
#   bash bootstrap.sh install [--channel stable|dev]
#                             [--version vX.Y.Z] [installer args...]
#   bash bootstrap.sh update  [--channel stable|dev]
#                             [--version vX.Y.Z] [--allow-downgrade] [ref]
#   bash bootstrap.sh migrate [--channel stable|dev]
#                             [--version vX.Y.Z] [--dry-run] [--yes] [ref]
#
# Default channel is stable: the latest non-prerelease GitHub
# Release, resolved through the GitHub API so the tarball and
# SHA256SUMS always come from the same tag. The tarball checksum is
# verified before extraction and the payload VERSION must match the
# tag; a missing release, a missing asset or a checksum mismatch
# aborts (fail closed) and never falls back to main. --version pins
# one exact release (in update mode also the explicit rollback).
# --channel dev is the explicit opt-in to the development state on
# main, unverified. NTFY_SEND_REF / a positional ref in update and
# migrate mode is the legacy unverified git-ref override.
#
# The repository slug comes from NTFY_SEND_REPO when set; otherwise
# it is derived from the origin of the local git clone bootstrap
# runs in/near (https, ssh and SSH-alias remote forms), falling back
# to the documented default maralexofficial/ntfy-send without a
# clone or with an unparseable origin. The same slug is used for
# the stable and the dev channel.
#
# Selection flags and environment (NTFY_SEND_CHANNEL,
# NTFY_SEND_VERSION, NTFY_SEND_REPO, NTFY_SEND_REF) are consumed
# here and never forwarded: the extracted install.sh/update.sh/
# migrate.sh run their local tree and cannot recurse into another
# download. Those scripts are local-tree only; online entry is
# always this bootstrap, e.g.:
#   curl -fsSL https://github.com/maralexofficial/ntfy-send/releases/latest/download/bootstrap.sh | sudo bash -s -- install
# From a git clone, run bash install.sh / bash update.sh /
# bash migrate.sh directly; the clone is the source.

REPO_SLUG="${NTFY_SEND_REPO:-maralexofficial/ntfy-send}"
REF="${NTFY_SEND_REF:-}"
CHANNEL="${NTFY_SEND_CHANNEL:-stable}"
VERSION_PIN="${NTFY_SEND_VERSION:-}"
SOURCE_FROM_RELEASE=false
SOURCE_ROOT=""
TEMP_DIR=""
MODE=""
FORWARD_ARGS=()

info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage:
  bash bootstrap.sh install [--channel stable|dev] [--version vX.Y.Z]
  bash bootstrap.sh update  [--channel stable|dev] [--version vX.Y.Z]
                            [--allow-downgrade] [ref]
  bash bootstrap.sh migrate [--channel stable|dev] [--version vX.Y.Z]
                            [--dry-run] [--yes] [ref]

Download ntfy-send through the release channel and run its
installer, updater or migration from the extracted tree.

Source selection:
  (default)        Latest stable GitHub Release, SHA-256 verified.
                   No stable release fails closed; there is no
                   silent fallback to main.
  --version vX.Y.Z Exactly that stable release (pin), SHA-256
                   verified. In update mode, pinning an older
                   release is the explicit rollback.
  --channel dev    Main branch archive, unverified. Development
                   state only, not for production.
  ref              Legacy positional git ref (update/migrate only),
                   unverified; overrides the channel selection.
Environment: NTFY_SEND_CHANNEL, NTFY_SEND_VERSION, NTFY_SEND_REPO
(owner/repo; wins over the slug derived from the local clone's
origin, default maralexofficial/ntfy-send), NTFY_SEND_REF (legacy
explicit git ref, unverified).
Selection flags/environment are consumed by bootstrap.sh and are
not forwarded to the extracted script. Remaining arguments are
forwarded (update: --allow-downgrade; migrate: --dry-run, --yes).
EOF
}

# --- Release channel (the single implementation) -----------------------------
# Source selection:
#   default          latest stable GitHub Release, SHA-256 verified
#   --version vX.Y.Z that exact release, SHA-256 verified (pin/rollback)
#   --channel dev    main branch archive, unverified (development only)
#   NTFY_SEND_REF    legacy explicit git ref archive, unverified
# No stable release, a missing asset or a checksum mismatch fails
# closed: there is never a silent fallback to main.
# resolve_repo_slug: NTFY_SEND_REPO wins. Otherwise derive owner/repo
# from the origin URL of the git clone in/near the current directory
# (https://github.com/owner/repo(.git), git@github.com:owner/repo(.git),
# git@<ssh-alias>:owner/repo(.git), ssh://git@host/owner/repo(.git)).
# Without a clone the documented default stays; an unparseable or
# invalid origin falls back to the default with an info line instead
# of aborting. The origin URL itself is never printed (it could
# carry credentials).
resolve_repo_slug() {
  [[ -n "${NTFY_SEND_REPO:-}" ]] && return 0
  command -v git >/dev/null 2>&1 || return 0
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  local origin url path slug
  origin="$(git remote get-url origin 2>/dev/null)" || return 0
  [[ -n "$origin" ]] || return 0
  url="${origin%/}"
  url="${url%.git}"
  case "$url" in
    *://*)
      local rest="${url#*://}"
      [[ "$rest" == */* ]] || path=""
      path="${rest#*/}"
      ;;
    *:*)
      path="${url#*:}"
      ;;
    *)
      path=""
      ;;
  esac
  slug="${path#/}"
  slug="${slug%/}"
  if [[ "$slug" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$slug" != *".."* ]]; then
    REPO_SLUG="$slug"
    info "Repository: $REPO_SLUG (derived from local clone origin; override with NTFY_SEND_REPO)"
  else
    info "Could not derive a repository slug from the local clone origin; using default $REPO_SLUG (override with NTFY_SEND_REPO)."
  fi
}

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
  SOURCE_FROM_RELEASE=true
}

# --- Argument parsing ---------------------------------------------------------
if [[ $# -lt 1 ]]; then
  printf '[FAIL] Missing mode: expected install, update or migrate.\n' >&2
  usage >&2
  exit 1
fi
case "$1" in
  install|update|migrate) MODE="$1"; shift ;;
  -h|--help) usage; exit 0 ;;
  *)
    printf '[FAIL] Unknown mode: %s (expected install, update or migrate).\n' "$1" >&2
    usage >&2
    exit 1
    ;;
esac

REF_FROM_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --channel) [[ $# -ge 2 ]] || fail "--channel needs a value: stable or dev."; CHANNEL="$2"; shift 2 ;;
    --channel=*) CHANNEL="${1#--channel=}"; shift ;;
    --version) [[ $# -ge 2 ]] || fail "--version needs a value: vX.Y.Z."; VERSION_PIN="$2"; shift 2 ;;
    --version=*) VERSION_PIN="${1#--version=}"; shift ;;
    --) shift; FORWARD_ARGS+=("$@"); break ;;
    --*) FORWARD_ARGS+=("$1"); shift ;;
    *)
      if [[ "$MODE" != "install" && -z "$REF_FROM_ARG" ]]; then
        REF_FROM_ARG="$1"
      else
        FORWARD_ARGS+=("$1")
      fi
      shift
      ;;
  esac
done
if [[ -n "$REF_FROM_ARG" ]]; then REF="$REF_FROM_ARG"; fi
resolve_repo_slug
validate_source_selection

# shellcheck disable=SC2317 # invoked via the EXIT trap below
cleanup() {
  if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then rm -rf -- "$TEMP_DIR"; fi
}
trap cleanup EXIT
trap 'warn "Bootstrap aborted by INT."; exit 130' INT
trap 'warn "Bootstrap aborted by TERM."; exit 143' TERM

download_source

SCRIPT="$SOURCE_ROOT/$MODE.sh"
[[ -f "$SCRIPT" ]] || fail "Downloaded payload does not contain $MODE.sh. Nothing was changed."

# Run the extracted script as a local tree. Selection environment is
# removed so it cannot trigger another download; a verified pinned
# release is signalled explicitly for the update rollback allowance.
PINNED_RELEASE=""
if [[ -n "$VERSION_PIN" && "$SOURCE_FROM_RELEASE" == "true" ]]; then
  PINNED_RELEASE="$VERSION_PIN"
fi
set +e
env -u NTFY_SEND_CHANNEL -u NTFY_SEND_VERSION -u NTFY_SEND_REF \
    -u NTFY_SEND_REPO \
    NTFY_SEND_SOURCE_DIR="$SOURCE_ROOT" \
    NTFY_SEND_PINNED_RELEASE="$PINNED_RELEASE" \
    bash "$SCRIPT" "${FORWARD_ARGS[@]}"
EXIT_CODE=$?
set -e
exit "$EXIT_CODE"
