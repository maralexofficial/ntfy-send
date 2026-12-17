# Sourced by tests/channel.sh (in order, shared harness state);
# not a standalone suite. Sections: 14-17, clone mode and arguments.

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
