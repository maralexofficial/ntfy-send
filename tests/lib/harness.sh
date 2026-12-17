# tests/lib/harness.sh - shared test harness for all suites.
#
# Sourced (never executed directly) by tests/run.sh, tests/install.sh,
# tests/migrate.sh, tests/channel.sh and tests/build-release.sh after
# they cd to the repository root, so all paths here are repo-relative.
# Provides the PASS/FAIL counters, a temp directory removed on EXIT,
# CURRENT_VERSION, the assert helpers and harness_summary. Suite
# specific setup and helpers stay in the suite entry points.

CURRENT_VERSION="$(tr -d '[:space:]' < VERSION)"

PASS=0
FAIL=0
FAILED_TESTS=()

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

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
  # assert_not_contains <name> <needle> <haystack>
  if [[ "$3" != *"$2"* ]]; then ok "$1"; else
    not_ok "$1 (unexpectedly contains: [$2] in [$3])"
  fi
}

assert_file() {
  # assert_file <name> <path>
  if [[ -f "$2" ]]; then ok "$1"; else not_ok "$1 (missing file: $2)"; fi
}

assert_no_file() {
  # assert_no_file <name> <path> - neither a file nor a dangling symlink
  if [[ ! -e "$2" && ! -L "$2" ]]; then ok "$1"; else
    not_ok "$1 (unexpected file: $2)"
  fi
}

assert_exec() {
  # assert_exec <name> <path>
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

assert_same_file() {
  # assert_same_file <name> <path-a> <path-b>
  if cmp -s "$2" "$3"; then ok "$1"; else
    not_ok "$1 (files differ: $2 vs $3)"
  fi
}

assert_exit_nonzero() {
  # assert_exit_nonzero <name> <exit-code>
  if [[ "$2" -ne 0 ]]; then ok "$1"; else not_ok "$1 (exit was 0)"; fi
}

# Print the summary and exit 0 (all passed) or 1 (failures listed).
harness_summary() {
  echo
  echo "Tests: $PASS passed, $FAIL failed."
  if [[ "$FAIL" -gt 0 ]]; then
    echo "Failed: ${FAILED_TESTS[*]}" >&2
    exit 1
  fi
  exit 0
}
