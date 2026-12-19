#!/bin/bash

# Scenario: ntfy-send.sh + ssh-login-notify.sh against a mock curl
# in PATH; no network, no real server. Run: bash tests/run.sh

set -u
cd "$(dirname "$0")/.." || exit 1
. tests/lib/harness.sh

MOCK_DIR="$TMP/mock"
mkdir -p "$MOCK_DIR/bin"

cat > "$MOCK_DIR/bin/curl" <<'MOCK_EOF'
#!/bin/bash
printf '%s\n' "$@" > "$MOCK_DIR/args"
cat > "$MOCK_DIR/body"
exit "${MOCK_CURL_EXIT:-0}"
MOCK_EOF
chmod +x "$MOCK_DIR/bin/curl"
export MOCK_DIR
export PATH="$MOCK_DIR/bin:$PATH"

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

# Test sections live in tests/run/<topic>.sh and are sourced
# here in order; PASS/FAIL aggregate in the shared harness.
. tests/run/send-basic.sh
. tests/run/send-stdin-headers.sh
. tests/run/ssh-notify.sh
. tests/run/lib-resolution.sh

harness_summary
