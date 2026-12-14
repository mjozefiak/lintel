---
paths:
  - "scripts/*.sh"
  - "scripts/*.swift"
  - "scripts/*.txt"
  - "scripts/dmg/**"
  - "scripts/tests/**"
  - ".github/workflows/ci.yml"
  - ".github/workflows/release.yml"
  - "Resources/Info.plist"
  - "Resources/*.entitlements"
  - "Resources/designated-requirement.txt"
  - "Resources/Assets.xcassets/**"
  - "Resources/DMG/**"
  - "packaging/**"
  - "docs/signing.md"
  - "docs/releasing.md"
  - "CHANGELOG.md"
---

# Build, packaging, release

Read first: `scripts/make-app.sh`, `Resources/Assets.xcassets`, `scripts/make-dmg.sh`, `Resources/Info.plist`, `Resources/Lintel.entitlements`, `Resources/Lintel-adhoc.entitlements`, `scripts/select-entitlements.sh`, `scripts/verify-release-bundle.sh`, `scripts/notarize.sh`, `scripts/requirement.sh` (compare, check, shape), `scripts/release-team-id.txt`, `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `docs/signing.md`, `CHANGELOG.md`, `scripts/changelog-section.sh`, `scripts/version-from-tag.sh`, `scripts/stamp-version.sh`, `scripts/tests/`.

## Version and release workflow

The version comes from the tag: `Resources/Info.plist` holds `0.0.0` / `0` for local builds, and `APP_VERSION` / `APP_BUILD` (set together) make `scripts/make-app.sh` stamp the copied plist before signing; the release workflow derives them from a `vX.Y.Z` or `vX.Y.Z-beta.N` tag and `git rev-list --count HEAD`, fails without a `CHANGELOG.md` section and uses it as the release body. CI and release run on the `xcode-27` runner (Xcode 27, Swift 6.4). `release.yml` has three jobs: `build` (no secrets, ad-hoc app), `sign` (the only job with the Environment `release`; tags and manual `sign: true` runs on `main` only; builds no app code (its only Swift is the 40-line `scripts/ed25519.swift` key-pair check), no third-party action; `make-app.sh --sign-only`, `notarize.sh`, `verify-release-bundle.sh`) and `publish`.

## Signing

Release signs with Developer ID (Team ID `39G44CM6GF`) and notarizes, so the requirement is Team-ID based and TCC grants survive updates; a signature with a Team ID uses `Lintel.entitlements`, an ad-hoc one `Lintel-adhoc.entitlements` (`select-entitlements.sh`). The owner's release runbook (tagging, approving the deployment, verifying the install) is `docs/releasing.md`.

## Memory setting

`Info.plist` sets `LSEnvironment` → `MallocLargeCache=0` so the memory freed after a full scan goes back to the system (memory budget, `docs/perf.md`); keep it.

## Homebrew casks (not wired into the release yet)

`packaging/homebrew/lintel.rb.tmpl` and `lintel@beta.rb.tmpl` are rendered by `scripts/update-cask.sh <version> <sha256> [dir]` (beta cask always, stable cask only for a release without `-beta.N`; idempotent); tested by `scripts/tests/test_cask.zsh`. No workflow calls it and no tap exists yet (spec Phase 5, Steps 5.2 and 5.3).

## Update feed

The update feed (spec Step 4.7): `scripts/make-appcast.sh` (pure, builds the one- or two-item feed, carries the other channel's item byte for byte), `scripts/sparkle-sign.sh` (the only caller of `sign_update`; the key `SPARKLE_ED_PRIVATE_KEY` goes in through stdin only; `check-key` proves the key matches `SUPublicEDKey` before anything is signed), `scripts/fetch-sparkle-tools.sh` + `scripts/sparkle-tools.txt` (the pinned, checksummed `sign_update`), `scripts/previous-release.sh`, `scripts/ed25519.swift`; the secret exists only in the `sign` job.

## DMG window

The DMG window is laid out by the vendored `dmgbuild`/`ds_store`/`mac_alias` in `scripts/dmg/vendor/` (pinned in `VERSIONS.txt`, MIT, never shipped in the app): `scripts/make-dmg.sh` runs them with `/usr/bin/python3 -I -B scripts/dmg/run.py` and `scripts/dmg/settings.py`, with the art from `Resources/DMG/` (no words; regenerate with `scripts/dmg/render-art.swift` and `tiffutil -cathidpicheck`, see `docs/releasing.md`). No pip, venv, network or `actions/cache` in any job; `--plain` is a local fallback the release never uses. `scripts/tests/test_dmg_art.zsh` and `test_make_dmg.zsh` cover it.
