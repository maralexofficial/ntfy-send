# Sourced by tests/channel.sh (in order, shared harness state);
# not a standalone suite. Sections: 11-13, update and migrate online.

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
