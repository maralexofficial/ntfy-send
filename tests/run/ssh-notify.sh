# Sourced by tests/run.sh (in order, shared harness state);
# not a standalone suite. Sections: 16-17, ssh-login-notify.sh.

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
