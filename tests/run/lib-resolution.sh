# Sourced by tests/run.sh (in order, shared harness state);
# not a standalone suite. Section: lib/ resolution of ntfy-send.sh
# (symlink, PATH, relative call, extracted copy, missing library).

LIB_TREE="$TMP/lib-tree"
mkdir -p "$LIB_TREE/bin" "$LIB_TREE/app/lib"
cp ntfy-send.sh VERSION "$LIB_TREE/app/"
cp lib/help.sh lib/validate.sh lib/config.sh lib/args.sh lib/send.sh \
  "$LIB_TREE/app/lib/"
ln -s "$LIB_TREE/app/ntfy-send.sh" "$LIB_TREE/bin/ntfy-send"

# Installed layout: symlink in bin/, real script + lib/ elsewhere.
OUT="$("$LIB_TREE/bin/ntfy-send" --version 2>&1)"; EXIT=$?
assert_eq "lib symlink: --version exit 0" "0" "$EXIT"
assert_eq "lib symlink: --version value" "ntfy-send $CURRENT_VERSION" "$OUT"
OUT="$("$LIB_TREE/bin/ntfy-send" --dry-run "via symlink" 2>&1)"; EXIT=$?
assert_eq "lib symlink: --dry-run exit 0" "0" "$EXIT"
assert_contains "lib symlink: --dry-run finds libraries" "via symlink" "$OUT"
assert_contains "lib symlink: token redacted" "[REDACTED]" "$OUT"
OUT="$("$LIB_TREE/bin/ntfy-send" --help 2>&1)"; EXIT=$?
assert_eq "lib symlink: --help exit 0" "0" "$EXIT"
assert_contains "lib symlink: --help text" "Usage:" "$OUT"

# PATH lookup (bare name, resolved through the symlink).
OUT="$(PATH="$LIB_TREE/bin:$PATH" ntfy-send --dry-run "via path" 2>&1)"; EXIT=$?
assert_eq "lib PATH: --dry-run exit 0" "0" "$EXIT"
assert_contains "lib PATH: --dry-run finds libraries" "via path" "$OUT"

# Relative call from inside the tree (extracted tarball / clone).
OUT="$(cd "$LIB_TREE/app" && bash ntfy-send.sh --dry-run "relative" 2>&1)"; EXIT=$?
assert_eq "lib relative: bash ntfy-send.sh exit 0" "0" "$EXIT"
assert_contains "lib relative: message in output" "relative" "$OUT"

# Missing library: clear error, non-zero exit, nothing sent.
rm "$LIB_TREE/app/lib/send.sh"
reset_mock
OUT="$("$LIB_TREE/bin/ntfy-send" "must not send" </dev/null 2>&1)"; EXIT=$?
assert_exit_nonzero "missing lib: exit non-zero" "$EXIT"
assert_contains "missing lib: names the file" "lib/send.sh" "$OUT"
assert_contains "missing lib: explains lib belongs to install" \
  "belongs to the installation" "$OUT"
if mock_called; then not_ok "missing lib: curl must not be called"; else ok "missing lib: curl not called"; fi
OUT="$("$LIB_TREE/bin/ntfy-send" --help 2>&1)"; EXIT=$?
assert_exit_nonzero "missing lib: --help exit non-zero" "$EXIT"
# --version needs neither config nor libraries.
OUT="$(NTFY_ENV_FILE="$TMP/no-such.env" "$LIB_TREE/bin/ntfy-send" -v 2>&1)"; EXIT=$?
assert_eq "missing lib: -v still works" "0" "$EXIT"
assert_eq "missing lib: -v value" "ntfy-send $CURRENT_VERSION" "$OUT"
