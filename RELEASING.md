# Publishing Redline releases

Redline uses Sparkle to check a signed appcast hosted as an asset on the latest
GitHub release. The appcast and update archive signatures are verified before
installation. The first Sparkle-enabled version must be installed manually from its
DMG; later releases can be installed automatically from **Settings → Updates**.
The version selector can download any listed release DMG for a manual reinstall or
rollback. Sparkle 2 intentionally does not support automated downgrades.

## One-time setup

1. Keep the Sparkle EdDSA private key in the macOS Keychain or another secure
   maintainer-only store. Never commit or publish it.
2. Set the matching public key as `SUPublicEDKey` in the app's built Info.plist.
3. Keep the appcast feed URL in `SUFeedURL` pointed at
   `https://github.com/nicobar97/redline-api-client/releases/latest/download/appcast.xml`.

## Each release

1. Set `MARKETING_VERSION` to the release version and increment
   `CURRENT_PROJECT_VERSION` in both app build configurations. Sparkle uses the
   build number to determine whether an update is newer.
2. Build the Release app, package it in `Redline-<version>.dmg`, and verify that the
   DMG contains `Redline.app` with the expected version and bundle identifier
   `dev.redline.app`.
3. Use Sparkle's `generate_appcast` tool with the EdDSA key to sign the update
   archive and generate `appcast.xml`. Set the download URL to the DMG attached to
   the GitHub release. Keep the feed signed; do not hand-edit it after signing.
4. Create a GitHub release with tag `v<version>` and attach both
   `Redline-<version>.dmg` and `appcast.xml`. The feed must be available as the
   `appcast.xml` asset on the latest stable release.
5. From a prior Sparkle-enabled build, check for updates and confirm that the app
   downloads, installs, and relaunches at the new version.

Sparkle's signing tools and options vary by release. Refer to the bundled
`generate_appcast --help` and the [Sparkle publishing guide](https://sparkle-project.org/documentation/publishing/)
when generating a feed. Keep a secure backup of the private key so future updates
remain verifiable.

## Releasing from GitHub Actions

`.github/workflows/release.yml` runs `scripts/release.sh` on a macOS runner, so a
release needs no Mac of yours.

One-time setup: run `scripts/setup-release-ci.sh` on the Mac that holds the Sparkle
key and the signing certificate. It sets the repository secrets `SPARKLE_ED_KEY`,
`MAC_CERT_P12`, `MAC_CERT_PASSWORD` and `KEYCHAIN_PASSWORD`. Re-run it when the
certificate is renewed (Apple Development certificates last a year).

Each release: **Actions ▸ Release ▸ Run workflow**, or

```sh
gh workflow run release.yml -f version=0.3.2 -f title="Redline 0.3.2" \
  -f description="$(cat notes/0.3.2.md)"
```

- `version` must be newer than the last release. `title` defaults to
  `Redline <version>`. `description` is the release description (Markdown); in the
  web form write `\n` for a new line; empty means the commits since the last release.
- `dry_run` builds, signs and verifies everything but commits, tags and publishes
  nothing. Use it to check the setup, e.g. after a certificate renewal.
- The release is published at the end, with its assets, not first: the app's feed is
  the `appcast.xml` of the *latest* release, so a release without it would break
  updates until the assets arrived.
- The workflow commits "Prepare Redline <version> release" to `main` and tags it,
  so `main` must accept pushes from `GITHUB_TOKEN`.
