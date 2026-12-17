# Releasing

Releases are tag-driven. Pushing a tag `v*` triggers the
[Release workflow](../.github/workflows/release.yml), which runs the
checks and tests and then calls `bash scripts/build-release.sh` to
build the artifacts before publishing the GitHub Release.

`scripts/build-release.sh` is the single release build: the workflow
and a manual release use exactly the same script, so both paths
produce identical artifacts. The script verifies that the tag,
`VERSION` and the `CHANGELOG.md` section for the version agree,
builds the tarball from an explicit runtime allowlist (files in the
tarball root, `lib/` and `docs/` as subdirectories, normalized
modes, sorted entries, fixed owner/mtime —
reproducible bytes), emits `bootstrap.sh` as its own asset,
writes `SHA256SUMS` covering both and extracts `RELEASE-NOTES.md`
from the changelog.

## Release checklist

1. Update `CHANGELOG.md`: move the `[Unreleased]` section to a new
   `[<version>]` section with the release date, and leave a fresh
   empty `[Unreleased]` section at the top.
2. Set `VERSION` to the new version (without a `v` prefix, e.g. `1.1.1`).
3. Run the checks locally and make sure they are green:
   ```bash
   bash -n ntfy-send.sh lib/*.sh ssh-login-notify.sh bootstrap.sh install.sh migrate.sh update.sh uninstall.sh scripts/build-release.sh tests/run.sh tests/install.sh tests/migrate.sh tests/channel.sh tests/build-release.sh tests/lib/harness.sh tests/run/*.sh tests/channel/*.sh
   shellcheck ntfy-send.sh lib/*.sh ssh-login-notify.sh bootstrap.sh install.sh migrate.sh update.sh uninstall.sh scripts/build-release.sh tests/run.sh tests/install.sh tests/migrate.sh tests/channel.sh tests/build-release.sh tests/lib/harness.sh tests/run/*.sh tests/channel/*.sh
   bash tests/run.sh
   bash tests/install.sh
   bash tests/migrate.sh
   bash tests/channel.sh
   bash tests/build-release.sh
   python3 scripts/guard.py .
   bash scripts/build-release.sh --check-only --tag v<version>
   ```
4. Commit and push the version bump to `main`.
5. Create the tag and push it:
   ```bash
   git tag v1.1.1
   git push origin v1.1.1
   ```
   The tag must match `VERSION` exactly (`v` + `VERSION`); the
   build script refuses a mismatch.
6. Watch the Release workflow run on GitHub. It publishes the release
   with these artifacts:
   - `ntfy-send-<version>.tar.gz` — scripts (incl. `bootstrap.sh`
     and the `lib/*.sh` libraries `ntfy-send.sh` sources, mode
     `0644`), README, LICENSE, CHANGELOG, VERSION, `.env.example`,
     `docs/`, `guard.json` and `scripts/guard.py`, files in the
     tarball root with normalized modes (entrypoints `0755`)
   - `bootstrap.sh` — the online entry point asset
     (`releases/latest/download/bootstrap.sh`), mode `0755`
   - `install.sh`, `update.sh`, `migrate.sh` — installer assets,
     mode `0755` (always published next to the tarball)
   - `SHA256SUMS` — SHA-256 checksums of the tarball and all
     script assets
   The release notes come from the `CHANGELOG.md` section for the
   version, extracted by the build script.
7. Verify the release page shows the tag, the artifacts and the
   release notes.

## Manual release (same build)

When the workflow cannot run, build the artifacts locally with the
same script and upload them by hand:

```bash
bash scripts/build-release.sh --tag v<version> --output-dir dist
```

Then create the GitHub Release for the tag in the web UI, paste
`dist/RELEASE-NOTES.md` as the release notes and upload
`dist/ntfy-send-<version>.tar.gz`, `dist/bootstrap.sh`,
`dist/install.sh`, `dist/update.sh`, `dist/migrate.sh` and
`dist/SHA256SUMS` as assets. All of them are required: `bootstrap.sh`
refuses a release without the tarball and `SHA256SUMS`
(fail-closed), and the one-liner needs the `bootstrap.sh` asset.

## Notes

- Never move a tag. If a release is wrong, fix it in a new version.
- Never publish a release while the checks or tests are failing.
- The workflow files themselves (`.github/workflows/*.yml`) cannot be
  pushed with the Muse GitHub App snapshot push — upload a new or
  changed workflow file manually via the GitHub web UI, like `ci.yml`.
- The `v1.0.0` release was created manually (before the release
  workflow existed); `v1.1.0` and `v1.1.1` were also published
  manually with locally built artifacts while GitHub Actions was
  unavailable. From the next tag onwards the workflow and the manual
  path share `scripts/build-release.sh`.
- Production installs and updates go through `bootstrap.sh`,
  default to the latest stable release and verify the tarball
  against `SHA256SUMS`; a release without the tarball and
  `SHA256SUMS` assets is refused (fail-closed).
  The `v1.0.0` tarball predates `migrate.sh` and the channel logic;
  `v1.1.0` and later ship them in the verified payload.
