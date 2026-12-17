# Sourced by tests/run.sh (in order, shared harness state);
# not a standalone suite. Sections: 1-9, sending and validation.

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
