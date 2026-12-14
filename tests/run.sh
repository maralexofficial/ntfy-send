#!/bin/bash
#
# tests/run.sh - test ntfy-send.sh and ssh-login-notify.sh.
#
# No network and no real ntfy server is needed: a mock `curl` placed
# earlier in PATH captures the URL, headers and body instead of
# sending anything. Run from the repository root: bash tests/run.sh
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

MOCK_DIR="$TMP/mock"
mkdir -p "$MOCK_DIR/bin"

# --- Mock curl: capture args + stdin body, exit 0 (or MOCK_CURL_EXIT). ---
cat > "$MOCK_DIR/bin/curl" <<'MOCK_EOF'
#!/bin/bash
printf '%s\n' "$@" > "$MOCK_DIR/args"
cat > "$MOCK_DIR/body"
exit "${MOCK_CURL_EXIT:-0}"
MOCK_EOF
chmod +x "$MOCK_DIR/bin/curl"
export MOCK_DIR
export PATH="$MOCK_DIR/bin:$PATH"

# --- Test env file (fake token, fake server, never a real one). ---
ENV_FILE="$TMP/test.env"
cat > "$ENV_FILE" <<'EOF'
TOKEN=tk_test_token
SERVER=http://127.0.0.1:9
DEFAULT_TOPIC=default-topic
EOF
chmod 0600 "$ENV_FILE"
export NTFY_ENV_FILE="$ENV_FILE"

reset_mock() {
  rm -f "$MOCK_DIR/args" "$MOCK_DIR/body"
}

mock_called() {
  [[ -f "$MOCK_DIR/args" ]]
}

# --- Assertions -------------------------------------------------------------
ok() {
  PASS=$((PASS + 1))
  echo "PASS: $1"
}

not_ok() {
  FAIL=$((FAIL + 1))
  FAILED_TESTS+=("$1")
  echo "FAIL: $1" >&2
}

assert_eq() {
  # assert_eq <name> <expected> <actual>
  if [[ "$2" == "$3" ]]; then ok "$1"; else
    not_ok "$1 (expected: [$2], got: [$3])"
  fi
}

assert_contains() {
  # assert_contains <name> <needle> <haystack>
  if [[ "$3" == *"$2"* ]]; then ok "$1"; else
    not_ok "$1 (missing: [$2] in [$3])"
  fi
}

assert_not_contains() {
  if [[ "$3" != *"$2"* ]]; then ok "$1"; else
    not_ok "$1 (unexpectedly contains: [$2])"
  fi
}

# Run ntfy-send.sh with stdin from $STDIN_DATA (default: empty, /dev/null).
# Sets RUN_EXIT, RUN_OUT, RUN_ERR.
run_send() {
  local stdin_data="${STDIN_DATA:-}"
  reset_mock
  if [[ -n "$stdin_data" ]]; then
    RUN_OUT="$(printf '%s' "$stdin_data" | bash ntfy-send.sh "$@" 2>"$TMP/stderr")"
    RUN_EXIT=$?
  else
    RUN_OUT="$(bash ntfy-send.sh "$@" </dev/null 2>"$TMP/stderr")"
    RUN_EXIT=$?
  fi
  RUN_ERR="$(cat "$TMP/stderr")"
}

# --- 1. Default topic, plain message ---------------------------------------
run_send "hello world"
assert_eq "default topic: exit 0" "0" "$RUN_EXIT"
assert_eq "default topic: url" "http://127.0.0.1:9/default-topic" "$(grep -v '^-H$' "$MOCK_DIR/args" | tail -n 1)"
assert_eq "default topic: body" "hello world" "$(cat "$MOCK_DIR/body")"
assert_not_contains "default topic: no title header" "X-Title" "$(cat "$MOCK_DIR/args")"

# --- 2. Custom topic, title, priority name, tags ---------------------------
run_send alerts "Disk full" "Only 2 GB left" --prio=high --tags=warning,disk
assert_eq "custom topic: exit 0" "0" "$RUN_EXIT"
assert_eq "custom topic: url" "http://127.0.0.1:9/alerts" "$(grep -v '^-H$' "$MOCK_DIR/args" | tail -n 1)"
assert_eq "custom topic: body" "Only 2 GB left" "$(cat "$MOCK_DIR/body")"
assert_contains "custom topic: title header" "X-Title: Disk full" "$(cat "$MOCK_DIR/args")"
assert_contains "custom topic: prio high maps to 4" "X-Priority: 4" "$(cat "$MOCK_DIR/args")"
assert_contains "custom topic: tags header" "X-Tags: warning,disk" "$(cat "$MOCK_DIR/args")"

# --- 3. --topic override + priority name urgent -> 5 ------------------------
run_send "ignored-topic" "msg" --topic=alerts --prio=urgent
assert_eq "--topic override: exit 0" "0" "$RUN_EXIT"
assert_eq "--topic override: url" "http://127.0.0.1:9/alerts" "$(grep -v '^-H$' "$MOCK_DIR/args" | tail -n 1)"
assert_contains "--topic override: prio urgent maps to 5" "X-Priority: 5" "$(cat "$MOCK_DIR/args")"

# --- 4. Invalid priority ----------------------------------------------------
run_send "msg" --prio=9
assert_eq "invalid prio: exit 1" "1" "$RUN_EXIT"
assert_contains "invalid prio: error message" "--prio must be" "$RUN_ERR"
if mock_called; then not_ok "invalid prio: curl must not be called"; else ok "invalid prio: curl not called"; fi

run_send "msg" --prio=bogus
assert_eq "invalid prio name: exit 1" "1" "$RUN_EXIT"
if mock_called; then not_ok "invalid prio name: curl must not be called"; else ok "invalid prio name: curl not called"; fi

# --- 5. Missing env file ----------------------------------------------------
reset_mock
RUN_OUT="$(NTFY_ENV_FILE="$TMP/does-not-exist.env" bash ntfy-send.sh "msg" </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
RUN_ERR="$(cat "$TMP/stderr")"
assert_eq "missing env file: exit 1" "1" "$RUN_EXIT"
assert_contains "missing env file: error message" "Env file not found" "$RUN_ERR"
if mock_called; then not_ok "missing env file: curl must not be called"; else ok "missing env file: curl not called"; fi

# --- 6. Missing TOKEN -------------------------------------------------------
NO_TOKEN_ENV="$TMP/no-token.env"
printf '%s\n' 'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=default-topic' > "$NO_TOKEN_ENV"
chmod 0600 "$NO_TOKEN_ENV"
reset_mock
RUN_OUT="$(NTFY_ENV_FILE="$NO_TOKEN_ENV" bash ntfy-send.sh "msg" </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
RUN_ERR="$(cat "$TMP/stderr")"
assert_eq "missing TOKEN: exit 1" "1" "$RUN_EXIT"
assert_contains "missing TOKEN: error message" "TOKEN is not configured" "$RUN_ERR"

# --- 7. Missing SERVER ------------------------------------------------------
NO_SERVER_ENV="$TMP/no-server.env"
printf '%s\n' 'TOKEN=tk_test_token' 'DEFAULT_TOPIC=default-topic' > "$NO_SERVER_ENV"
chmod 0600 "$NO_SERVER_ENV"
reset_mock
RUN_OUT="$(NTFY_ENV_FILE="$NO_SERVER_ENV" bash ntfy-send.sh "msg" </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
RUN_ERR="$(cat "$TMP/stderr")"
assert_eq "missing SERVER: exit 1" "1" "$RUN_EXIT"
assert_contains "missing SERVER: error message" "SERVER is not configured" "$RUN_ERR"

# --- 8. Header injection: newline in title ---------------------------------
run_send alerts "$(printf 'bad\ntitle')" "msg"
assert_eq "header injection (title): exit 1" "1" "$RUN_EXIT"
assert_contains "header injection (title): error message" "must not contain CR or LF" "$RUN_ERR"
if mock_called; then not_ok "header injection (title): curl must not be called"; else ok "header injection (title): curl not called"; fi

# --- 9. Invalid topic -------------------------------------------------------
run_send "msg" --topic='bad topic!'
assert_eq "invalid topic: exit 1" "1" "$RUN_EXIT"
if mock_called; then not_ok "invalid topic: curl must not be called"; else ok "invalid topic: curl not called"; fi

# --- 10. Message from stdin (piped, topic + title + "-") ------------------
STDIN_DATA="piped message" run_send alerts "Piped title" -
assert_eq "stdin message: exit 0" "0" "$RUN_EXIT"
assert_eq "stdin message: body" "piped message" "$(cat "$MOCK_DIR/body")"
assert_eq "stdin message: url" "http://127.0.0.1:9/alerts" "$(grep -v '^-H$' "$MOCK_DIR/args" | tail -n 1)"
assert_contains "stdin message: title header" "X-Title: Piped title" "$(cat "$MOCK_DIR/args")"

# --- 10b. Message from stdin (piped, no message argument at all) -----------
STDIN_DATA="piped default message" run_send
assert_eq "stdin no-arg: exit 0" "0" "$RUN_EXIT"
assert_eq "stdin no-arg: body" "piped default message" "$(cat "$MOCK_DIR/body")"
assert_eq "stdin no-arg: url" "http://127.0.0.1:9/default-topic" "$(grep -v '^-H$' "$MOCK_DIR/args" | tail -n 1)"

# --- 11. Message from stdin via "-" ----------------------------------------
STDIN_DATA="dash message" run_send alerts -
assert_eq "stdin dash: exit 0" "0" "$RUN_EXIT"
assert_eq "stdin dash: body" "dash message" "$(cat "$MOCK_DIR/body")"

# --- 12. --dry-run sends nothing, redacts the token ------------------------
reset_mock
RUN_OUT="$(bash ntfy-send.sh --dry-run "Test message" </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
RUN_ERR="$(cat "$TMP/stderr")"
assert_eq "--dry-run: exit 0" "0" "$RUN_EXIT"
assert_contains "--dry-run: prints URL" "http://127.0.0.1:9/default-topic" "$RUN_OUT"
assert_contains "--dry-run: redacts token" "[REDACTED]" "$RUN_OUT"
assert_not_contains "--dry-run: no real token in output" "tk_test_token" "$RUN_OUT"
assert_contains "--dry-run: prints body" "Test message" "$RUN_OUT"
if mock_called; then not_ok "--dry-run: curl must not be called"; else ok "--dry-run: curl not called"; fi

# --- 13. --version and --help ----------------------------------------------
RUN_OUT="$(bash ntfy-send.sh --version </dev/null 2>/dev/null)"
RUN_EXIT=$?
assert_eq "--version: exit 0" "0" "$RUN_EXIT"
assert_eq "--version: prints version" "ntfy-send $CURRENT_VERSION" "$RUN_OUT"

RUN_OUT="$(bash ntfy-send.sh --help </dev/null 2>/dev/null)"
RUN_EXIT=$?
assert_eq "--help: exit 0" "0" "$RUN_EXIT"
assert_contains "--help: usage" "Usage:" "$RUN_OUT"
assert_contains "--help: lists dry-run" "--dry-run" "$RUN_OUT"

# --version and --help need no configuration: they must work even when
# the env file does not exist (regression: the installer verification
# runs --version before any real .env is guaranteed).
RUN_OUT="$(NTFY_ENV_FILE="$TMP/does-not-exist.env" bash ntfy-send.sh --version </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
assert_eq "--version without env: exit 0" "0" "$RUN_EXIT"
assert_eq "--version without env: prints version" "ntfy-send $CURRENT_VERSION" "$RUN_OUT"
RUN_OUT="$(NTFY_ENV_FILE="$TMP/does-not-exist.env" bash ntfy-send.sh --help </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
assert_eq "--help without env: exit 0" "0" "$RUN_EXIT"
assert_contains "--help without env: usage" "Usage:" "$RUN_OUT"
RUN_OUT="$(NTFY_ENV_FILE="$TMP/does-not-exist.env" bash ntfy-send.sh -v </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
assert_eq "-v without env: exit 0" "0" "$RUN_EXIT"
assert_eq "-v without env: prints version" "ntfy-send $CURRENT_VERSION" "$RUN_OUT"

# --- 14. New headers: click, delay, markdown, attach, icon, actions -------
run_send alerts "Title" "msg" \
  --click=https://example.com/open \
  --delay=30s --markdown \
  --attach=https://example.com/file.pdf \
  --icon=https://example.com/icon.png \
  --actions="view, Open, https://example.com"
assert_eq "new headers: exit 0" "0" "$RUN_EXIT"
ARGS="$(cat "$MOCK_DIR/args")"
assert_contains "new headers: click" "X-Click: https://example.com/open" "$ARGS"
assert_contains "new headers: delay" "X-Delay: 30s" "$ARGS"
assert_contains "new headers: markdown" "X-Markdown: yes" "$ARGS"
assert_contains "new headers: attach" "X-Attach: https://example.com/file.pdf" "$ARGS"
assert_contains "new headers: icon" "X-Icon: https://example.com/icon.png" "$ARGS"
assert_contains "new headers: actions" "X-Actions: view, Open, https://example.com" "$ARGS"

# --- 15. Env file is parsed as data, never executed ------------------------
EVIL_ENV="$TMP/evil.env"
# The MALICIOUS line below is written literally into the test fixture
# (escaped \$ so it is not expanded here), to prove the env parser
# never executes it.
printf '%s\n' 'TOKEN=tk_test_token' 'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=default-topic' \
  "MALICIOUS=\$(touch \"\$TMP/pwned\")" > "$EVIL_ENV"
chmod 0600 "$EVIL_ENV"
reset_mock
RUN_OUT="$(NTFY_ENV_FILE="$EVIL_ENV" TMP="$TMP" bash ntfy-send.sh "msg" </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
# The literal $(touch ...) above must not have run: no file may exist.
if [[ -e "$TMP/pwned" ]]; then
  not_ok "env as data: command substitution in env file must not execute"
else
  ok "env as data: command substitution in env file not executed"
fi
assert_eq "env as data: exit 0" "0" "$RUN_EXIT"

# Quoted values and export prefix are supported.
QUOTED_ENV="$TMP/quoted.env"
printf '%s\n' 'export TOKEN="tk_test_token"' "SERVER='http://127.0.0.1:9'" 'DEFAULT_TOPIC=default-topic # comment' > "$QUOTED_ENV"
chmod 0600 "$QUOTED_ENV"
reset_mock
RUN_OUT="$(NTFY_ENV_FILE="$QUOTED_ENV" bash ntfy-send.sh "msg" </dev/null 2>"$TMP/stderr")"
RUN_EXIT=$?
assert_eq "env quoted/export: exit 0" "0" "$RUN_EXIT"
assert_eq "env quoted/export: url" "http://127.0.0.1:9/default-topic" "$(grep -v '^-H$' "$MOCK_DIR/args" | tail -n 1)"

# --- 16. ssh-login-notify.sh ------------------------------------------------
# Mock ntfy-send: record its arguments.
NTFY_MOCK="$TMP/mock-ntfy-send"
cat > "$NTFY_MOCK" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >> "$NTFY_MOCK_LOG"
EOF
chmod +x "$NTFY_MOCK"
export NTFY_MOCK_LOG="$TMP/ntfy-send-calls.log"

rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=open_session PAM_USER=alice PAM_RHOST=203.0.113.7 PAM_SERVICE=sshd \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
NOTIFY_EXIT=$?
sleep 1
assert_eq "ssh-login-notify login: exit 0" "0" "$NOTIFY_EXIT"
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh-login-notify login: called ntfy-send" "DEFAULT" "$CALLS"
assert_contains "ssh-login-notify login: title" "ssh | login" "$CALLS"
assert_contains "ssh-login-notify login: user" "alice logged in" "$CALLS"
assert_contains "ssh-login-notify login: remote host" "203.0.113.7" "$CALLS"
assert_contains "ssh-login-notify login: prio 3" "3" "$CALLS"

rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=close_session PAM_USER=alice PAM_RHOST=203.0.113.7 \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh-login-notify logout: title" "ssh | logout" "$CALLS"
assert_contains "ssh-login-notify logout: prio 2" "2" "$CALLS"

rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=weird_type PAM_USER=alice NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
NOTIFY_EXIT=$?
sleep 1
assert_eq "ssh-login-notify unknown PAM_TYPE: exit 0" "0" "$NOTIFY_EXIT"
if [[ -f "$NTFY_MOCK_LOG" ]]; then
  not_ok "ssh-login-notify unknown PAM_TYPE: ntfy-send must not be called"
else
  ok "ssh-login-notify unknown PAM_TYPE: ntfy-send not called"
fi

# --- 17. ssh-login-notify: duration, root, new IP ---------------------------
# Test state lives in temp dirs, never in the real /run or /var/lib.
export NTFY_STATE_DIR="$TMP/state"
export NTFY_KNOWN_IPS_FILE="$TMP/known-ips"

# 17a. Session duration: login, fake the login epoch 2h 3m ago, logout.
rm -rf "$NTFY_STATE_DIR" "$NTFY_KNOWN_IPS_FILE"
rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=open_session PAM_USER=bob PAM_RHOST=203.0.113.9 \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
OLD_EPOCH=$(( $(date +%s) - 7380 ))
for state_file in "$NTFY_STATE_DIR"/*; do
  printf '%s' "$OLD_EPOCH" > "$state_file"
done
rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=close_session PAM_USER=bob PAM_RHOST=203.0.113.9 \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh duration: logout message has duration" "Session lasted 2h 3m" "$CALLS"
assert_contains "ssh duration: logout prio 2" "2" "$CALLS"

# 17b. No state file: logout without a login omits the duration silently.
rm -rf "$NTFY_STATE_DIR"
rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=close_session PAM_USER=bob PAM_RHOST=203.0.113.9 \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_not_contains "ssh duration missing: no duration in message" "Session lasted" "$CALLS"

# 17c. Root login: priority 5, root tag, ROOT flag. Local host, so no
# new-IP warning interferes.
rm -rf "$NTFY_STATE_DIR" "$NTFY_KNOWN_IPS_FILE"
rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=open_session PAM_USER=root \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh root: prio 5" "5" "$CALLS"
assert_contains "ssh root: root tag" "root" "$CALLS"
assert_contains "ssh root: ROOT flag in title" "ROOT" "$CALLS"

# 17d. New IP: first login from an unknown host warns (prio 4, new-ip
# tag), records the host; the second login is normal (prio 3).
rm -rf "$NTFY_STATE_DIR" "$NTFY_KNOWN_IPS_FILE"
rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=open_session PAM_USER=alice PAM_RHOST=198.51.100.42 \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh new-ip: first login prio 4" "4" "$CALLS"
assert_contains "ssh new-ip: new-ip tag" "new-ip" "$CALLS"
assert_contains "ssh new-ip: warning in message" "First login from this host" "$CALLS"
assert_contains "ssh new-ip: host recorded" "198.51.100.42" "$(cat "$NTFY_KNOWN_IPS_FILE" 2>/dev/null || true)"

rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=open_session PAM_USER=alice PAM_RHOST=198.51.100.42 \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh new-ip: known host prio 3" "3" "$CALLS"
assert_not_contains "ssh new-ip: known host has no new-ip tag" "new-ip" "$CALLS"

# 17e. New-IP warning disabled: no warning, host is not recorded.
rm -rf "$NTFY_STATE_DIR" "$NTFY_KNOWN_IPS_FILE"
rm -f "$NTFY_MOCK_LOG"
PAM_TYPE=open_session PAM_USER=alice PAM_RHOST=198.51.100.99 \
  NTFY_NEW_IP_WARNING=false \
  NTFY_SEND_BIN="$NTFY_MOCK" bash ssh-login-notify.sh
sleep 1
CALLS="$(cat "$NTFY_MOCK_LOG" 2>/dev/null || true)"
assert_contains "ssh new-ip disabled: normal prio 3" "3" "$CALLS"
assert_not_contains "ssh new-ip disabled: no new-ip tag" "new-ip" "$CALLS"
if [[ -f "$NTFY_KNOWN_IPS_FILE" ]]; then
  assert_not_contains "ssh new-ip disabled: host not recorded" "198.51.100.99" "$(cat "$NTFY_KNOWN_IPS_FILE")"
else
  ok "ssh new-ip disabled: host not recorded"
fi

# --- Summary ----------------------------------------------------------------
echo
echo "Tests: $PASS passed, $FAIL failed."
if [[ "$FAIL" -gt 0 ]]; then
  echo "Failed: ${FAILED_TESTS[*]}" >&2
  exit 1
fi
exit 0
