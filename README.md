# Redline

**A native OpenAPI client for macOS that keeps your API contract intact.**

Redline imports OpenAPI 3.0 and 3.1 documents and lets you explore, edit, and send
requests without rewriting the provider's source document. Your changes are stored
as a separate [OpenAPI Overlay 1.2.0](https://spec.openapis.org/overlay/latest.html),
so you can sync an updated contract and review what changed.

Redline is early software. Version **0.0.4** supports HTTP and private-network API
endpoints, with controls in Settings → Workspace. Version 0.0.3 added unified OpenAPI,
cURL, and URL imports, request tabs, and folder destinations; 0.0.2 introduced in-app
updates. Expect rough edges and back up important workspace data before using Redline
in production workflows.

## Download

Get the latest macOS build from [GitHub Releases](https://github.com/nicobar97/redline-api-client/releases).
Download `Redline-<version>.dmg`, open it, and drag Redline to Applications. Redline
requires **macOS 15 or later**. The current release is signed with an Apple
Development certificate but is not notarized, so macOS may require you to
Control-click the app and choose **Open** the first time.

## What it does

- Import an OpenAPI document from a JSON or YAML file, pasted text, or a remote URL.
- Browse operations by collection, edit requests, and send them to your API.
- Use environments and `{{variables}}`; store secret values in the macOS Keychain.
- Keep request edits in an Overlay rather than changing the imported source.
- Sync remote documents and review whether Overlay actions still apply after changes.
- Export the original document, the Overlay, or the effective document as JSON or YAML.
- Inspect diagnostics for unsupported or orphaned Overlay actions.
- Check for signed app updates in **Settings → Updates**; choose older releases from
  the version list when you need to reinstall or roll back manually.

The contract engine is the Swift package in [`ContractKit/`](ContractKit/). It keeps
the imported source snapshot immutable and derives the effective document by
applying the Overlay. See [OpenAPI Overlays](https://spec.openapis.org/overlay/latest.html)
for the customization format.

## Build from source

Requirements: macOS 15 or later, Xcode 26 or later, and Swift 6 (included with Xcode).

```sh
git clone https://github.com/nicobar97/redline-api-client.git
cd redline-api-client

# Build the app
xcodebuild -project Redline.xcodeproj -scheme Redline \
  -configuration Debug -destination 'platform=macOS' build

# Or open the project in Xcode and run the Redline scheme with ⌘R
open Redline.xcodeproj

# Run the ContractKit test suite
cd ContractKit && swift test
```

Swift Package Manager fetches the package dependency on the first build.

## Release

Run the one-command release script from a clean `main` checkout:

```sh
scripts/release.sh 0.0.5
# Or provide edited Markdown release notes:
scripts/release.sh 0.0.5 notes/0.0.5.md
```

It builds the app and DMG, signs the Sparkle appcast, pushes the version tag, and
publishes the GitHub release. Sign in with `gh auth login` first. macOS may pause the
script for one-time Keychain approval while Sparkle signs the feed and release notes.

## Your data

Workspace files are stored locally under
`~/Library/Application Support/Redline/Workspaces/Default`. This includes imported
source snapshots, Overlays, collections, and non-secret settings. Secret environment
and collection variables are stored in the macOS Keychain. Redline sends requests
when you choose **Send** and fetches remote OpenAPI documents when you import or sync
them. Review the target URL and request contents before sending credentials or data.

To back up or move a workspace, quit Redline and copy its workspace folder. Use
**Settings → Workspace → Reveal in Finder** to open that location.

## Report issues and contribute

- [Report a bug or request a feature](https://github.com/nicobar97/redline-api-client/issues).
- Before opening a duplicate issue, search existing issues and include your Redline
  version, macOS version, steps to reproduce, and relevant diagnostics. Remove API
  keys, tokens, private URLs, and customer data from logs and screenshots.
- Pull requests are welcome. For substantial changes, open an issue first so the
  design can be discussed. Keep changes focused, describe user-visible behavior,
  and run `cd ContractKit && swift test` plus an Xcode app build when practical.

Please do not report security vulnerabilities in public issues. Use GitHub's
[private vulnerability reporting](https://github.com/nicobar97/redline-api-client/security/advisories/new)
for this repository if available.

## License

Redline is licensed under the [Apache License 2.0](LICENSE). Third-party
dependencies retain their own licenses; see their respective project and package
metadata.
