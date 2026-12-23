# Redline

**A native macOS API client built around your OpenAPI contract.**

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![Platform: macOS 26+, Apple silicon](https://img.shields.io/badge/platform-macOS%2026%2B%20%C2%B7%20Apple%20silicon-lightgrey.svg)](#install)
[![Built with SwiftUI](https://img.shields.io/badge/built%20with-SwiftUI-orange.svg)](https://developer.apple.com/xcode/swiftui/)
[![Latest release](https://img.shields.io/github/v/release/nicobar97/redline-api-client?label=release)](https://github.com/nicobar97/redline-api-client/releases/latest)

![Redline showing a PokéAPI request, its docs and its JSON response](docs/screenshots/request.png)

Redline opens an API's OpenAPI document and turns it into requests you can browse, fill in and send. You can customize anything without touching the provider's document: your changes are kept apart as an [OpenAPI Overlay](https://spec.openapis.org/overlay/latest.html). When the API publishes a new version, Redline syncs it and shows you which of your changes still apply.

The name comes from *redlining* a contract: you mark it up, but the original stays intact.

## Why Redline

- **The contract stays the source of truth.** Imported documents are stored as they came and never rewritten. What you see is always the original plus your Overlay.
- **Requests come from the spec.** Parameters offer the values the API accepts. Bodies are pre-filled from their schema and checked as you type.
- **Updates don't erase your work.** Syncing never discards a customization. If one no longer matches, Redline flags it and suggests a fix.
- **It's a Mac app.** Native SwiftUI, Liquid Glass, standard shortcuts, secrets in the Keychain. No account, no cloud, no telemetry.

## Features

**Import**
- OpenAPI 3.0 and 3.1, in JSON or YAML, from a file, a URL or pasted text.
- Postman collections (v2.0 and v2.1), with their folders, variables and auth.
- cURL commands, pasted straight into the add field.
- Every import becomes its own collection, with the API's tags as folders.

**Build and send requests**
- Parameters with suggestions from the spec (enum values, defaults, examples) and a warning when a value doesn't fit.
- Request bodies pre-filled from the schema, including `oneOf` variants. Fill them from examples, with every field, or with required fields only.
- Authentication per collection, with an override per request.
- Responses with syntax highlighting for JSON, YAML and XML, status, timing and size.

**Organize**
- Collections and folders in the sidebar, with drag and drop.
- Tabs for open requests, plus a collection bar to filter them. Drag either to reorder.
- A home for each collection: overview and health, source, authorization, variables and export.

**Variables and environments**
- `{{variables}}` anywhere in a request, with completion as you type `{{`.
- Values are resolved in this order: per-request values, then the active environment, then the collection's variables.
- Secret values are stored in the macOS Keychain, never in workspace files.

**Stay in sync**
- Sync a collection from its remote URL by hand, or automatically every 5, 15 or 60 minutes.
- A reconciliation report after each sync: customizations that still apply, ones that changed, and ones whose target is gone.
- Diagnostics for unsupported or unapplied Overlay actions.

**Export**
- The original document, the Overlay on its own, or the effective document, as JSON or YAML.

![A collection's home: overview, health and endpoints by folder](docs/screenshots/collection.png)

## Install

1. Download the latest `.dmg` from [GitHub Releases](https://github.com/nicobar97/redline-api-client/releases/latest).
2. Open it and drag **Redline** to **Applications**.
3. Open Redline. Builds are not notarized by Apple, so macOS blocks the first launch: go to **System Settings → Privacy & Security** and click **Open Anyway**.

Redline needs a Mac with **Apple silicon** and **macOS 26 or later**. Earlier macOS versions stay on the last release that supports them (0.3.x). Version 0.1.6 is the last release that runs on Intel Macs.

Updates are signed and installed from **Settings ▸ Updates**. You can also reinstall any earlier release from there.

## Quick start

1. Click **+** in the toolbar (or press ⌘N) and paste an OpenAPI URL, for example `https://petstore3.swagger.io/api/v3/openapi.json`.
2. Pick a request in the sidebar, fill in its parameters, and press ⌘↩ to send it.
3. Change anything you like (a summary, a parameter, a header) and press ⌘S. Your change is saved to the collection's Overlay, and the provider's document stays as it was.

## Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘N | Add or import (file, URL, paste, cURL) |
| ⌘⇧I / ⌘⇧U / ⌘⇧V | Import a file / from a URL / pasted text |
| ⌘⇧N | New request in the selected collection |
| ⌘T | New empty request |
| ⌘↩ | Send |
| ⌘S | Save the request's changes |
| ⌘W | Close the tab |
| ⌘⇧R | Sync the collection's remote source |
| ⌘, | Settings |

## Your data

Everything stays on your Mac. Workspaces live in `~/Library/Application Support/Redline/Workspaces/Default`. That covers source snapshots, Overlays, collections and settings. Secrets go to the Keychain.

Redline only goes online when you send a request, import or sync from a URL, or check for updates. Check the target URL before you send credentials.

To back up or move a workspace, quit Redline and copy its folder. **Settings ▸ Workspace ▸ Reveal in Finder** opens it.

## Build from source

You need macOS 26 or later and Xcode 26 or later.

```sh
git clone https://github.com/nicobar97/redline-api-client.git
cd redline-api-client
open Redline.xcodeproj        # then run the Redline scheme with ⌘R
```

Or from the command line:

```sh
xcodebuild -project Redline.xcodeproj -scheme Redline \
  -configuration Debug -destination 'platform=macOS' build
```

Swift Package Manager fetches the dependencies ([Yams](https://github.com/jpsim/Yams), [Sparkle](https://sparkle-project.org)) on the first build.

### Project layout

| Path | What's there |
| --- | --- |
| [`ContractKit/`](ContractKit/) | The engine, a Swift package with no UI: lossless JSON/YAML model, JSONPath, the Overlay engine, snapshots, sync and reconciliation, request building, export. |
| [`App/`](App/) | The SwiftUI app, a thin layer over ContractKit. |
| [`CLAUDE.md`](CLAUDE.md) | Architecture rules and conventions. Read it before a larger change. |

Run the engine's tests with:

```sh
cd ContractKit && swift test
```

## Contributing

Contributions are welcome: bug reports, ideas, documentation and code.

- **Found a bug or want a feature?** [Open an issue](https://github.com/nicobar97/redline-api-client/issues). Search for an existing one first. For a bug, include your macOS version, the steps to reproduce, and what you expected. Remove tokens, private URLs and customer data from logs and screenshots.
- **Want to send code?** For anything beyond a small fix, open an issue first so we can agree on the approach. Keep pull requests focused, describe the change as a user would see it, and run `swift test` in `ContractKit/` plus an app build before you open one.
- **Maintainers:** see [RELEASING.md](RELEASING.md) for how releases are built and published.

## Security

Please don't report security issues in public issues. Use GitHub's [private vulnerability reporting](https://github.com/nicobar97/redline-api-client/security/advisories/new) instead.

## License

Redline is released under the [Apache License 2.0](LICENSE). Its dependencies keep their own licenses.
