#!/bin/bash

# Scenario: bootstrap release-channel selection with fixture API/
# tarballs via mock curl, piped like online. Run: bash tests/channel.sh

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
