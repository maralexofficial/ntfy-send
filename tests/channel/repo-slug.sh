# Sourced by tests/channel.sh (in order, shared harness state);
# not a standalone suite. Sections: 18, repository slug from clone origin.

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
