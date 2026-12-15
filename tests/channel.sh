#!/bin/bash
#
# tests/channel.sh - test the release-channel source selection of
# bootstrap.sh (install/update/migrate modes) and the local-tree
# behaviour of install.sh/update.sh/migrate.sh.
#
# Hermetic: a mock curl earlier in PATH serves fixture GitHub API
# responses, release tarballs and SHA256SUMS files from a temp
# directory. No network is used and nothing outside the temp roots
# is touched. bootstrap.sh runs piped (bash -s -- <mode> <
# bootstrap.sh) so the online download path is exercised, not the
# clone path.
# Run from the repository root: bash tests/channel.sh
#
# Exit code 0 means all tests passed.

set -u
cd "$(dirname "$0")/.." || exit 1

PASS=0
FAIL=0
FAILED_TESTS=()

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

unset NTFY_SEND_CHANNEL NTFY_SEND_VERSION NTFY_SEND_REF NTFY_SEND_REPO \
  NTFY_SEND_SOURCE_DIR NTFY_SEND_ROOT NTFY_SEND_PINNED_RELEASE
export NTFY_SEND_TEST_INSTALL=true
export FIXTURES="$TMP/fixtures"
export MOCK_CURL_LOG="$TMP/curl.log"
mkdir -p "$FIXTURES" "$TMP/bin"
: > "$MOCK_CURL_LOG"

ok() { PASS=$((PASS + 1)); echo "PASS: $1"; }
not_ok() { FAIL=$((FAIL + 1)); FAILED_TESTS+=("$1"); echo "FAIL: $1" >&2; }
assert_eq() {
  if [[ "$2" == "$3" ]]; then ok "$1"; else not_ok "$1 (expected: [$2], got: [$3])"; fi
}
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then ok "$1"; else not_ok "$1 (missing: [$2] in [$3])"; fi
}
assert_not_contains() {
  if [[ "$3" != *"$2"* ]]; then ok "$1"; else not_ok "$1 (unexpected: [$2] in [$3])"; fi
}
assert_file() {
  if [[ -f "$2" ]]; then ok "$1"; else not_ok "$1 (missing file: $2)"; fi
}
assert_no_file() {
  if [[ ! -e "$2" ]]; then ok "$1"; else not_ok "$1 (unexpected file: $2)"; fi
}
assert_exit_nonzero() {
  if [[ "$2" -ne 0 ]]; then ok "$1"; else not_ok "$1 (exit was 0)"; fi
}

# --- Fixtures ---------------------------------------------------------------
# Payload trees: this checkout with a fixture VERSION.
make_payload() { # make_payload <version> <dir>
  mkdir -p "$2"
  cp -a ntfy-send.sh ssh-login-notify.sh bootstrap.sh install.sh \
    update.sh uninstall.sh migrate.sh .env.example README.md LICENSE \
    CHANGELOG.md "$2/"
  printf '%s\n' "$1" > "$2/VERSION"
}
# Release tarball: files at the archive root (release workflow layout).
make_release() { # make_release <version>
  local src="$TMP/payload-$1"
  make_payload "$1" "$src"
  (cd "$src" && tar -czf "$FIXTURES/ntfy-send-$1.tar.gz" .)
  cp -a bootstrap.sh "$FIXTURES/bootstrap-fixture.sh"
  (cd "$FIXTURES" && sha256sum "ntfy-send-$1.tar.gz" > "SHA256SUMS-v$1" \
    && printf '%s  bootstrap.sh\n' \
      "$(sha256sum bootstrap-fixture.sh | awk '{print $1}')" \
      >> "SHA256SUMS-v$1")
}
make_release_json() { # make_release_json <version> <file> [noassets]
  local ver="$1" file="$2" assets="${3:-assets}"
  {
    printf '{\n  "tag_name": "v%s",\n  "name": "v%s",\n  "assets": [' "$ver" "$ver"
    if [[ "$assets" == "assets" ]]; then
      printf '\n    {\n      "name": "ntfy-send-%s.tar.gz",\n' "$ver"
      printf '      "browser_download_url": "https://github.com/maralexofficial/ntfy-send/releases/download/v%s/ntfy-send-%s.tar.gz"\n    },\n' "$ver" "$ver"
      printf '    {\n      "name": "bootstrap.sh",\n'
      printf '      "browser_download_url": "https://github.com/maralexofficial/ntfy-send/releases/download/v%s/bootstrap.sh"\n    },\n' "$ver"
      printf '    {\n      "name": "SHA256SUMS",\n'
      printf '      "browser_download_url": "https://github.com/maralexofficial/ntfy-send/releases/download/v%s/SHA256SUMS"\n    }\n  ' "$ver"
    fi
    printf ']\n}\n'
  } > "$file"
}
make_release 1.1.0
make_release 1.0.0
make_release_json 1.1.0 "$FIXTURES/release-latest.json"
make_release_json 1.1.0 "$FIXTURES/release-v1.1.0.json"
make_release_json 1.0.0 "$FIXTURES/release-v1.0.0.json"
make_release_json 1.1.0 "$FIXTURES/release-noassets.json" noassets
# Dev / ref archives: GitHub archive layout with a prefix directory.
make_archive() { # make_archive <version> <prefix> <file>
  local src="$TMP/archive-$2"
  make_payload "$1" "$src/$2"
  (cd "$src" && tar -czf "$3" "$2")
}
make_archive 1.2.0 ntfy-send-main "$FIXTURES/dev.tar.gz"
make_archive 1.0.0 ntfy-send-legacyref "$FIXTURES/ref.tar.gz"

# --- Mock curl ----------------------------------------------------------------
cat > "$TMP/bin/curl" <<'MOCK'
#!/bin/bash
out="" url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H) shift 2 ;;
    --*) shift ;;
    *) url="$1"; shift ;;
  esac
done
printf '%s\n' "$url" >> "$MOCK_CURL_LOG"
case "$url" in
  *api.github.com/repos/*/releases/latest)
    [[ "${MOCK_API_FAIL:-}" == "1" ]] && exit 22
    cp "${MOCK_LATEST_JSON:-$FIXTURES/release-latest.json}" "$out" ;;
  *api.github.com/repos/*/releases/tags/*)
    tag="${url##*/}"
    [[ -f "$FIXTURES/release-$tag.json" ]] || exit 22
    cp "$FIXTURES/release-$tag.json" "$out" ;;
  *releases/download/*/ntfy-send-*.tar.gz)
    cp "$FIXTURES/${url##*/}" "$out" ;;
  *releases/download/*/SHA256SUMS)
    rest="${url%/SHA256SUMS}"; tag="${rest##*/}"
    if [[ "${MOCK_SUMS_CORRUPT:-}" == "1" ]]; then
      printf '%064d  ntfy-send-%s.tar.gz\n' 0 "${tag#v}" > "$out"
    else
      cp "$FIXTURES/SHA256SUMS-$tag" "$out"
    fi ;;
  *archive/main.tar.gz)
    cp "$FIXTURES/dev.tar.gz" "$out" ;;
  *archive/*.tar.gz)
    cp "$FIXTURES/ref.tar.gz" "$out" ;;
  *)
    echo "mock curl: unexpected URL: $url" >&2; exit 22 ;;
esac
MOCK
chmod +x "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"

installed_version() { tr -d '[:space:]' < "$1/opt/ntfy-send/VERSION" 2>/dev/null || echo MISSING; }

# --- 1. Default install: latest stable release, verified ---------------------
R="$TMP/root-default"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "default install: exit 0" "0" "$EXIT"
assert_eq "default install: latest stable 1.1.0" "1.1.0" "$(installed_version "$R")"
assert_contains "default install: checksum verified" "SHA-256 checksum verified" "$OUT"
assert_contains "default install: API latest queried" "releases/latest" "$(cat "$MOCK_CURL_LOG")"
assert_not_contains "default install: no main archive" "archive/main" "$(cat "$MOCK_CURL_LOG")"

# --- 2. Pinned install ---------------------------------------------------------
R="$TMP/root-pin"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install --version v1.0.0 < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "pin install: exit 0" "0" "$EXIT"
assert_eq "pin install: version 1.0.0" "1.0.0" "$(installed_version "$R")"
assert_contains "pin install: API tag queried" "releases/tags/v1.0.0" "$(cat "$MOCK_CURL_LOG")"

# --- 3. Dev channel --------------------------------------------------------------
R="$TMP/root-dev"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install --channel dev < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "dev install: exit 0" "0" "$EXIT"
assert_eq "dev install: main payload 1.2.0" "1.2.0" "$(installed_version "$R")"
assert_contains "dev install: unverified warning" "unverified" "$OUT"
assert_not_contains "dev install: no API call" "api.github.com" "$(cat "$MOCK_CURL_LOG")"

# --- 4. Fail closed: no stable release -------------------------------------------
R="$TMP/root-norelease"
OUT="$(MOCK_API_FAIL=1 NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "no release: exit non-zero" "$EXIT"
assert_contains "no release: fail-closed message" "Refusing to fall back to main" "$OUT"
assert_no_file "no release: nothing installed" "$R/opt/ntfy-send/.ntfy-send-install"

# --- 5. Fail closed: checksum mismatch ---------------------------------------------
R="$TMP/root-badsum"
OUT="$(MOCK_SUMS_CORRUPT=1 NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "checksum mismatch: exit non-zero" "$EXIT"
assert_contains "checksum mismatch: message" "Checksum mismatch" "$OUT"
assert_no_file "checksum mismatch: nothing installed" "$R/opt/ntfy-send/.ntfy-send-install"

# --- 6. Fail closed: release without assets ------------------------------------------
R="$TMP/root-noassets"
OUT="$(MOCK_LATEST_JSON="$FIXTURES/release-noassets.json" NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "missing assets: exit non-zero" "$EXIT"
assert_contains "missing assets: message" "does not provide both" "$OUT"
assert_no_file "missing assets: nothing installed" "$R/opt/ntfy-send/.ntfy-send-install"

# --- 7. Fail closed: pinned release does not exist -------------------------------------
R="$TMP/root-badpin"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install --version v9.9.9 < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "unknown pin: exit non-zero" "$EXIT"
assert_contains "unknown pin: message" "Release v9.9.9 was not found" "$OUT"
assert_no_file "unknown pin: nothing installed" "$R/opt/ntfy-send/.ntfy-send-install"

# --- 8. Invalid selections are rejected before any change --------------------------------
R="$TMP/root-invalid"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install --channel dev --version v1.0.0 < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "conflict dev+pin: exit non-zero" "$EXIT"
assert_contains "conflict dev+pin: message" "cannot be combined" "$OUT"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install --channel beta < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "invalid channel: exit non-zero" "$EXIT"
assert_contains "invalid channel: message" "Invalid channel" "$OUT"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install --version 1.0.0 < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "invalid version: exit non-zero" "$EXIT"
assert_contains "invalid version: message" "Invalid version" "$OUT"
OUT="$(NTFY_SEND_REPO=noslash NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "invalid repo slug: exit non-zero" "$EXIT"
assert_no_file "invalid selections: nothing installed" "$R/opt/ntfy-send/.ntfy-send-install"

# --- 9. Environment overrides ---------------------------------------------------------------
R="$TMP/root-envpin"
OUT="$(NTFY_SEND_VERSION=v1.0.0 NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "env pin: exit 0" "0" "$EXIT"
assert_eq "env pin: version 1.0.0" "1.0.0" "$(installed_version "$R")"
R="$TMP/root-envdev"
OUT="$(NTFY_SEND_CHANNEL=dev NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "env dev: exit 0" "0" "$EXIT"
assert_eq "env dev: main payload 1.2.0" "1.2.0" "$(installed_version "$R")"
R="$TMP/root-envconflict"
OUT="$(NTFY_SEND_CHANNEL=dev NTFY_SEND_ROOT="$R" bash -s -- install --version v1.0.0 < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "env dev + pin arg: exit non-zero" "$EXIT"

# --- 10. Legacy NTFY_SEND_REF override ---------------------------------------------------------
R="$TMP/root-ref"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_REF=legacyref NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "ref override: exit 0" "0" "$EXIT"
assert_eq "ref override: ref payload 1.0.0" "1.0.0" "$(installed_version "$R")"
assert_contains "ref override: legacy warning" "legacy expert override" "$OUT"
assert_contains "ref override: archive URL" "archive/legacyref.tar.gz" "$(cat "$MOCK_CURL_LOG")"

# --- 11. Update: no-op, pinned rollback, update back, downgrade guard ----------------------------
R="$TMP/root-update"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "update setup install: exit 0" "0" "$EXIT"
printf '%s\n' 'TOKEN=tk_kept_token' 'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=kept-topic' \
  > "$R/etc/ntfy-send/.env"
chmod 0600 "$R/etc/ntfy-send/.env"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- update < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "update no-op: exit 0" "0" "$EXIT"
assert_contains "update no-op: message" "already up to date" "$OUT"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- update --version v1.0.0 < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "pinned rollback: exit 0" "0" "$EXIT"
assert_eq "pinned rollback: version 1.0.0" "1.0.0" "$(installed_version "$R")"
assert_contains "pinned rollback: message" "Explicit rollback" "$OUT"
assert_contains "pinned rollback: .env preserved" "tk_kept_token" "$(cat "$R/etc/ntfy-send/.env")"
if [[ -d "$R/opt/ntfy-send/backup" ]]; then ok "pinned rollback: backup created"; else not_ok "pinned rollback: backup created"; fi
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- update < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "update back to latest: exit 0" "0" "$EXIT"
assert_eq "update back to latest: version 1.1.0" "1.1.0" "$(installed_version "$R")"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- update legacyref < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "ref downgrade without pin: exit non-zero" "$EXIT"
assert_contains "ref downgrade without pin: message" "Refusing downgrade" "$OUT"
assert_eq "ref downgrade refused: version unchanged" "1.1.0" "$(installed_version "$R")"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- update --allow-downgrade legacyref < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "ref downgrade allowed: exit 0" "0" "$EXIT"
assert_eq "ref downgrade allowed: version 1.0.0" "1.0.0" "$(installed_version "$R")"

# --- 12. Migrate online with the stable default --------------------------------------------------
make_legacy_root() { # make_legacy_root <root>
  mkdir -p "$1/usr/bin" "$1/etc/ntfy-send" "$1/etc/pam.d"
  cp -a ntfy-send.sh "$1/usr/bin/ntfy-send"
  cp -a ssh-login-notify.sh "$1/usr/bin/ssh-login-notify"
  printf '%s\n' 'TOKEN=tk_legacy_token' 'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=legacy-topic' \
    > "$1/etc/ntfy-send/.env"
  chmod 0600 "$1/etc/ntfy-send/.env"
  printf '%s\n' '# foreign line' 'session optional pam_exec.so /usr/bin/ssh-login-notify' \
    > "$1/etc/pam.d/sshd"
}
R="$TMP/root-migrate"; make_legacy_root "$R"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- migrate --yes < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "migrate stable: exit 0" "0" "$EXIT"
assert_eq "migrate stable: version 1.1.0" "1.1.0" "$(installed_version "$R")"
assert_contains "migrate stable: PAM rewritten" "/usr/local/bin/ssh-login-notify" "$(cat "$R/etc/pam.d/sshd")"
assert_contains "migrate stable: .env preserved" "tk_legacy_token" "$(cat "$R/etc/ntfy-send/.env")"
assert_no_file "migrate stable: old file moved" "$R/usr/bin/ntfy-send"

# --- 13. Migrate fail-closed leaves the legacy install untouched -----------------------------------
R="$TMP/root-migrate-fail"; make_legacy_root "$R"
OUT="$(MOCK_API_FAIL=1 NTFY_SEND_ROOT="$R" bash -s -- migrate --yes < bootstrap.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "migrate no release: exit non-zero" "$EXIT"
assert_contains "migrate no release: fail-closed message" "Refusing to fall back to main" "$OUT"
assert_file "migrate no release: old file untouched" "$R/usr/bin/ntfy-send"
assert_contains "migrate no release: PAM untouched" "/usr/bin/ssh-login-notify" "$(cat "$R/etc/pam.d/sshd")"
assert_no_file "migrate no release: no canonical marker" "$R/opt/ntfy-send/.ntfy-send-install"

# --- 14. Clone mode: local tree, no download ------------------------------------
R="$TMP/root-clone"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_ROOT="$R" bash install.sh </dev/null 2>&1)"; EXIT=$?
assert_eq "clone install: exit 0" "0" "$EXIT"
assert_eq "clone install: clone version" "$(tr -d '[:space:]' < VERSION)" "$(installed_version "$R")"
assert_eq "clone install: no download" "" "$(cat "$MOCK_CURL_LOG")"
assert_file "clone install: bootstrap.sh installed" "$R/opt/ntfy-send/bootstrap.sh"
OUT="$(NTFY_SEND_ROOT="$R" bash install.sh --channel dev </dev/null 2>&1)"; EXIT=$?
assert_exit_nonzero "clone install --channel: exit non-zero" "$EXIT"
assert_contains "clone install --channel: bootstrap pointer" "Source selection moved to bootstrap.sh" "$OUT"

# --- 15. Bootstrap argument handling ------------------------------------------------
OUT="$(bash bootstrap.sh --help </dev/null 2>&1)"; EXIT=$?
assert_eq "bootstrap --help: exit 0" "0" "$EXIT"
assert_contains "bootstrap --help: usage" "bash bootstrap.sh install" "$OUT"
OUT="$(bash bootstrap.sh </dev/null 2>&1)"; EXIT=$?
assert_exit_nonzero "bootstrap no mode: exit non-zero" "$EXIT"
assert_contains "bootstrap no mode: message" "Missing mode" "$OUT"
assert_contains "bootstrap no mode: usage shown" "Usage:" "$OUT"
OUT="$(bash bootstrap.sh frobnicate </dev/null 2>&1)"; EXIT=$?
assert_exit_nonzero "bootstrap unknown mode: exit non-zero" "$EXIT"
assert_contains "bootstrap unknown mode: message" "Unknown mode: frobnicate" "$OUT"
assert_contains "bootstrap unknown mode: usage shown" "Usage:" "$OUT"
OUT="$(bash bootstrap.sh install --bogus </dev/null 2>&1)"; EXIT=$?
# --bogus is forwarded; the download would need the mock API, so use
# the fixture release and expect install.sh to reject it.
assert_exit_nonzero "bootstrap forwarded unknown option: exit non-zero" "$EXIT"
assert_contains "bootstrap forwarded unknown option: message" "Unknown argument: --bogus" "$OUT"

# --- 16. Piped scripts without a tree refuse with a bootstrap pointer ----------------
R="$TMP/root-piped-install"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- < install.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "piped install.sh: exit non-zero" "$EXIT"
assert_contains "piped install.sh: local-tree message" "local-tree only" "$OUT"
assert_contains "piped install.sh: bootstrap one-liner" "bootstrap.sh | sudo bash -s -- install" "$OUT"
assert_no_file "piped install.sh: nothing installed" "$R/opt/ntfy-send/.ntfy-send-install"
R="$TMP/root-piped-update"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "piped update setup install: exit 0" "0" "$EXIT"
OUT="$(NTFY_SEND_ROOT="$R" bash -s -- < update.sh 2>&1)"; EXIT=$?
assert_exit_nonzero "piped update.sh: exit non-zero" "$EXIT"
assert_contains "piped update.sh: bootstrap one-liner" "bootstrap.sh | sudo bash -s -- update" "$OUT"
OUT="$(NTFY_SEND_ROOT="$R" bash "$R/opt/ntfy-send/update.sh" </dev/null 2>&1)"; EXIT=$?
assert_exit_nonzero "installed update.sh alone: exit non-zero" "$EXIT"
assert_contains "installed update.sh alone: bootstrap pointer" "bootstrap.sh" "$OUT"
assert_eq "installed update.sh alone: version unchanged" "1.1.0" "$(installed_version "$R")"

# --- 17. Selection is consumed by bootstrap, not forwarded ------------------------------
R="$TMP/root-norecurse"; : > "$MOCK_CURL_LOG"
OUT="$(NTFY_SEND_VERSION=v1.0.0 NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "no recursion: exit 0" "0" "$EXIT"
assert_eq "no recursion: pinned version installed" "1.0.0" "$(installed_version "$R")"
API_CALLS="$(grep -c 'api.github.com' "$MOCK_CURL_LOG" || true)"
assert_eq "no recursion: exactly one API call" "1" "$API_CALLS"
assert_not_contains "no recursion: no selection-ignored note" "is ignored" "$OUT"

# --- 18. Repository slug from local clone origin ------------------------------
# Fake git: rev-parse succeeds and origin is $FAKE_GIT_ORIGIN when set;
# without it, rev-parse fails (no clone).
mkdir -p "$TMP/fakebin"
cat > "$TMP/fakebin/git" <<'FAKEGIT'
#!/bin/bash
if [[ -z "${FAKE_GIT_ORIGIN:-}" ]]; then exit 1; fi
case "$*" in
  "rev-parse --is-inside-work-tree") echo true ;;
  "remote get-url origin") printf '%s\n' "$FAKE_GIT_ORIGIN" ;;
  *) exit 1 ;;
esac
FAKEGIT
chmod +x "$TMP/fakebin/git"

slug_case() { # slug_case <name> <origin> <expected-slug> [channel-args...]
  local name="$1" origin="$2" expected="$3"; shift 3
  local root="$TMP/root-slug-$name"
  : > "$MOCK_CURL_LOG"
  OUT="$(FAKE_GIT_ORIGIN="$origin" PATH="$TMP/fakebin:$PATH" \
    NTFY_SEND_ROOT="$root" bash -s -- install "$@" < bootstrap.sh 2>&1)"; EXIT=$?
  assert_eq "slug $name: exit 0" "0" "$EXIT"
  assert_contains "slug $name: derived slug in download URL" \
    "$expected" "$(cat "$MOCK_CURL_LOG")"
}
slug_case https "https://github.com/forkowner/ntfy-send.git" \
  "api.github.com/repos/forkowner/ntfy-send/releases/latest"
assert_contains "slug https: derivation info line" \
  "derived from local clone origin" "$OUT"
slug_case scp "git@github.com:scpowner/ntfy-send.git" \
  "github.com/scpowner/ntfy-send/archive/main.tar.gz" --channel dev
slug_case alias "git@myalias:aliasowner/ntfy-send" \
  "api.github.com/repos/aliasowner/ntfy-send/releases/latest"
slug_case sshurl "ssh://git@github.com/sshowner/ntfy-send.git" \
  "api.github.com/repos/sshowner/ntfy-send/releases/latest"

# Env override wins over the clone origin.
R="$TMP/root-slug-env"; : > "$MOCK_CURL_LOG"
OUT="$(FAKE_GIT_ORIGIN="https://github.com/forkowner/ntfy-send.git" \
  PATH="$TMP/fakebin:$PATH" NTFY_SEND_REPO="envowner/ntfy-send" \
  NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "slug env override: exit 0" "0" "$EXIT"
assert_contains "slug env override: env slug used" \
  "api.github.com/repos/envowner/ntfy-send/releases/latest" "$(cat "$MOCK_CURL_LOG")"
assert_not_contains "slug env override: origin slug not used" \
  "forkowner" "$(cat "$MOCK_CURL_LOG")"

# No clone: documented default, no derivation line.
R="$TMP/root-slug-noclone"; : > "$MOCK_CURL_LOG"
OUT="$(PATH="$TMP/fakebin:$PATH" NTFY_SEND_ROOT="$R" \
  bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "slug no clone: exit 0" "0" "$EXIT"
assert_contains "slug no clone: default slug used" \
  "api.github.com/repos/maralexofficial/ntfy-send/releases/latest" "$(cat "$MOCK_CURL_LOG")"
assert_not_contains "slug no clone: no derivation line" \
  "derived from local clone origin" "$OUT"

# Unparseable origin: default with info line, no abort.
R="$TMP/root-slug-broken"; : > "$MOCK_CURL_LOG"
OUT="$(FAKE_GIT_ORIGIN="not-a-remote-url" PATH="$TMP/fakebin:$PATH" \
  NTFY_SEND_ROOT="$R" bash -s -- install < bootstrap.sh 2>&1)"; EXIT=$?
assert_eq "slug broken origin: exit 0" "0" "$EXIT"
assert_contains "slug broken origin: default slug used" \
  "api.github.com/repos/maralexofficial/ntfy-send/releases/latest" "$(cat "$MOCK_CURL_LOG")"
assert_contains "slug broken origin: fallback info line" \
  "Could not derive a repository slug" "$OUT"


# --- Summary --------------------------------------------------------------------------------------------
echo
echo "Tests: $PASS passed, $FAIL failed."
if [[ "$FAIL" -gt 0 ]]; then
  echo "Failed: ${FAILED_TESTS[*]}" >&2
  exit 1
fi
exit 0
