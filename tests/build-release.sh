#!/bin/bash
#
# tests/build-release.sh - test scripts/build-release.sh.
#
# Hermetic: builds go to temp output directories with a fixed
# SOURCE_DATE_EPOCH, no network is used and nothing outside the temp
# roots is touched. Run from the repository root:
# bash tests/build-release.sh
#
# Exit code 0 means all tests passed.

set -u
cd "$(dirname "$0")/.." || exit 1
CURRENT_VERSION="$(tr -d '[:space:]' < VERSION)"

PASS=0
FAIL=0
FAILED_TESTS=()

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok() { PASS=$((PASS + 1)); echo "PASS: $1"; }
not_ok() { FAIL=$((FAIL + 1)); FAILED_TESTS+=("$1"); echo "FAIL: $1" >&2; }
assert_eq() {
  if [[ "$2" == "$3" ]]; then ok "$1"; else not_ok "$1 (expected: [$2], got: [$3])"; fi
}
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then ok "$1"; else not_ok "$1 (missing: [$2] in [$3])"; fi
}
assert_file() {
  if [[ -f "$2" ]]; then ok "$1"; else not_ok "$1 (missing file: $2)"; fi
}

# --- 1. --check-only passes for the current version --------------------
OUT="$(bash scripts/build-release.sh --check-only --tag "v$CURRENT_VERSION" 2>&1)"
EXIT=$?
assert_eq "check-only: exit 0" "0" "$EXIT"
assert_contains "check-only: message" "Release check passed for v$CURRENT_VERSION" "$OUT"

# --- 2. Tag mismatch fails closed --------------------------------------
OUT="$(bash scripts/build-release.sh --check-only --tag v0.0.0 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "tag mismatch: exit non-zero"; else not_ok "tag mismatch: exit non-zero (got 0)"; fi
assert_contains "tag mismatch: message" "does not match VERSION $CURRENT_VERSION" "$OUT"

# --- 3. Unknown option fails -------------------------------------------
OUT="$(bash scripts/build-release.sh --nope 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "unknown option: exit non-zero"; else not_ok "unknown option: exit non-zero (got 0)"; fi
assert_contains "unknown option: message" "Unknown option: --nope" "$OUT"

# --- 4. Build into a temp output directory -----------------------------
export SOURCE_DATE_EPOCH=1700000000
OUT="$(bash scripts/build-release.sh --tag "v$CURRENT_VERSION" --output-dir "$TMP/dist1" 2>&1)"
EXIT=$?
assert_eq "build: exit 0" "0" "$EXIT"
ASSET="ntfy-send-$CURRENT_VERSION.tar.gz"
assert_file "build: tarball exists" "$TMP/dist1/$ASSET"
assert_file "build: SHA256SUMS exists" "$TMP/dist1/SHA256SUMS"
SUMS="$(cat "$TMP/dist1/SHA256SUMS")"
for script_asset in bootstrap.sh install.sh update.sh migrate.sh; do
    assert_file "build: $script_asset asset exists" "$TMP/dist1/$script_asset"
    if [[ -x "$TMP/dist1/$script_asset" ]]; then ok "build: $script_asset asset is executable"; else not_ok "build: $script_asset asset is executable"; fi
    assert_contains "build: SHA256SUMS covers $script_asset" "  $script_asset" "$SUMS"
done
assert_contains "build: SHA256SUMS covers tarball" "  $ASSET" "$SUMS"
assert_file "build: RELEASE-NOTES.md exists" "$TMP/dist1/RELEASE-NOTES.md"
if (cd "$TMP/dist1" && sha256sum --check SHA256SUMS >/dev/null 2>&1); then
  ok "build: SHA256SUMS verifies"
else
  not_ok "build: SHA256SUMS verifies"
fi

# --- 5. Tarball layout: files in the root, allowlist only --------------
LISTING="$(tar -tzf "$TMP/dist1/$ASSET")"
for expected in VERSION ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh \
  migrate.sh update.sh uninstall.sh README.md LICENSE CHANGELOG.md \
  .env.example guard.json scripts/guard.py docs/INSTALL.md; do
  if printf '%s\n' "$LISTING" | grep -Fxq "$expected"; then
    ok "tarball contains $expected"
  else
    not_ok "tarball contains $expected"
  fi
done
for forbidden in 'tests/' '.github/' '.git/' 'scripts/build-release.sh' 'file-list.txt'; do
  if printf '%s\n' "$LISTING" | grep -Fq "$forbidden"; then
    not_ok "tarball excludes $forbidden"
  else
    ok "tarball excludes $forbidden"
  fi
done
if printf '%s\n' "$LISTING" | grep -Eq '(^|/)\.env$'; then
  not_ok "tarball excludes .env"
else
  ok "tarball excludes .env"
fi
EXTRACTED_VERSION="$(tar -xzOf "$TMP/dist1/$ASSET" VERSION | tr -d '[:space:]')"
assert_eq "tarball: VERSION content" "$CURRENT_VERSION" "$EXTRACTED_VERSION"

# --- 6. Entrypoints are 0755, other files 0644 --------------------------
VERBOSE="$(tar -tvzf "$TMP/dist1/$ASSET")"
for entrypoint in ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh \
  migrate.sh update.sh uninstall.sh; do
  if printf '%s\n' "$VERBOSE" | grep -E "^-rwxr-xr-x .* $entrypoint\$" >/dev/null; then
    ok "tarball: $entrypoint is 0755"
  else
    not_ok "tarball: $entrypoint is 0755"
  fi
done
if printf '%s\n' "$VERBOSE" | grep -E "^-rw-r--r-- .* VERSION\$" >/dev/null; then
  ok "tarball: VERSION is 0644"
else
  not_ok "tarball: VERSION is 0644"
fi

# --- 7. Release notes come from the CHANGELOG section ------------------
NOTES="$(cat "$TMP/dist1/RELEASE-NOTES.md")"
assert_contains "notes: version header" "## v$CURRENT_VERSION" "$NOTES"
if [[ -n "$(tail -n +2 "$TMP/dist1/RELEASE-NOTES.md" | tr -d '[:space:]')" ]]; then
  ok "notes: section body non-empty"
else
  not_ok "notes: section body non-empty"
fi

# --- 8. Reproducible: same epoch, identical bytes ----------------------
OUT="$(bash scripts/build-release.sh --tag "v$CURRENT_VERSION" --output-dir "$TMP/dist2" 2>&1)"
EXIT=$?
assert_eq "rebuild: exit 0" "0" "$EXIT"
HASH1="$(sha256sum "$TMP/dist1/$ASSET" | awk '{print $1}')"
HASH2="$(sha256sum "$TMP/dist2/$ASSET" | awk '{print $1}')"
assert_eq "reproducible: identical tarball hash" "$HASH1" "$HASH2"

echo
echo "Tests: $PASS passed, $FAIL failed."
if [[ "$FAIL" -ne 0 ]]; then
  printf 'Failed: %s\n' "${FAILED_TESTS[*]}" >&2
  exit 1
fi
