#!/usr/bin/env bash
set -Eeuo pipefail

# Build the reproducible stable-release artifact.
#
# The tarball is built from an explicit runtime allowlist, never from
# "everything in the checkout": tests, CI configuration, local
# reports and secrets cannot leak into a release. The same source
# tree and SOURCE_DATE_EPOCH always produce the same bytes (sorted
# entries, owner/group 0:0, fixed mtime, gzip -n, normalized modes).
#
# Layout: files live in the tarball ROOT (no top-level directory);
# lib/ (libraries ntfy-send.sh sources) and docs/ are subdirectories.
# bootstrap.sh (and already released installers) extract the
# release payload without --strip-components and expect VERSION in
# the root, so this layout must not change. bootstrap.sh (the online
# entry point, releases/latest/download/bootstrap.sh) and the
# installer scripts install.sh, update.sh and migrate.sh are also
# emitted as their own release assets, and SHA256SUMS covers the
# tarball and every script asset.
#
# Usage:
#   bash scripts/build-release.sh [--tag vX.Y.Z] [--output-dir DIR]
#   bash scripts/build-release.sh --check-only [--tag vX.Y.Z]
#
# Outputs in the output directory (default: dist/):
#   ntfy-send-X.Y.Z.tar.gz
#   bootstrap.sh         (online entry point asset, mode 0755)
#   install.sh           (installer asset, mode 0755)
#   update.sh            (updater asset, mode 0755)
#   migrate.sh           (migration asset, mode 0755)
#   SHA256SUMS           (covers the tarball and all script assets)
#   RELEASE-NOTES.md     (extracted from CHANGELOG.md, not an asset)

ROOT_DIR="${NTFY_SEND_RELEASE_SOURCE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
OUTPUT_DIR="dist"
TAG=""
CHECK_ONLY=false
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-}"

fail() { printf '[FAIL] %s\n' "$*" >&2; exit 1; }
info() { printf '[INFO] %s\n' "$*"; }
success() { printf '[ OK ] %s\n' "$*"; }

usage() {
    printf 'Usage: bash scripts/build-release.sh [--tag vX.Y.Z] [--output-dir DIR] [--check-only]\n'
    printf '  --tag vX.Y.Z      Release tag; must match the VERSION file.\n'
    printf '  --output-dir DIR  Artifact directory (default: dist).\n'
    printf '  --check-only      Validate tag/VERSION/CHANGELOG/allowlist only.\n'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --tag)
            [[ $# -ge 2 ]] || fail "--tag requires a value (vX.Y.Z)."
            TAG="$2"; shift 2 ;;
        --tag=*) TAG="${1#--tag=}"; shift ;;
        --output-dir)
            [[ $# -ge 2 ]] || fail "--output-dir requires a value."
            OUTPUT_DIR="$2"; shift 2 ;;
        --output-dir=*) OUTPUT_DIR="${1#--output-dir=}"; shift ;;
        --check-only) CHECK_ONLY=true; shift ;;
        *) fail "Unknown option: $1. See build-release.sh --help." ;;
    esac
done

[[ -f "$ROOT_DIR/VERSION" ]] || fail "VERSION file is missing: $ROOT_DIR/VERSION"
VERSION="$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || fail "VERSION is not a plain MAJOR.MINOR.PATCH version: ${VERSION:-none}"
if [[ -n "$TAG" && "$TAG" != "v$VERSION" ]]; then
    fail "Release tag $TAG does not match VERSION $VERSION."
fi
TAG="v$VERSION"
ASSET="ntfy-send-$VERSION.tar.gz"

# Runtime allowlist: exactly what an installed tree needs.
# build-release.sh itself is a development tool and stays out of
# the tarball.
ALLOWLIST_FILES=(
    .env.example
    CHANGELOG.md
    LICENSE
    README.md
    VERSION
    bootstrap.sh
    guard.json
    install.sh
    migrate.sh
    ntfy-send.sh
    scripts/guard.py
    ssh-login-notify.sh
    uninstall.sh
    update.sh
)
ALLOWLIST_DIRS=(
    docs
    lib
)
ENTRYPOINTS=(
    bootstrap.sh
    install.sh
    migrate.sh
    ntfy-send.sh
    ssh-login-notify.sh
    uninstall.sh
    update.sh
)

for file in "${ALLOWLIST_FILES[@]}"; do
    [[ -f "$ROOT_DIR/$file" && ! -L "$ROOT_DIR/$file" ]] \
        || fail "Allowlisted release file is missing or a symlink: $file"
done
for dir in "${ALLOWLIST_DIRS[@]}"; do
    [[ -d "$ROOT_DIR/$dir" && ! -L "$ROOT_DIR/$dir" ]] \
        || fail "Allowlisted release directory is missing or a symlink: $dir"
    if find "$ROOT_DIR/$dir" -type l -print -quit | grep -q .; then
        fail "Allowlisted release directory contains a symlink: $dir"
    fi
done
for entrypoint in "${ENTRYPOINTS[@]}"; do
    [[ -f "$ROOT_DIR/$entrypoint" ]] \
        || fail "Release entrypoint is missing: $entrypoint"
done
# ntfy-send.sh sources lib/*.sh (mode 0644 in the tarball).
for lib_file in lib/help.sh lib/validate.sh lib/config.sh lib/args.sh lib/send.sh; do
    [[ -f "$ROOT_DIR/$lib_file" && ! -L "$ROOT_DIR/$lib_file" ]] \
        || fail "Allowlisted release library is missing or a symlink: $lib_file"
done

# Release notes come from the CHANGELOG section for this version.
[[ -f "$ROOT_DIR/CHANGELOG.md" ]] || fail "CHANGELOG.md is missing."
NOTES_TMP="$(mktemp)"
trap 'rm -f -- "$NOTES_TMP"' EXIT
{
    printf '## v%s\n' "$VERSION"
    awk -v version="$VERSION" '
        $0 ~ "^## \\[" version "\\]" { found=1; next }
        found && /^## \[/ { exit }
        found { print }
    ' "$ROOT_DIR/CHANGELOG.md"
} > "$NOTES_TMP"
# The section body (everything after the header) must be non-empty.
if ! tail -n +2 "$NOTES_TMP" | grep -q '[^[:space:]]'; then
    fail "CHANGELOG.md has no non-empty section for $VERSION."
fi

if [[ "$CHECK_ONLY" == true ]]; then
    success "Release check passed for $TAG (VERSION and CHANGELOG agree, allowlist complete)."
    exit 0
fi

if [[ -z "$SOURCE_DATE_EPOCH" ]]; then
    if git -C "$ROOT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        SOURCE_DATE_EPOCH="$(git -C "$ROOT_DIR" log -1 --format=%ct)"
    else
        SOURCE_DATE_EPOCH=0
    fi
fi
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] \
    || fail "SOURCE_DATE_EPOCH is not a Unix timestamp: $SOURCE_DATE_EPOCH"

mkdir -p -- "$OUTPUT_DIR"
OUTPUT_DIR="$(cd -- "$OUTPUT_DIR" && pwd -P)"
STAGING="$(mktemp -d)"
trap 'rm -rf -- "$STAGING"; rm -f -- "$NOTES_TMP"' EXIT

for file in "${ALLOWLIST_FILES[@]}"; do
    mkdir -p -- "$STAGING/$(dirname -- "$file")"
    cp -a -- "$ROOT_DIR/$file" "$STAGING/$file"
done
for dir in "${ALLOWLIST_DIRS[@]}"; do
    cp -a -- "$ROOT_DIR/$dir" "$STAGING/$dir"
done

# Normalize modes: directories and entrypoints 0755, everything else
# 0644. Snapshot pushes strip executable bits, so the artifact must
# not inherit whatever modes the checkout happens to have.
find "$STAGING" -type d -exec chmod a-st,u=rwx,go=rx {} +
find "$STAGING" -type f -exec chmod a-st,u=rw,go=r {} +
for entrypoint in "${ENTRYPOINTS[@]}"; do
    chmod a-st,u=rwx,go=rx "$STAGING/$entrypoint"
done

# Sorted entry list + fixed owner/mtime + gzip -n = reproducible
# bytes. Entries are relative to the staging root, so files land in
# the tarball root (see the layout note at the top).
FILE_LIST="$(mktemp)"
trap 'rm -rf -- "$STAGING"; rm -f -- "$NOTES_TMP" "$FILE_LIST"' EXIT
(
    cd -- "$STAGING"
    find . -mindepth 1 -print | sed 's|^\./||' | LC_ALL=C sort > "$FILE_LIST"
    tar --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" --no-recursion \
        -cf - -T "$FILE_LIST" | gzip -n > "$OUTPUT_DIR/$ASSET"
)
cp -- "$NOTES_TMP" "$OUTPUT_DIR/RELEASE-NOTES.md"
SCRIPT_ASSETS=(bootstrap.sh install.sh update.sh migrate.sh)
for script_asset in "${SCRIPT_ASSETS[@]}"; do
    install -m 0755 "$ROOT_DIR/$script_asset" "$OUTPUT_DIR/$script_asset"
done
(
    cd -- "$OUTPUT_DIR"
    sha256sum "$ASSET" "${SCRIPT_ASSETS[@]}" > SHA256SUMS
    sha256sum --check SHA256SUMS >/dev/null
)

# Verify the artifact we just built: no forbidden paths, VERSION in
# the root and matching, entrypoints executable.
listing="$(tar -tzf "$OUTPUT_DIR/$ASSET")"
if printf '%s\n' "$listing" | sort | uniq -d | grep -q .; then
    fail "Release artifact contains duplicate entries."
fi
for forbidden in '^tests/' '(^|/)\.github/' '(^|/)\.git/' '(^|/)\.env$' \
    '^scripts/build-release\.sh$'; do
    if printf '%s\n' "$listing" | grep -Eq "$forbidden"; then
        fail "Release artifact contains a forbidden path matching: $forbidden"
    fi
done
printf '%s\n' "$listing" | grep -Fxq "VERSION" \
    || fail "Release artifact does not contain VERSION in the root."
extracted_version="$(tar -xzOf "$OUTPUT_DIR/$ASSET" "VERSION" | tr -d '[:space:]')"
[[ "$extracted_version" == "$VERSION" ]] \
    || fail "Release artifact VERSION is $extracted_version, expected $VERSION."
verbose="$(tar -tvzf "$OUTPUT_DIR/$ASSET")"
for entrypoint in "${ENTRYPOINTS[@]}"; do
    printf '%s\n' "$verbose" | grep -E "^-rwxr-xr-x .* $entrypoint\$" >/dev/null \
        || fail "Release entrypoint is not 0755 in the artifact: $entrypoint"
done

# Every script asset must be the allowlisted file, executable, and
# covered by SHA256SUMS next to the tarball.
for script_asset in "${SCRIPT_ASSETS[@]}"; do
    [[ -x "$OUTPUT_DIR/$script_asset" ]] \
        || fail "Release script asset is missing or not executable: $OUTPUT_DIR/$script_asset"
    cmp -s "$ROOT_DIR/$script_asset" "$OUTPUT_DIR/$script_asset" \
        || fail "Release script asset differs from the source $script_asset."
done
for asset_name in "$ASSET" "${SCRIPT_ASSETS[@]}"; do
    grep -Eq "^[0-9a-f]{64}  ${asset_name//./\\.}$" "$OUTPUT_DIR/SHA256SUMS" \
        || fail "SHA256SUMS has no checksum line for $asset_name."
done

info "Release artifact: $OUTPUT_DIR/$ASSET"
info "Script assets:    bootstrap.sh install.sh update.sh migrate.sh (in $OUTPUT_DIR)"
info "Checksum file:    $OUTPUT_DIR/SHA256SUMS"
info "Release notes:    $OUTPUT_DIR/RELEASE-NOTES.md"
success "Built $ASSET for $TAG (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)."
