# Releasing

Releases are tag-driven. Pushing a tag `v*` triggers the
[Release workflow](../.github/workflows/release.yml), which checks that
the tag matches `VERSION`, runs the checks and tests, builds the
artifacts and publishes the GitHub Release.

## Release checklist

1. Update `CHANGELOG.md`: move the `[Unreleased]` section to a new
   `[<version>]` section with the release date, and leave a fresh
   empty `[Unreleased]` section at the top.
2. Set `VERSION` to the new version (without a `v` prefix, e.g. `1.0.0`).
3. Run the checks locally and make sure they are green:
   ```bash
   bash -n ntfy-send.sh ssh-login-notify.sh install.sh migrate.sh update.sh uninstall.sh tests/run.sh tests/install.sh tests/migrate.sh
   shellcheck ntfy-send.sh ssh-login-notify.sh install.sh migrate.sh update.sh uninstall.sh tests/run.sh tests/install.sh tests/migrate.sh
   bash tests/run.sh
   bash tests/install.sh
   bash tests/migrate.sh
   ```
4. Commit and push the version bump to `main`.
5. Create the tag and push it:
   ```bash
   git tag v1.0.0
   git push origin v1.0.0
   ```
   The tag must match `VERSION` exactly (`v` + `VERSION`); the
   workflow refuses a mismatch.
6. Watch the Release workflow run on GitHub. It publishes the release
   with these artifacts:
   - `ntfy-send-<version>.tar.gz` — scripts, installer/updater,
     README, LICENSE, CHANGELOG, VERSION, `.env.example` and `docs/`
     (executable bits preserved in the tarball)
   - `SHA256SUMS` — SHA-256 checksum of the tarball
7. Verify the release page shows the tag, the artifacts and the
   generated release notes.

## Notes

- Never move a tag. If a release is wrong, fix it in a new version.
- Never publish a release while the checks or tests are failing.
- The workflow files themselves (`.github/workflows/*.yml`) cannot be
  pushed with the Muse GitHub App snapshot push — upload a new or
  changed workflow file manually via the GitHub web UI, like `ci.yml`.
- The `v1.0.0` release was created manually (before this workflow
  existed); the workflow applies from the next tag onwards.
