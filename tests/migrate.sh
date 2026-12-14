#!/bin/bash
#
# tests/migrate.sh - test migrate.sh against an old-install fixture.
#
# Hermetic: every case builds a fake legacy installation (old
# /usr/bin files, .env, /etc/pam.d/sshd) under a mktemp root and runs
# migrate.sh with NTFY_SEND_ROOT pointing there. The real /opt,
# /usr/bin, /usr/local/bin and /etc are never touched, no network is
# used (the source is this checkout) and the token is fake.
# Run from the repository root: bash tests/migrate.sh
#
# Exit code 0 means all tests passed.

set -u
cd "$(dirname "$0")/.." || exit 1
SOURCE_DIR="$PWD"
CURRENT_VERSION="$(tr -d '[:space:]' < VERSION)"

PASS=0
FAIL=0
FAILED_TESTS=()

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok() { PASS=$((PASS + 1)); echo "PASS: $1"; }
not_ok() { FAIL=$((FAIL + 1)); FAILED_TESTS+=("$1"); echo "FAIL: $1" >&2; }
assert_eq() {
  if [[ "$2" == "$3" ]]; then ok "$1"; else not_ok "$1 (expected: [$2], got: [$3])"; fi
}
assert_contains() {
  if [[ "$3" == *"$2"* ]]; then ok "$1"; else not_ok "$1 (missing: [$2] in [$3])"; fi
}
assert_file() {
  if [[ -f "$2" ]]; then ok "$1"; else not_ok "$1 (missing file: $2)"; fi
}
assert_no_file() {
  if [[ ! -e "$2" && ! -L "$2" ]]; then ok "$1"; else not_ok "$1 (unexpected file: $2)"; fi
}
assert_exec() {
  if [[ -x "$2" ]]; then ok "$1"; else not_ok "$1 (not executable: $2)"; fi
}
assert_mode() {
  local actual=""
  actual="$(stat -c %a "$3" 2>/dev/null || echo MISSING)"
  if [[ "$actual" == "$2" ]]; then ok "$1"; else not_ok "$1 (expected mode $2, got $actual for $3)"; fi
}
assert_same_file() {
  if cmp -s "$2" "$3"; then ok "$1"; else not_ok "$1 (files differ: $2 vs $3)"; fi
}

# Build a legacy installation under $1 (a temp root):
#   usr/bin/ntfy-send, usr/bin/ssh-login-notify (old markers),
#   etc/ntfy-send/.env (fake token, mode 0644 on purpose),
#   etc/pam.d/sshd (unrelated lines + the legacy PAM line).
# $2 = pam mode: old (default), absent, noline.
make_old_install() {
  local root="$1" pam_mode="${2:-old}"
  mkdir -p "$root/usr/bin" "$root/etc/ntfy-send" "$root/etc/pam.d"
  cat > "$root/usr/bin/ntfy-send" <<'EOF'
#!/bin/bash
# legacy ntfy-send (pre-1.0.0 manual install)
ENV_FILE="/etc/ntfy-send/.env"
source "$ENV_FILE"
printf '%s' "$1" | curl -H "Authorization: Bearer $TOKEN" --data-binary @- "$SERVER/$DEFAULT_TOPIC"
EOF
  cat > "$root/usr/bin/ssh-login-notify" <<'EOF'
#!/bin/bash
# legacy ssh-login-notify
case "$PAM_TYPE" in
  open_session) /usr/bin/ntfy-send "$PAM_USER logged in via ssh" ;;
esac
EOF
  chmod 0755 "$root/usr/bin/ntfy-send" "$root/usr/bin/ssh-login-notify"
  printf '%s\n' '# my config, keep exactly' 'TOKEN=tk_fake_migrate_token' \
    'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=legacy-topic' > "$root/etc/ntfy-send/.env"
  chmod 0644 "$root/etc/ntfy-send/.env"
  case "$pam_mode" in
    old)
      cat > "$root/etc/pam.d/sshd" <<'EOF'
# PAM configuration for sshd
auth required pam_unix.so
session optional pam_exec.so /usr/bin/ssh-login-notify
session required pam_unix.so
EOF
      chmod 0644 "$root/etc/pam.d/sshd"
      ;;
    noline)
      cat > "$root/etc/pam.d/sshd" <<'EOF'
# PAM configuration for sshd
auth required pam_unix.so
session required pam_unix.so
EOF
      chmod 0644 "$root/etc/pam.d/sshd"
      ;;
    absent) rm -f "$root/etc/pam.d/sshd" ;;
  esac
}

# run_migrate <root> [args...] — stdin from /dev/null.
run_migrate() {
  local root="$1"; shift
  OUT="$(NTFY_SEND_ROOT="$root" NTFY_SEND_TEST_INSTALL=true \
    NTFY_SEND_SOURCE_DIR="$SOURCE_DIR" \
    NTFY_SEND_MIGRATE_TIMESTAMP="${NTFY_SEND_MIGRATE_TIMESTAMP:-20261212-120000}" \
    bash migrate.sh "$@" </dev/null 2>&1)"
  EXIT=$?
}
backup_dir() { printf '%s' "$1/opt/ntfy-send/backup/migrate-20261212-120000"; }

# --- 0. --help names the entry paths -------------------------------------
OUT="$(bash migrate.sh --help </dev/null 2>&1)"; EXIT=$?
assert_eq "help: exit 0" "0" "$EXIT"
assert_contains "help: already migrated path" "Already migrated" "$OUT"
assert_contains "help: no legacy install path" "No legacy install" "$OUT"
assert_contains "help: dry-run flag" "--dry-run" "$OUT"

# --- 1. Dry run changes nothing -------------------------------------------
ROOT="$TMP/dry/root"; make_old_install "$ROOT"
cp "$ROOT/etc/ntfy-send/.env" "$TMP/dry-env.expected"
cp "$ROOT/etc/pam.d/sshd" "$TMP/dry-sshd.expected"
run_migrate "$ROOT" --dry-run
assert_eq "dry-run: exit 0" "0" "$EXIT"
assert_contains "dry-run: preview old ntfy-send" "$ROOT/usr/bin/ntfy-send" "$OUT"
assert_contains "dry-run: preview PAM old line" "- session optional pam_exec.so /usr/bin/ssh-login-notify" "$OUT"
assert_contains "dry-run: preview PAM new line" "+ session optional pam_exec.so /usr/local/bin/ssh-login-notify" "$OUT"
assert_contains "dry-run: preview backup location" "$(backup_dir "$ROOT")" "$OUT"
assert_contains "dry-run: says nothing changed" "nothing was changed" "$OUT"
assert_file "dry-run: old ntfy-send untouched" "$ROOT/usr/bin/ntfy-send"
assert_file "dry-run: old ssh-login-notify untouched" "$ROOT/usr/bin/ssh-login-notify"
assert_no_file "dry-run: no canonical install created" "$ROOT/opt/ntfy-send"
assert_same_file "dry-run: .env untouched" "$TMP/dry-env.expected" "$ROOT/etc/ntfy-send/.env"
assert_mode "dry-run: .env mode untouched" "644" "$ROOT/etc/ntfy-send/.env"
assert_same_file "dry-run: sshd untouched" "$TMP/dry-sshd.expected" "$ROOT/etc/pam.d/sshd"

# --- 2. Piped stdin without --yes fails clearly, changes nothing ----------
# setsid detaches the controlling terminal, so /dev/tty is unavailable
# exactly like a piped run without a terminal.
ROOT="$TMP/piped/root"; make_old_install "$ROOT"
OUT="$(printf '' | setsid --wait env NTFY_SEND_ROOT="$ROOT" NTFY_SEND_TEST_INSTALL=true \
  NTFY_SEND_SOURCE_DIR="$SOURCE_DIR" NTFY_SEND_MIGRATE_TIMESTAMP=20261212-120000 \
  bash migrate.sh 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "piped without --yes: exit non-zero"; else not_ok "piped without --yes: exit non-zero (got 0)"; fi
assert_contains "piped without --yes: tells to re-run with --yes" "--yes" "$OUT"
assert_file "piped without --yes: old ntfy-send untouched" "$ROOT/usr/bin/ntfy-send"
assert_no_file "piped without --yes: no canonical install created" "$ROOT/opt/ntfy-send"

# --- 3. Successful migration with --yes -----------------------------------
ROOT="$TMP/ok/root"; make_old_install "$ROOT"
cp "$ROOT/etc/ntfy-send/.env" "$TMP/ok-env.expected"
BACKUP="$(backup_dir "$ROOT")"
run_migrate "$ROOT" --yes
assert_eq "migrate: exit 0" "0" "$EXIT"
assert_contains "migrate: success message" "Migration complete" "$OUT"
# Acceptance from the migrated installed tree, via the symlink.
assert_eq "migrate: --version via installed symlink" "ntfy-send $CURRENT_VERSION" \
  "$("$ROOT/usr/local/bin/ntfy-send" --version 2>/dev/null)"
OUT2="$(NTFY_ENV_FILE="$ROOT/etc/ntfy-send/.env" "$ROOT/usr/local/bin/ntfy-send" --dry-run "test" 2>&1)"
EXIT2=$?
assert_eq "migrate: --dry-run via installed symlink exit 0" "0" "$EXIT2"
assert_contains "migrate: --dry-run uses preserved topic" "legacy-topic" "$OUT2"
assert_exec "migrate: ssh-login-notify executable via symlink" "$ROOT/usr/local/bin/ssh-login-notify"
assert_file "migrate: migrate.sh installed" "$ROOT/opt/ntfy-send/migrate.sh"
assert_exec "migrate: installed migrate.sh executable" "$ROOT/opt/ntfy-send/migrate.sh"
# .env preserved byte-for-byte, mode tightened to 0600.
assert_same_file "migrate: .env preserved byte-for-byte" "$TMP/ok-env.expected" "$ROOT/etc/ntfy-send/.env"
assert_mode "migrate: .env mode 0600" "600" "$ROOT/etc/ntfy-send/.env"
# Backup holds old files, .env and sshd.
assert_file "migrate: backup has old ntfy-send" "$BACKUP/ntfy-send"
assert_file "migrate: backup has old ssh-login-notify" "$BACKUP/ssh-login-notify"
assert_same_file "migrate: backup .env matches original" "$TMP/ok-env.expected" "$BACKUP/.env"
assert_mode "migrate: backup .env mode 0600" "600" "$BACKUP/.env"
assert_contains "migrate: backup sshd has legacy line" \
  "session optional pam_exec.so /usr/bin/ssh-login-notify" "$(cat "$BACKUP/sshd")"
# PAM line rewritten, every other line untouched.
cat > "$TMP/ok-sshd.expected" <<'EOF'
# PAM configuration for sshd
auth required pam_unix.so
session optional pam_exec.so /usr/local/bin/ssh-login-notify
session required pam_unix.so
EOF
assert_same_file "migrate: sshd rewritten, other lines untouched" \
  "$TMP/ok-sshd.expected" "$ROOT/etc/pam.d/sshd"
assert_mode "migrate: sshd mode preserved" "644" "$ROOT/etc/pam.d/sshd"
# Old files moved into the backup, not deleted.
assert_no_file "migrate: old ntfy-send gone from usr/bin" "$ROOT/usr/bin/ntfy-send"
assert_no_file "migrate: old ssh-login-notify gone from usr/bin" "$ROOT/usr/bin/ssh-login-notify"
assert_contains "migrate: moved ntfy-send kept in backup" "legacy ntfy-send" \
  "$(cat "$BACKUP/moved-from-usr-bin/ntfy-send")"
assert_contains "migrate: moved ssh-login-notify kept in backup" "legacy ssh-login-notify" \
  "$(cat "$BACKUP/moved-from-usr-bin/ssh-login-notify")"

# --- 4. Already migrated is a no-op ---------------------------------------
run_migrate "$ROOT" --yes
assert_eq "already migrated: exit 0" "0" "$EXIT"
assert_contains "already migrated: message" "already migrated" "$OUT"
assert_eq "already migrated: still one migrate backup" "1" \
  "$(find "$ROOT/opt/ntfy-send/backup" -mindepth 1 -maxdepth 1 -name 'migrate-*' | wc -l)"

# --- 5. No legacy installation errors and points at install.sh ------------
ROOT="$TMP/none/root"; mkdir -p "$ROOT"
run_migrate "$ROOT" --yes
if [[ "$EXIT" -ne 0 ]]; then ok "no legacy install: exit non-zero"; else not_ok "no legacy install: exit non-zero (got 0)"; fi
assert_contains "no legacy install: points at install.sh" "install.sh" "$OUT"
assert_no_file "no legacy install: nothing created" "$ROOT/opt/ntfy-send"

# --- 6. PAM file absent: reported, not created ----------------------------
ROOT="$TMP/nopam/root"; make_old_install "$ROOT" absent
run_migrate "$ROOT" --yes
assert_eq "pam absent: exit 0" "0" "$EXIT"
assert_contains "pam absent: exact line reported" \
  "session optional pam_exec.so /usr/local/bin/ssh-login-notify" "$OUT"
assert_no_file "pam absent: PAM file not created" "$ROOT/etc/pam.d/sshd"
assert_no_file "pam absent: old files still moved" "$ROOT/usr/bin/ntfy-send"

# --- 7. PAM line absent: reported, file untouched -------------------------
ROOT="$TMP/noline/root"; make_old_install "$ROOT" noline
cp "$ROOT/etc/pam.d/sshd" "$TMP/noline-sshd.expected"
run_migrate "$ROOT" --yes
assert_eq "pam noline: exit 0" "0" "$EXIT"
assert_contains "pam noline: exact line reported" \
  "session optional pam_exec.so /usr/local/bin/ssh-login-notify" "$OUT"
assert_same_file "pam noline: sshd untouched" "$TMP/noline-sshd.expected" "$ROOT/etc/pam.d/sshd"

# --- 8. Verification failure leaves old files and PAM in place ------------
ROOT="$TMP/badenv/root"; make_old_install "$ROOT"
printf '%s\n' 'TOKEN=tk_fake_migrate_token' 'SERVER=not-a-url' 'DEFAULT_TOPIC=legacy-topic' \
  > "$ROOT/etc/ntfy-send/.env"
chmod 0600 "$ROOT/etc/ntfy-send/.env"
cp "$ROOT/etc/pam.d/sshd" "$TMP/badenv-sshd.expected"
run_migrate "$ROOT" --yes
if [[ "$EXIT" -ne 0 ]]; then ok "bad env: exit non-zero"; else not_ok "bad env: exit non-zero (got 0)"; fi
assert_contains "bad env: backup location reported" "$(backup_dir "$ROOT")" "$OUT"
assert_file "bad env: old ntfy-send left in place" "$ROOT/usr/bin/ntfy-send"
assert_file "bad env: old ssh-login-notify left in place" "$ROOT/usr/bin/ssh-login-notify"
assert_same_file "bad env: sshd untouched" "$TMP/badenv-sshd.expected" "$ROOT/etc/pam.d/sshd"
assert_file "bad env: backup exists" "$(backup_dir "$ROOT")/sshd"
# Fixing the .env and re-running completes the migration.
printf '%s\n' 'TOKEN=tk_fake_migrate_token' 'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=legacy-topic' \
  > "$ROOT/etc/ntfy-send/.env"
chmod 0600 "$ROOT/etc/ntfy-send/.env"
NTFY_SEND_MIGRATE_TIMESTAMP=20261212-120500 run_migrate "$ROOT" --yes
# run_migrate pins its own timestamp; the fixed-timestamp backup from
# the failed run must not block the retry, so accept either outcome
# path: success here proves the partial canonical install is completed.
assert_eq "bad env retry: exit 0" "0" "$EXIT"
assert_no_file "bad env retry: old files moved" "$ROOT/usr/bin/ntfy-send"
assert_contains "bad env retry: PAM rewritten" \
  "session optional pam_exec.so /usr/local/bin/ssh-login-notify" "$(cat "$ROOT/etc/pam.d/sshd")"

# --- 9. Foreign /usr/bin file is left in place ----------------------------
ROOT="$TMP/foreign/root"; make_old_install "$ROOT"
printf '%s\n' '#!/bin/sh' 'echo unrelated tool' > "$ROOT/usr/bin/ntfy-send"
chmod 0755 "$ROOT/usr/bin/ntfy-send"
run_migrate "$ROOT" --yes
assert_eq "foreign file: exit 0" "0" "$EXIT"
assert_contains "foreign file: warning" "not recognised" "$OUT"
assert_file "foreign file: left in place" "$ROOT/usr/bin/ntfy-send"
assert_no_file "foreign file: recognised ssh file still moved" "$ROOT/usr/bin/ssh-login-notify"

# --- 10. Symlinked old file is left in place ------------------------------
ROOT="$TMP/symlink/root"; make_old_install "$ROOT"
rm "$ROOT/usr/bin/ssh-login-notify"
ln -s /bin/true "$ROOT/usr/bin/ssh-login-notify"
run_migrate "$ROOT" --yes
assert_eq "symlink old file: exit 0" "0" "$EXIT"
assert_contains "symlink old file: warning" "not recognised" "$OUT"
if [[ -L "$ROOT/usr/bin/ssh-login-notify" ]]; then ok "symlink old file: left in place"; else not_ok "symlink old file: left in place"; fi
assert_no_file "symlink old file: recognised ntfy-send still moved" "$ROOT/usr/bin/ntfy-send"

# --- 11. Piped form (curl | sudo bash) ------------------------------------
# The script itself arrives on stdin; --dry-run needs no source, and
# the real run uses the source override instead of a download.
ROOT="$TMP/pipedscript/root"; make_old_install "$ROOT"
OUT="$(NTFY_SEND_ROOT="$ROOT" NTFY_SEND_TEST_INSTALL=true \
  NTFY_SEND_SOURCE_DIR="$SOURCE_DIR" NTFY_SEND_MIGRATE_TIMESTAMP=20261212-120000 \
  bash -s -- --dry-run < migrate.sh 2>&1)"
EXIT=$?
assert_eq "piped script dry-run: exit 0" "0" "$EXIT"
assert_contains "piped script dry-run: preview" "Migration preview" "$OUT"
assert_no_file "piped script dry-run: nothing created" "$ROOT/opt/ntfy-send"
OUT="$(NTFY_SEND_ROOT="$ROOT" NTFY_SEND_TEST_INSTALL=true \
  NTFY_SEND_SOURCE_DIR="$SOURCE_DIR" NTFY_SEND_MIGRATE_TIMESTAMP=20261212-120000 \
  bash -s -- --yes < migrate.sh 2>&1)"
EXIT=$?
assert_eq "piped script migrate: exit 0" "0" "$EXIT"
assert_eq "piped script migrate: --version via installed symlink" "ntfy-send $CURRENT_VERSION" \
  "$("$ROOT/usr/local/bin/ntfy-send" --version 2>/dev/null)"
assert_no_file "piped script migrate: old files moved" "$ROOT/usr/bin/ntfy-send"

echo
echo "Tests: $PASS passed, $FAIL failed."
if [[ "$FAIL" -gt 0 ]]; then
  echo "Failed: ${FAILED_TESTS[*]}" >&2
  exit 1
fi
exit 0
