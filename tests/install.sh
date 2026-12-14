#!/bin/bash
#
# tests/install.sh - test install.sh, update.sh and uninstall.sh.
#
# Everything runs against temporary paths (NTFY_SEND_ROOT under a
# mktemp directory), never against the real /opt, /usr/local/bin or
# /etc. No network is used: the installer runs from the git clone in
# this repository, and updates run from copied source trees.
# Run from the repository root: bash tests/install.sh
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

ROOT="$TMP/root"
export NTFY_SEND_ROOT="$ROOT"
export NTFY_SEND_TEST_INSTALL=true

INSTALL_DIR="$ROOT/opt/ntfy-send"
BIN_DIR="$ROOT/usr/local/bin"
CONFIG_DIR="$ROOT/etc/ntfy-send"
CONFIG_FILE="$CONFIG_DIR/.env"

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

assert_file() {
  # assert_file <name> <path>
  if [[ -f "$2" ]]; then ok "$1"; else not_ok "$1 (missing file: $2)"; fi
}

assert_no_file() {
  if [[ ! -e "$2" ]]; then ok "$1"; else not_ok "$1 (unexpected file: $2)"; fi
}

assert_exec() {
  if [[ -x "$2" ]]; then ok "$1"; else not_ok "$1 (not executable: $2)"; fi
}

assert_mode() {
  # assert_mode <name> <expected-octal> <path>
  local actual=""
  actual="$(stat -c %a "$3" 2>/dev/null || echo MISSING)"
  if [[ "$actual" == "$2" ]]; then ok "$1"; else
    not_ok "$1 (expected mode $2, got $actual for $3)"
  fi
}

# --- 1. update.sh without an install refuses ----------------------------
OUT="$(bash update.sh </dev/null 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "update without install: exit non-zero"; else not_ok "update without install: exit non-zero (got 0)"; fi
assert_contains "update without install: error message" "not installed" "$OUT"

# --- 2. install.sh from the clone ---------------------------------------
OUT="$(bash install.sh </dev/null 2>&1)"
EXIT=$?
assert_eq "install: exit 0" "0" "$EXIT"
assert_file "install: ntfy-send.sh installed" "$INSTALL_DIR/ntfy-send.sh"
assert_file "install: ssh-login-notify.sh installed" "$INSTALL_DIR/ssh-login-notify.sh"
assert_file "install: VERSION installed" "$INSTALL_DIR/VERSION"
assert_file "install: marker installed" "$INSTALL_DIR/.ntfy-send-install"
assert_eq "install: marker content" "ntfy-send:system:v1" "$(head -n 1 "$INSTALL_DIR/.ntfy-send-install")"
assert_eq "install: VERSION content" "$CURRENT_VERSION" "$(tr -d '[:space:]' < "$INSTALL_DIR/VERSION")"
assert_exec "install: ntfy-send.sh executable" "$INSTALL_DIR/ntfy-send.sh"
assert_exec "install: ssh-login-notify.sh executable" "$INSTALL_DIR/ssh-login-notify.sh"
assert_mode "install: marker mode 0600" "600" "$INSTALL_DIR/.ntfy-send-install"
assert_file "install: .env created" "$CONFIG_FILE"
assert_mode "install: .env mode 0600" "600" "$CONFIG_FILE"
assert_contains "install: .env from example" "SERVER=https://ntfy.example.net" "$(cat "$CONFIG_FILE")"
if [[ -L "$BIN_DIR/ntfy-send" ]]; then ok "install: ntfy-send symlink"; else not_ok "install: ntfy-send symlink"; fi
if [[ -L "$BIN_DIR/ssh-login-notify" ]]; then ok "install: ssh-login-notify symlink"; else not_ok "install: ssh-login-notify symlink"; fi
assert_eq "install: symlink target" "$INSTALL_DIR/ntfy-send.sh" "$(readlink "$BIN_DIR/ntfy-send")"
# --version through the symlink must report the real version, not "dev".
assert_eq "install: --version via symlink" "ntfy-send $CURRENT_VERSION" "$("$BIN_DIR/ntfy-send" --version 2>/dev/null)"
OUT="$(NTFY_ENV_FILE="$CONFIG_FILE" "$BIN_DIR/ntfy-send" --dry-run "test" 2>&1)"
EXIT=$?
assert_eq "install: --dry-run via symlink exit 0" "0" "$EXIT"

# --- 3. install.sh again refuses (points at update.sh) ------------------
OUT="$(bash install.sh </dev/null 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "reinstall refused: exit non-zero"; else not_ok "reinstall refused: exit non-zero (got 0)"; fi
assert_contains "reinstall refused: points at update.sh" "update.sh" "$OUT"

# --- 3b. Reinstall with a custom .env keeps the .env --------------------
printf '%s\n' 'TOKEN=tk_kept_token' 'SERVER=http://127.0.0.1:9' 'DEFAULT_TOPIC=kept-topic' > "$CONFIG_FILE"
chmod 0600 "$CONFIG_FILE"
OUT="$(NTFY_SEND_ALLOW_REINSTALL=true bash install.sh </dev/null 2>&1)"
EXIT=$?
assert_eq "reinstall allowed: exit 0" "0" "$EXIT"
assert_contains "reinstall allowed: .env kept" "tk_kept_token" "$(cat "$CONFIG_FILE")"

# --- 4. update.sh with the same version is a no-op ----------------------
# Source override points at this checkout (current VERSION), so no
# download is attempted.
OUT="$(NTFY_SEND_SOURCE_DIR="$PWD" bash "$INSTALL_DIR/update.sh" </dev/null 2>&1)"
EXIT=$?
assert_eq "update no-op: exit 0" "0" "$EXIT"
assert_contains "update no-op: message" "already up to date" "$OUT"
assert_no_file "update no-op: no backup created" "$INSTALL_DIR/backup"

# --- 5. update.sh to a newer version: backup, .env preserved, version bumped -----
NEW_SOURCE="$TMP/new-source"
cp -a . "$NEW_SOURCE"
rm -rf "$NEW_SOURCE/.git"
printf '%s\n' '99.0.0' > "$NEW_SOURCE/VERSION"
OUT="$(NTFY_SEND_SOURCE_DIR="$NEW_SOURCE" bash "$INSTALL_DIR/update.sh" </dev/null 2>&1)"
EXIT=$?
assert_eq "update newer: exit 0" "0" "$EXIT"
assert_contains "update newer: shows old -> new" "$CURRENT_VERSION -> 99.0.0" "$OUT"
assert_eq "update newer: VERSION bumped" "99.0.0" "$(tr -d '[:space:]' < "$INSTALL_DIR/VERSION")"
assert_eq "update newer: --version via symlink" "ntfy-send 99.0.0" "$("$BIN_DIR/ntfy-send" --version 2>/dev/null)"
assert_contains "update newer: .env preserved" "tk_kept_token" "$(cat "$CONFIG_FILE")"
BACKUP_DIR="$(find "$INSTALL_DIR/backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1)"
if [[ -n "$BACKUP_DIR" ]]; then ok "update newer: backup dir created"; else not_ok "update newer: backup dir created"; fi
assert_file "update newer: backup has old ntfy-send.sh" "$BACKUP_DIR/ntfy-send.sh"
assert_contains "update newer: backup has old .env" "tk_kept_token" "$(cat "$BACKUP_DIR/.env" 2>/dev/null || true)"

# --- 6. Downgrade guard ---------------------------------------------------
OLD_SOURCE="$TMP/old-source"
cp -a . "$OLD_SOURCE"
rm -rf "$OLD_SOURCE/.git"
printf '%s\n' '1.0.0' > "$OLD_SOURCE/VERSION"
OUT="$(NTFY_SEND_SOURCE_DIR="$OLD_SOURCE" bash "$INSTALL_DIR/update.sh" </dev/null 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "downgrade refused: exit non-zero"; else not_ok "downgrade refused: exit non-zero (got 0)"; fi
assert_contains "downgrade refused: message" "downgrade" "$OUT"
assert_eq "downgrade refused: version unchanged" "99.0.0" "$(tr -d '[:space:]' < "$INSTALL_DIR/VERSION")"

OUT="$(NTFY_SEND_SOURCE_DIR="$OLD_SOURCE" bash "$INSTALL_DIR/update.sh" --allow-downgrade </dev/null 2>&1)"
EXIT=$?
assert_eq "downgrade allowed: exit 0" "0" "$EXIT"
assert_eq "downgrade allowed: version back to 1.0.0" "1.0.0" "$(tr -d '[:space:]' < "$INSTALL_DIR/VERSION")"
assert_contains "downgrade allowed: .env still preserved" "tk_kept_token" "$(cat "$CONFIG_FILE")"

# --- 7. uninstall.sh keeps .env and backups ------------------------------
OUT="$(bash "$INSTALL_DIR/uninstall.sh" </dev/null 2>&1)"
EXIT=$?
assert_eq "uninstall: exit 0" "0" "$EXIT"
assert_no_file "uninstall: ntfy-send.sh removed" "$INSTALL_DIR/ntfy-send.sh"
assert_no_file "uninstall: symlink removed" "$BIN_DIR/ntfy-send"
assert_no_file "uninstall: ssh symlink removed" "$BIN_DIR/ssh-login-notify"
assert_file "uninstall: .env kept" "$CONFIG_FILE"
assert_contains "uninstall: .env content kept" "tk_kept_token" "$(cat "$CONFIG_FILE")"
if [[ -d "$INSTALL_DIR/backup" ]]; then ok "uninstall: backups kept"; else not_ok "uninstall: backups kept"; fi

# --- 8. Reinstall, then --purge --yes removes everything -----------------
OUT="$(bash install.sh </dev/null 2>&1)"
EXIT=$?
assert_eq "reinstall after uninstall: exit 0" "0" "$EXIT"
OUT="$(bash "$INSTALL_DIR/uninstall.sh" --purge --yes </dev/null 2>&1)"
EXIT=$?
assert_eq "uninstall --purge: exit 0" "0" "$EXIT"
assert_no_file "uninstall --purge: install dir removed" "$INSTALL_DIR"
assert_no_file "uninstall --purge: config dir removed" "$CONFIG_DIR"

# --- 9. Uninstall when nothing is installed is a no-op -------------------
OUT="$(bash install.sh </dev/null 2>&1 >/dev/null; bash "$INSTALL_DIR/uninstall.sh" --purge --yes </dev/null 2>&1; bash uninstall.sh </dev/null 2>&1)"
EXIT=$?
assert_eq "uninstall nothing installed: exit 0" "0" "$EXIT"
assert_contains "uninstall nothing installed: message" "not installed" "$OUT"

# --- 10. --purge without --yes and without a terminal refuses ------------
bash install.sh >/dev/null 2>&1
OUT="$(bash "$INSTALL_DIR/uninstall.sh" --purge </dev/null 2>&1)"
EXIT=$?
if [[ "$EXIT" -ne 0 ]]; then ok "purge without --yes: exit non-zero"; else not_ok "purge without --yes: exit non-zero (got 0)"; fi
assert_file "purge without --yes: nothing removed" "$INSTALL_DIR/ntfy-send.sh"
# Clean up (purge for real so the temp dir is empty for the trap).
bash "$INSTALL_DIR/uninstall.sh" --purge --yes >/dev/null 2>&1 || true

# --- Summary ----------------------------------------------------------------
echo
echo "Tests: $PASS passed, $FAIL failed."
if [[ "$FAIL" -gt 0 ]]; then
  echo "Failed: ${FAILED_TESTS[*]}" >&2
  exit 1
fi
exit 0
