---
paths:
  - "macos/scripts/release.sh"
---

## Release (`scripts/release.sh`)

- **Releases are local; there is no `release.yml`.** Run `scripts/release.sh <version> --publish` on the
  owner's Mac. The script builds Release, creates the tag and GitHub release, and uploads the DMG.
  It creates the release as a draft and publishes it after the upload, because publishing runs
  `homebrew-tap.yml`, which writes the DMG's `version` and `sha256` into `NaikSoftware/homebrew-tap`'s
  `Casks/elis.rb` through the `HOMEBREW_TAP_DEPLOY_KEY` secret, a write deploy key on the tap only.
  Prereleases skip it; `gh workflow run homebrew-tap.yml -f tag=vX.Y.Z` retries one.
  The cask strips quarantine in `preflight_steps` on the staged copy, as the upstream agterm cask does.
  Homebrew 7 refuses an untrusted tap, so the install docs include `brew trust`.
- Publishing also runs `play.yml`. When `mobile/pubspec.yaml`'s `X.Y.Z` equals the tag, it builds the AAB at the
  tag (libvtshim with zig 0.17.1 and NDK 28.2 on the runner), signed with the upload key, and
  `fastlane deploy` in `mobile/android` uploads it with the listing, graphics and `changelogs/<build>.txt`
  to production; any other tag is skipped. Its secrets live in the `google-play` environment:
  `ANDROID_UPLOAD_KEYSTORE_BASE64`, `ANDROID_UPLOAD_STORE_PASSWORD`, `ANDROID_UPLOAD_KEY_ALIAS`,
  `ANDROID_UPLOAD_KEY_PASSWORD` and `PLAY_SERVICE_ACCOUNT_JSON`.
  `gh workflow run play.yml -f tag=vX.Y.Z` retries, with `-f track=internal -f status=draft` for a test upload;
  the run keeps the AAB as an artifact.
- With a `Developer ID Application` identity in the keychain and an `elis-notary` notary profile, the
  script signs, notarizes and staples the app and DMG. The DMG container must be codesigned before
  notarization or `spctl` rejects `hdiutil`'s unsigned image.
- Without that identity the build is ad-hoc and not notarized. `--publish` then needs
  `ELIS_ALLOW_UNSIGNED=1`, and the release notes tell users to clear the quarantine flag.
  The README and `site/` say the build is not notarized; change them together if that changes.
- Without `--publish`, the full build/sign dry-run stops before upload.
- Each release also ships elis-server: `release.sh` needs Docker running, runs `scripts/setup-zmx-linux.sh`, and
  packages `elis-server-VERSION-linux-{aarch64,x86_64}.tar.gz` with `scripts/server-package.sh` before the Xcode
  build. Their sha256 lines go into the app as `Contents/Resources/elis-server.sha256` before the re-seal (an
  ad-hoc re-seal on the unsigned path), and `--publish` uploads the DMG, both tarballs and, with `MOBILE_APK=<path>`, `elis-mobile.apk` in one `gh release upload --clobber`.
  `elisctl server install` trusts only that bundled file, so a tarball rebuilt after the app was sealed no
  longer installs.
- Developer ID signing is inside-out: `elisctl`, zmx and `elis-session-host` are signed first with no
  entitlements, then the app is sealed with its TCC entitlements. The script rejects any helper carrying them.
- Before writing or committing a release section, put the exact `CHANGELOG.md` text in a temp file and
  pass it through the `draft-approval` skill's `draft-review.sh`; address annotations and get explicit
  chat approval. `release.sh:70-85` publishes that text as the GitHub release body.
- **Commit and push the changelog and website version to `master` before `release.sh --publish`.**
  `gh release create "$TAG"` has no `--target` (`release.sh:166`), so it tags `origin/master`, not local
  `HEAD`. The script pushes nothing; the owner must push the main repo.
- Manually set `site/index.html`'s `SoftwareApplication.softwareVersion` in that same pre-release push;
  `release.sh` does not edit it. GitHub Pages deploys `site/` on push, and the DMG links already use
  GitHub's latest release.
- Bump `version` in `.claude-plugin/marketplace.json` and both `plugins/elis/{.claude,.codex}-plugin/plugin.json`
  in that same commit.
  Otherwise `release.sh` bumps them itself and exits before building, asking for a commit and a re-run.
