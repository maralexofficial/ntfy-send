#!/bin/bash
#
# tests/channel.sh - test the release-channel source selection of
# bootstrap.sh (install/update/migrate modes) and the local-tree
# behaviour of install.sh/update.sh/migrate.sh.
#
# Hermetic: a mock curl earlier in PATH serves fixture GitHub API
# responses, release tarballs and SHA256SUMS files from a temp
# directory. No network is used and nothing outside the temp roots
# is touched. bootstrap.sh runs piped (bash -s -- <mode> <
# bootstrap.sh) so the online download path is exercised, not the
# clone path.
# Run from the repository root: bash tests/channel.sh
#
# Exit code 0 means all tests passed.

set -u
cd "$(dirname "$0")/.." || exit 1
. tests/lib/harness.sh

unset NTFY_SEND_CHANNEL NTFY_SEND_VERSION NTFY_SEND_REF NTFY_SEND_REPO \
  NTFY_SEND_SOURCE_DIR NTFY_SEND_ROOT NTFY_SEND_PINNED_RELEASE
export NTFY_SEND_TEST_INSTALL=true
export FIXTURES="$TMP/fixtures"
export MOCK_CURL_LOG="$TMP/curl.log"
mkdir -p "$FIXTURES" "$TMP/bin"
: > "$MOCK_CURL_LOG"
# Fixtures/mock and the test sections live in
# tests/channel/<topic>.sh and are sourced here in order;
# PASS/FAIL aggregate in the shared harness.
. tests/channel/fixtures.sh
. tests/channel/install-selection.sh
. tests/channel/update-migrate.sh
. tests/channel/clone-args.sh
. tests/channel/repo-slug.sh

harness_summary
