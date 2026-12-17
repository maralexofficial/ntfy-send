# Sourced by tests/run.sh (in order, shared harness state);
# not a standalone suite. Sections: 10-15, stdin, dry-run, headers, env parsing.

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
