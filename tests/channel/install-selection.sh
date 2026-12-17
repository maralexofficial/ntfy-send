# Sourced by tests/channel.sh (in order, shared harness state);
# not a standalone suite. Sections: 1-10, install channel selection.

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
