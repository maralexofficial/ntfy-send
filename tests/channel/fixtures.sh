# Sourced by tests/channel.sh (in order, shared harness state);
# not a standalone suite. Sections: fixtures and mock curl.

# --- Fixtures ---------------------------------------------------------------
# Payload trees: this checkout with a fixture VERSION.
make_payload() { # make_payload <version> <dir>
  mkdir -p "$2"
  cp -a ntfy-send.sh lib ssh-login-notify.sh bootstrap.sh install.sh \
    update.sh uninstall.sh migrate.sh .env.example README.md LICENSE \
    CHANGELOG.md "$2/"
  printf '%s\n' "$1" > "$2/VERSION"
}
# Release tarball: files at the archive root (release workflow layout).
make_release() { # make_release <version>
  local src="$TMP/payload-$1"
  make_payload "$1" "$src"
  (cd "$src" && tar -czf "$FIXTURES/ntfy-send-$1.tar.gz" .)
  cp -a bootstrap.sh "$FIXTURES/bootstrap-fixture.sh"
  (cd "$FIXTURES" && sha256sum "ntfy-send-$1.tar.gz" > "SHA256SUMS-v$1" \
    && printf '%s  bootstrap.sh\n' \
      "$(sha256sum bootstrap-fixture.sh | awk '{print $1}')" \
      >> "SHA256SUMS-v$1")
}
make_release_json() { # make_release_json <version> <file> [noassets]
  local ver="$1" file="$2" assets="${3:-assets}"
  {
    printf '{\n  "tag_name": "v%s",\n  "name": "v%s",\n  "assets": [' "$ver" "$ver"
    if [[ "$assets" == "assets" ]]; then
      printf '\n    {\n      "name": "ntfy-send-%s.tar.gz",\n' "$ver"
      printf '      "browser_download_url": "https://github.com/maralexofficial/ntfy-send/releases/download/v%s/ntfy-send-%s.tar.gz"\n    },\n' "$ver" "$ver"
      printf '    {\n      "name": "bootstrap.sh",\n'
      printf '      "browser_download_url": "https://github.com/maralexofficial/ntfy-send/releases/download/v%s/bootstrap.sh"\n    },\n' "$ver"
      printf '    {\n      "name": "SHA256SUMS",\n'
      printf '      "browser_download_url": "https://github.com/maralexofficial/ntfy-send/releases/download/v%s/SHA256SUMS"\n    }\n  ' "$ver"
    fi
    printf ']\n}\n'
  } > "$file"
}
make_release 1.1.0
make_release 1.0.0
make_release_json 1.1.0 "$FIXTURES/release-latest.json"
make_release_json 1.1.0 "$FIXTURES/release-v1.1.0.json"
make_release_json 1.0.0 "$FIXTURES/release-v1.0.0.json"
make_release_json 1.1.0 "$FIXTURES/release-noassets.json" noassets
# Dev / ref archives: GitHub archive layout with a prefix directory.
make_archive() { # make_archive <version> <prefix> <file>
  local src="$TMP/archive-$2"
  make_payload "$1" "$src/$2"
  (cd "$src" && tar -czf "$3" "$2")
}
make_archive 1.2.0 ntfy-send-main "$FIXTURES/dev.tar.gz"
make_archive 1.0.0 ntfy-send-legacyref "$FIXTURES/ref.tar.gz"

# --- Mock curl ----------------------------------------------------------------
cat > "$TMP/bin/curl" <<'MOCK'
#!/bin/bash
out="" url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H) shift 2 ;;
    --*) shift ;;
    *) url="$1"; shift ;;
  esac
done
printf '%s\n' "$url" >> "$MOCK_CURL_LOG"
case "$url" in
  *api.github.com/repos/*/releases/latest)
    [[ "${MOCK_API_FAIL:-}" == "1" ]] && exit 22
    cp "${MOCK_LATEST_JSON:-$FIXTURES/release-latest.json}" "$out" ;;
  *api.github.com/repos/*/releases/tags/*)
    tag="${url##*/}"
    [[ -f "$FIXTURES/release-$tag.json" ]] || exit 22
    cp "$FIXTURES/release-$tag.json" "$out" ;;
  *releases/download/*/ntfy-send-*.tar.gz)
    cp "$FIXTURES/${url##*/}" "$out" ;;
  *releases/download/*/SHA256SUMS)
    rest="${url%/SHA256SUMS}"; tag="${rest##*/}"
    if [[ "${MOCK_SUMS_CORRUPT:-}" == "1" ]]; then
      printf '%064d  ntfy-send-%s.tar.gz\n' 0 "${tag#v}" > "$out"
    else
      cp "$FIXTURES/SHA256SUMS-$tag" "$out"
    fi ;;
  *archive/main.tar.gz)
    cp "$FIXTURES/dev.tar.gz" "$out" ;;
  *archive/*.tar.gz)
    cp "$FIXTURES/ref.tar.gz" "$out" ;;
  *)
    echo "mock curl: unexpected URL: $url" >&2; exit 22 ;;
esac
MOCK
chmod +x "$TMP/bin/curl"
export PATH="$TMP/bin:$PATH"

installed_version() { tr -d '[:space:]' < "$1/opt/ntfy-send/VERSION" 2>/dev/null || echo MISSING; }
