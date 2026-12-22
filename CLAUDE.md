# CLAUDE.md — Redline

**Redline** is an **OpenAPI-first API client** for macOS (SwiftUI). The provider's
OpenAPI document is the immutable source of truth; user customizations live in an
**OpenAPI Overlay 1.2.0** document owned by the collection; the effective API definition
is always *derived* (source snapshot + Overlay), never stored as canonical state.

The name is the thesis: you *redline* the provider's contract — mark it up, annotate it,
customize it — without ever rewriting the authoritative original. OpenAPI is not an
import format here; it is the living contract the whole app is built around.

The full product/architecture brief is in the conversation history that started this
project; the load-bearing constraints are restated here.

## Repository layout

- `ContractKit/` — local Swift package containing the entire engine (no UI):
  lossless JSON/YAML model, JSONPath, Overlay engine, projection, snapshot store,
  workspace persistence, reconciliation, remote sync, request building/execution, export.
  Tests: `ContractKit/Tests/ContractKitTests` (fixtures in `Fixtures/`).
- `App/` — SwiftUI macOS app sources (thin layer over ContractKit):
  - `Model/` — `AppModel` (`@Observable`, all stored state in `AppModel.swift`, behavior
    split into `AppModel+<Feature>.swift`), shared value types, `CollectionTree` (pure
    tree ops over collection items).
  - `Support/` — injectable services: `SecretStoring` (Keychain + cache), preferences
    (`PreferenceKey`), `SaveLocationPicking`, `RequestComposer`/`CurlFormatter`, cURL
    parser, Sparkle updater, release catalog.
  - `Views/`, `Design/` — SwiftUI views and the design system.
- `Redline.xcodeproj` — app project; references `ContractKit` as a local package.
- `WORKLOG.md` — **append an entry for every meaningful unit of work** (user requirement).
- `UX_TODO.md` — usability / UI-UX / missing-feature backlog from hands-on audits.

## Non-negotiable architectural rules

1. **Never serialize the domain projection to produce an export.** The projection
   (`ApiOperation` etc.) is for UI/validation/execution only.
2. **Source snapshots are immutable.** A remote update creates a new snapshot; sync
   never edits or deletes historical snapshots. Original export returns raw stored bytes.
   (Explicit user deletion of a collection *does* delete its source — that is the owner's
   deliberate act, not a sync side effect.)
3. **All contract customizations go through the Overlay.** UI edits compile into Overlay
   actions; runtime values, environments, history, credentials are *client data*, never
   Overlay content.
4. **Overlay application success ≠ customizations applied.** Zero-match targets succeed
   silently per spec; always surface orphaned/unapplied actions via diagnostics.
5. **Losslessness**: preserve unknown fields, `x-*` extensions, key order, and number
   lexemes. Use `JSONValue` (ordered), never `JSONSerialization`/`Codable` round-trips,
   for contract documents.
6. **Never silently discard user data during sync.** Reconciliation classifies actions
   (intact / changed / orphaned); renames are *suggested*, never auto-applied.
7. Overlay semantics follow spec 1.2.0 exactly: update = recursive object merge / array
   concat / primitive replace, other combos are errors; `remove: true` deletes matched
   nodes; `copy` selects from the target document; `update`/`copy` mutually exclusive.
8. Secrets (auth profiles, cookies) go to the **Keychain**, never plaintext workspace files
   or the Overlay.

## Build & test

```sh
# Engine tests (fast iteration — prefer this while working on ContractKit)
cd ContractKit && swift test

# App build
xcodebuild -project Redline.xcodeproj -scheme Redline \
  -configuration Debug -destination 'platform=macOS' build
# Without the signing certificate: add CODE_SIGNING_ALLOWED=NO
```

Toolchain notes for this machine:
- Xcode 27.2 / Swift 6.4. `xcode-select -p` is Xcode.app, but bare
  `xcrun --show-sdk-version` errors (stale CLT SDK path) — ignore it; use
  `xcodebuild -showsdks` if you need SDK info.
- Swift 5 language mode is set deliberately for the MVP (both package and app).
- Deployment target macOS 26 (pure Liquid Glass, no `#available` fallbacks).

## Product rules (user decisions — do not regress)

- **Requests only exist inside collections.** There is no flat "all operations"
  navigation; the sidebar is collection-first.
- **Every import (file, URL, paste) creates a dedicated new collection** for that
  source, named from `info.title`. OpenAPI **tags become folders** inside it;
  operations go into their first tag's folder, untagged ones at the collection root.
  A 3.2 tag with a `parent` becomes a subfolder of its parent tag's folder.
- Removing a request removes the reference only — never contract data.
- **Postman collections (v2.0/v2.1) import too** (file, paste, URL): a new collection
  with an empty OpenAPI source; folders stay folders, requests become Overlay-created
  operations, auth (after inheritance) and `secret` variables go to the Keychain, and
  method+path collisions are kept as drafts (reported, never dropped).
- Pasting into the + field imports immediately when the paste is complete, valid
  OpenAPI / Postman / cURL / URL (`ImportInput.recognize`); typing never auto-imports.
- Paste mode is a first-class import path (⌘⇧V): raw JSON/YAML text, auto-detected,
  validated live, stored byte-for-byte as the snapshot.
- **Collection parameterization**: collections own variables (secrets in Keychain).
  `{{name}}` substitutes at execution time with precedence runtime > environment >
  collection. Path params accept both `{name}` (OpenAPI) and `:name` (Postman);
  substitution is execution-time only — the contract path is never rewritten.
- **A collection owns its source.** The source (immutable snapshots + remote URL +
  polling config) is an attribute of the collection, not a standalone entity. There is
  no separate "Sources" list in the sidebar. **Deleting a collection deletes its source**
  (snapshots, per-source Overlay, remote config) — confirmed via a destructive dialog.
- **Overlay is per-source/per-collection**, stored at `sources/<id>/overlay.json`, so
  customizations never leak between collections.
- **Polling**: a collection with a remote URL can auto-sync on an interval (off / 5 /
  15 / 60 min). Polling reconciles customizations and surfaces conflicts/orphans; it
  never silently discards user data.

## Product feel: a native macOS developer tool

The user's explicit direction: this app should feel like it *belongs* on macOS — a
native installed developer tool (the way Proxyman, TablePlus or Xcode feel), not a
wrapped web app. OpenAPI is an open standard; nothing about it demands a web stack.

How to apply:
- Prefer native SwiftUI/AppKit idioms: `NavigationSplitView`, real toolbars, menu-bar
  commands with standard shortcuts, a Settings scene (⌘,), `NSSavePanel`/`fileImporter`,
  Keychain, Finder integration, system materials and semantic colors.
- Respect platform conventions: ⌘↩ to send, ⌘⇧I import, ⌘⇧R sync, searchable sidebar,
  context menus, text selection everywhere data is shown.
- No custom chrome that fights the OS; light/dark mode must both look right.
- Performance and correctness are part of the feel: instant local operations, derived
  state recomputed without UI stalls.

## Conventions

- SwiftUI state: views read the model via `@Environment(AppModel.self)`. The request
  editor and the collection overview are **reused** across selections, not `.id`-ed:
  rebuilding their AppKit-backed controls cost ~100 ms per switch. They reset their
  own `@State` in `.onChange(of: key)`. Parts holding field-level state are still
  `.id`-ed by their key: the editor's header (URL field) and tab content, and
  `BaseURLEditor`. Views that only need "is it dirty?" read
  `dirtyKeys`, never `pendingEdits`/`draftEdits`: observation tracks a dictionary as
  one value, so reading it re-renders on every keystroke anywhere. Closing a tab evicts its unsaved
  edits, last response and in-flight send, but NOT runtime values or auth (those are
  request settings; auth persists in the Keychain keyed by the reference id). Auth is
  two-level: a collection auth (`AuthKey.collection`) that requests inherit by default,
  and a per-request override (`RequestAuth.custom`, including explicit "No auth"); never do
  disk/Keychain/parse work in `body` (use the model's caches or `.task(id:)`).
- **One request model.** Every request — imported, ⌘T, cURL, duplicated — is an
  OpenAPI operation edited in `OperationDetailView` and saved via
  `OverlayAuthor.apply(OperationPatch)`. Collections created in the app own an empty
  OpenAPI source (`WorkspaceSource`); their requests are Overlay-created operations.
  Legacy `DraftRequest`s are migrated on load (`AppModel+Migration`); only drafts
  whose method + path collide stay drafts.
- **Accent color**: never `Color.accentColor` (that is the *system* accent, blue by
  default, and ignores the user's choice). Read `@Environment(\.accent)` or use the
  `.tint` shape style; scene roots apply it with `.appAccent(_:)`. Windows SwiftUI
  doesn't parent (the `{{` completion panel) get the accent passed in.
- **Preferences**: use `@Preference(key)`, never `@AppStorage`. `@AppStorage` re-renders on
  every `UserDefaults` write, and AppKit writes the window frame at each step of a move.
- Per-request state (edits, runtime values, auth, cookies, status) is keyed by the request
  key, never by "METHOD /path". Model helpers take `key:`; pass it when the request may not
  be the open one.
- Engine code lives in ContractKit; App code must not reimplement spec logic.
- Errors are surfaced as diagnostics/reports, not swallowed; unsupported JSONPath syntax
  must produce an explicit diagnostic, never a silent no-op or wrong match.
- Tests before UI: round-trip, overlay semantics, and reconciliation tests are the
  project's most important milestone (brief §10).
- Keep `WORKLOG.md` current: what was done, decisions made, what's next.