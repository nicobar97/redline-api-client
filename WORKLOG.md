# ContractWorkspace — Work Log

Chronological record of work done on this project. Newest entries at the bottom of each day.

## 2026-12-13

### Session 1 — Project bootstrap & core engine

- **Verified toolchain**: Xcode 27.2 (27B52), Swift 6.4.2, macOS 27.2 SDK. Note: bare
  `xcrun --show-sdk-version` fails on this machine (stale CommandLineTools SDK path);
  `xcodebuild` and `swift` work fine.
- **Verified Overlay spec** against https://spec.openapis.org/overlay/latest.html:
  - Current version is **1.2.0** (the brief's claim was correct).
  - Action object: `target` required; `update` and `copy` mutually exclusive;
    `remove: true` overrides both (they are ignored, not errors).
  - `update` merge semantics: object+object → recursive merge; array+array →
    concatenation; primitive+primitive → replace; **any other combination is an error**.
  - `copy` (new vs. the brief): a JSONPath selecting nodes from the target document;
    copied values merge into targets with the same rules.
  - Zero-match targets **succeed silently** per spec → the app must add its own
    orphaned-action diagnostics (brief §5 caveat confirmed normatively).
  - Spec requires full RFC 9535 JSONPath. MVP implements a large subset; unsupported
    syntax must be reported as a diagnostic, never silently misapplied.
- **Architecture decision**: native macOS app (user asked for an Xcode project), so the
  brief's TypeScript candidate stack is replaced by Swift equivalents:
  - Lossless JSON: custom ordered `JSONValue` (raw number lexemes, key order, unknown
    fields preserved) instead of `JSONSerialization` (which loses order/precision).
  - YAML: **Yams** (SPM) via `Node` API to preserve mapping order.
  - Persistence: file-based workspace store (JSON documents + immutable raw snapshot
    files keyed by SHA-256) instead of SQLite for MVP; SQLite can come later.
  - Hashing: CryptoKit SHA-256. HTTP: URLSession.
- **Repo layout** created at `~/Developer/ContractWorkspace`:
  - `ContractKit/` — local Swift package: the whole engine + XCTest suite.
  - `App/` — SwiftUI application sources.
  - `ContractWorkspace.xcodeproj` — app project referencing ContractKit locally.
- Created `ContractKit/Package.swift` (macOS 15+, Yams dependency, Swift 5 language mode
  to keep MVP concurrency simple).

### Session 1 (continued) — ContractKit engine implemented

Core engine written (`ContractKit/Sources/ContractKit/`):

- `JSON/JSONValue.swift` — lossless ordered JSON tree; numbers stored as raw lexemes
  (no float round-trips), `semanticallyEquals` for round-trip assertions.
- `JSON/JSONCoding.swift` — hand-written order/lexeme-preserving JSON parser +
  serializer (surrogate pairs, escapes, depth limit 512). `JSONSerialization` is
  deliberately not used for contract documents.
- `JSON/YAMLBridge.swift` — Yams `compose`/`serialize` (Node API keeps mapping order);
  YAML 1.2 core-schema scalar resolution; hex/octal legacy ints normalized; `.inf`/`.nan`
  kept as strings rather than emitting invalid JSON.
- `JSONPath/JSONPath.swift` — RFC 9535 subset: name/wildcard/index/slice/union/filter
  selectors, child + descendant segments, three-valued filter logic, `length/count/value`
  functions, `$` root refs inside filters. `match()/search()` throw an explicit
  `unsupported` error → surfaced as diagnostics, never silent. Queries return concrete
  node addresses for precise mutation.
- `Overlay/Overlay.swift` — Overlay 1.2.0 document model, lossless parse/serialize
  (unknown fields kept at every level), validation (update/copy exclusivity etc.).
- `Overlay/OverlayEngine.swift` — spec-exact application: recursive object merge, array
  concat, primitive replace, incompatible combos = errors; `remove: true` overrides;
  `copy` from target document; per-action report with `.orphaned` for zero matches.
  Removal ordering handles array index shifts and ancestor/descendant overlap.
  `OverlayAuthor` compiles structured edits into upserted actions; parameter targets use
  name+in filters so array order never matters.
- `Model/Projection.swift` — derived domain model (operations/params/body/responses/
  schemas), local `$ref` resolution with cycle guard, OAS 3.1 `$ref` sibling overrides,
  path-level parameter merging, external refs reported not fetched.
- `Store/SourceStore.swift` — immutable SHA-256-keyed snapshots + metadata/history;
  dedupe by hash; current-pointer moves never rewrite history.
- `Store/WorkspaceStore.swift` — workspace persistence (client data JSON, overlay JSON,
  sources dir) + `effectiveDocument` rebuild.
- `Sync/Reconciler.swift` — identity extraction from targets (operation/schema/
  parameter), snapshot diff (added/removed/changed ops+schemas), rename candidates via
  operationId (suggestions only), per-action status intact/targetChanged/orphaned.
- `Sync/RemoteFetcher.swift` — conditional GET (ETag/Last-Modified), 25 MB cap, 30 s
  timeout, redirect re-validation, DNS-resolved SSRF blocks (loopback/private/link-local/
  CGNAT/multicast, IPv4-mapped IPv6, cloud metadata host), opt-out flag.
- `Execution/RequestExecution.swift` — request building with runtime > example > default
  precedence, `{{var}}` substitution (unknown vars left visible), bearer/basic/apiKey
  auth; URLSession executor with timing.
- `Export/Exporter.swift` — original (raw bytes) and customized (overlay-applied JSON or
  YAML) export; refuses export when overlay actions failed.

Tests written (`Tests/ContractKitTests/`, fixture `complex-api.yaml` with
oneOf/anyOf/allOf, discriminator, nullable 3.1 style, additionalProperties,
readOnly/writeOnly, x-* extensions, unknown future fields): JSON coding round-trips,
YAML typing + cross-format equivalence, JSONPath selectors/filters/mutation, Overlay
semantics (incl. null≠remove, array concat, incompatible errors, orphan diagnostics,
copy, determinism), projection, store immutability/dedupe, export guarantees,
reconciliation (deletion/rename/conflict), request building.

### Session 1 (continued) — App layer + Xcode project

- `App/` SwiftUI sources: `AppModel` (derived-state pipeline, overlay-backed editing,
  runtime state per operation, sync, export, collections), `ContentView`
  (NavigationSplitView + toolbar + status bar + import sheets), `SidebarView`
  (sources/operations/collections with context menus), `OperationDetailView`
  (Docs/Params/Body/Headers/Auth/Responses tabs; contract edits → Overlay, runtime values
  kept separate), `ResponseView`, `DiagnosticsViews` (orphan/failed actions + sync
  reconciliation report with rename suggestions), `SettingsView` (⌘, environments with
  Keychain secrets, workspace info), `KeychainStore`.
- `ContractWorkspace.xcodeproj` — hand-authored modern pbxproj (objectVersion 77,
  file-system-synchronized `App` group, local package reference to ContractKit),
  shared scheme, macOS 15 target, Swift 5 language mode, ad-hoc signing, sandbox off
  for MVP dev builds.
- **User direction recorded**: the app must feel like a *native macOS developer tool*
  (see CLAUDE.md "Product feel"). Native idioms used throughout: menu commands with
  standard shortcuts, Settings scene, NSSavePanel/fileImporter, Keychain, Finder reveal,
  searchable sidebar, ⌘↩ send.
- **ATS decision**: a global `NSAllowsArbitraryLoads` Info.plist was denied by the
  permission classifier (rightly — it weakens TLS for all connections). Replaced with
  scoped `NSAllowsLocalNetworking` (http to localhost/.local dev servers only; TLS
  enforced everywhere else). Broader http access needs explicit user approval later.
- `README.md` created.

### Session 1 (continued) — Engine verified, app built & launched

- Compile fixes: manual `==` for `JSONObject` (tuples aren't Equatable); Yams 5.4.0 API
  (style is 3rd init param; `.alias` nodes resolved via an anchor map with cycle guard);
  `Unicode.Scalar` hex helper; `ExecutionResult` public init; app init throwing fix;
  `CollectionNode` static factories (Swift forbids mixing delegating/assigning inits);
  Info.plist excluded from resources via synchronized-group exception set.
- Two test bugs fixed (engine was correct): `count(@.*) == 2` matches both 2-key
  parameter objects; `setValue` intentionally does not create intermediate objects.
- **`swift test`: 72/72 tests pass** — round-trip losslessness (JSON + YAML),
  Overlay 1.2.0 semantics (merge/concat/remove/copy/null≠remove/incompatible errors),
  orphan diagnostics, determinism, store immutability + dedupe, byte-for-byte original
  export, customized export guarantees, reconciliation incl. rename suggestions,
  request building precedence + auth.
- **`xcodebuild` Debug: BUILD SUCCEEDED.** App launched locally (verified running) and
  project opened in Xcode (user request). Workspace auto-created at
  `~/Library/Application Support/ContractWorkspace/Workspaces/Default`.
- ATS: scoped `NSAllowsLocalNetworking` only (see decision above).

### Pending (next steps)

1. Try the full flow in the running app: import `ContractKit/Tests/ContractKitTests/
   Fixtures/complex-api.yaml`, edit a description (→ Overlay), send a request, export
   both modes, sync a remote URL.
2. App icon + polish pass for the native-developer-tool feel (user direction).
3. Undo/redo for overlay edits; raw-YAML overlay viewer/editor.
4. Sandbox + entitlements + hardened runtime for distribution; Keychain sharing.
5. Full RFC 9535 (match/search functions), external `$ref` fetch policy, SQLite option,
   multi-source collections, request history persistence.

### Session 1 (continued) — Paste import + collection-first navigation

- **Paste mode** (user request): `PasteImportSheet` — monospaced editor, "Paste from
  Clipboard" (NSPasteboard), optional name (defaults to `info.title`), debounced live
  validation (format auto-detect + OpenAPI 3.x check), errors shown before storage.
  `AppModel.importPastedText` validates then stores the exact text as the immutable
  snapshot. Toolbar button, empty-state button, menu command ⌘⇧V.
- **Product rule change** (user decision): requests only exist inside collections;
  every import creates a dedicated collection; OpenAPI tags become folders holding
  the requests (first tag wins; untagged → collection root). Implemented in
  `AppModel.createCollectionForImport`, wired into all three import paths.
- Sidebar rewritten collection-first: sources section + collection tree
  (folders → requests with method badges/summaries/deprecated markers), search filters
  the tree and auto-expands, selection highlight, context menus (open, reset
  customizations, remove reference, new folder, delete collection). Flat operations
  list removed. `removeRequest`/`deleteCollection` manage references only.
- Rule recorded in CLAUDE.md "Product rules".

### Session 1 (continued) — Collection parameterization (Postman-style)

- **Collection variables** (user request): `ClientData.Collection` gains `variables` +
  `secretVariableNames` (Keychain account `collection.<id>.<name>`); custom decoder
  keeps pre-existing workspaces loading. Editor sheet via collection context menu →
  "Edit Variables…" (add/remove, secret toggle, masked display).
- **Precedence** (Postman-like): runtime value > environment > collection, merged in
  `AppModel.activeVariables` at send time; `selectedCollectionId` tracked when a
  request is opened from a collection.
- **Dual path syntax**: new `PathSyntax` (ContractKit) recognizes OpenAPI `{name}` and
  Postman `:name` (colon must start a segment; replacement respects name boundaries).
  `RequestBuilder` resolves declared params in both syntaxes, plus undeclared
  `{name}`/`:name` tokens from runtime values or variables; missing values still throw.
  Params tab shows editable runtime fields for undeclared path variables.
- `{{variable}}` substitution works in server URLs, path/query values, headers, bodies
  (already present; now fed by collection variables too).
- Tests: 12 new (PathSyntax, colon/brace building, variable fallback, precedence
  inputs, legacy ClientData decoding). **Suite: 84/84 pass.** App rebuilt + relaunched.
- Naming discussion opened with user (OpenAPI-first identity): shortlist Redline /
  Addendum / Treaty / Annex / Clause / Overlay; recommendation **Redline**. No rename
  applied yet — awaiting user's pick.

### Session 1 (continued) — Named **Redline**; collection owns its source

- **Naming decision (user)**: app is **Redline** — "you redline the provider's contract
  without rewriting it". Renamed repo folder (~/Developer/Redline), xcodeproj, target,
  scheme, app struct/window title, bundle ID (dev.redline.app), Keychain service,
  notification names, storage root (~/Library/Application Support/Redline/Workspaces).
  Engine package keeps the name ContractKit. One-time migrations: legacy workspace
  directory move + legacy workspace-level overlay moved to its first source.
- **Product rule change (user)**: a source is an *attribute of its collection*.
  - Sidebar "Sources" section removed; collection rows show remote/polling badges.
  - `ClientData.Collection` gains `sourceId`, `pollIntervalMinutes`, `lastPolledAt`
    (legacy-tolerant decoding). Legacy workspaces auto-link sources↔collections;
    unowned sources get a collection.
  - **Overlay is now per-source** (`sources/<id>/overlay.json`) — customizations never
    leak between collections. `WorkspaceStore.loadOverlay(sourceId:)` /
    `saveOverlay(_:sourceId:)`; AppModel loads the selected collection's overlay.
  - **Delete collection ⇒ delete source** (`SourceStore.deleteSource`), behind a
    destructive confirmation dialog spelling out what is lost.
  - **Polling**: per-collection interval (off/5/15/60 min), 60 s timer checks due
    collections, conditional-GET sync; reconciliation report auto-shows when
    customizations are orphaned/changed, otherwise a quiet status message.
  - New `CollectionOverviewView` (detail pane): source info, snapshot history count,
    Sync Now, export menu, polling radio group.
- Tests: per-source overlay isolation, cascade delete, collection link/polling
  persistence. **Suite: 87/87 pass.** App rebuilt as Redline and launched; project
  reopened in Xcode.
- Next (user request): hands-on UI audit — screenshot + navigate the app, fix quick
  usability wins instantly, log major gaps in `UX_TODO.md`. Design bar: native macOS,
  macOS 27 Liquid Glass direction.

### Session 1 (continued) — GitHub repo; petstore "unsupported URL" fix; base-URL overrides

- **Repo**: private GitHub repo `nicobar97/native-open-api-client` created; initial
  commit (46 files, engine + app + docs) pushed to main.
- **Bug (user-reported)**: sending any Petstore request failed with "unsupported URL".
  Root cause: petstore3's spec declares a **relative server** `"servers":[{"url":"/api/v3"}]`;
  RequestBuilder used it verbatim → scheme-less URL → NSURLErrorUnsupportedURL.
  (Import itself worked; diagnosed via workspace state + temporary engine tests,
  removed after.)
- **Fix**: `RequestBuilder.resolveServerURL` — absolute URLs pass through; relative and
  protocol-relative servers resolve against the source's retrieval URL (RFC 3986),
  passed as `RuntimeInputs.sourceRetrievalURL` from `AppModel.send`. Unresolvable
  relative servers now throw a clear, actionable error instead of "unsupported URL".
- **Base URL editing the OpenAPI way (user request)**:
  - Collection overview → "Base URL (servers)" editor: saving writes an **Overlay
    action** (`$.servers[0].url` primitive replace; root `servers` add when absent) —
    survives sync, appears in customized exports, source untouched. Reset restores
    provider servers (including removing just the `servers` key from a root update).
  - Request editor → **Server row**: per-request runtime override (client state) with
    a menu of declared servers + "Use Contract Default"; placeholder shows the
    effective resolved server.
- Tests: 7 new (relative/protocol-relative resolution, missing-retrieval error,
  runtime override, {{host}} substitution, overlay base-URL round-trip).
  **Suite: 94/94 pass.** App rebuilt + relaunched.
- Hands-on UI audit deferred by user ("wait the hands on ui later"); `UX_TODO.md`
  backlog seeded.

### Session 1 (continued) — Hands-on audit + Liquid Glass redesign

- Built `.audit/` automation kit (CGWindowList window id, `screencapture -l`,
  System Events clicks/keystrokes). Drove the real app; screenshots numbered in
  `.audit/`. Narrative record: **UX_AUDIT.md**; backlog: **UX_TODO.md**.
- **Bugs found by using the app and fixed**: ⌘↩ not sending (moved to menu command);
  added query params invisible in Params (now rendered as removable "added" cards);
  empty query params sent (`?g=&s=`); collection bubbles not expanding (manual
  chevron expansion); TextEditor opaque backgrounds over glass; Base-URL Save
  writing no-op Overlay actions; sidebar rows lacking accessibility labels.
- **Features added**: draft requests (⌘⇧N, editable method/name/URL/body/headers/auth,
  duplicate, delete), request action bar (duplicate / copy URL / copy as cURL /
  remove), Restore button when an operation deviates from source (replaces
  deprecated/customized badges), environment quick-switcher + diagnostics count in
  toolbar, response copy + pretty/raw, sidebar last-status dots, overview reorganized
  into cards with Variables + Danger zone.
- **Design system** (`App/Design/DesignSystem.swift`): 4-pt scale, radii, method/status
  colors, MonoText/Badge, interactive Liquid Glass `glassPanel`; collection glass
  bubbles; glass request/response bars; floating glass toast; all explanatory
  "slop" copy removed.
- Engine: 94/94 tests still green (empty-query fix covered). App rebuilt, relaunched,
  verified end-to-end with screenshots (200 from Petstore via ⌘↩, draft created,
  glass bubbles expanded).
- Note: a perl-based bulk edit interpolated Swift `$` sigils and corrupted three
  TextEditor call sites; caught by the compiler and repaired with explicit edits.
  Lesson: use Edit tool for code, not perl replacements.

<!-- append new entries below as work completes -->

### Release 0.0.4 — Internal HTTP API support

- User requested support for company APIs on HTTP and private/internal addresses.
- ATS now permits HTTP at the URLSession layer; app preferences enforce HTTP and
  private-network policy at request/import time. Both are enabled by default and
  configurable in Settings → Workspace. HTTPS remains supported, including the
  Sparkle update feed.
- Remote import/sync now uses the same preferences and reports actionable settings
  guidance when either policy is disabled.

### Session — UI leak/refresh audit, SwiftUI 2026 idioms, SOLID pass

Code review of every App source, followed by fixes. Engine: 101/101 tests pass
(2 new). The app builds with zero warnings. A smoke launch against a copy of the
workspace showed it loading and rendering.

**Memory / resource leaks fixed**
- Per-request maps were never evicted, including response bodies and session secrets
  (`executionByRequest`, `runtimeByOperation`, `authByKey`, `pendingEdits`).
  `performClose` now releases them. Removing or deleting a request, draft, folder or
  collection closes its tabs. `resetWorkspace` clears all session state.
- Sends are tracked per request key and are cancellable. A newer send cancels the
  older one, and closing a tab cancels its in-flight send. Tasks hold the model weakly.
- The poll `Timer` became a weak `Task` loop. Timers stall during menu and modal
  tracking.
- The ⌘W key monitor is scoped to its own window (⌘W in Settings closed a request
  tab) and matches by character, not keyCode.

**Refresh / stale-state bugs fixed**
- Editors reused `@State` across requests: tab, media type, half-typed parameter and
  server fields leaked from request A to B. Editors are now `.id`-ed by request key.
- `AuthEditor` always started at "None". It could also write A's fields under B's key.
  It now loads from the model per key and debounces Keychain writes. A token
  remembered in the Keychain now applies on Send before the Auth tab is ever opened.
- Draft name and URL committed only on Enter, so ⌘↩ sent a stale URL. They now
  bind live.
- Edits to persisted drafts mutated `clientData`, so any unrelated save persisted
  them. Discarding reloaded the whole workspace from disk and reverted *other* dirty
  drafts. Drafts now use working copies (`draftEdits`).
- `isExecuting` was global, so concurrent sends cleared each other's spinner. It is
  now a set per request.
- Tab dirty dots ignored unsaved Overlay edits on operation tabs. Tab-menu Save only
  handled drafts.
- `HeaderListEditor` keyed rows by offset and read `headers[index]` inside the
  binding (possible out-of-range crash). Rows are now keyed by name.
- Diagnostics ▸ Fix opened a second sheet on the same parent, which can't present.
  The fix sheet is now stacked on the Diagnostics sheet.
- Draft-save, variables and fix sheets use `sheet(item:)`, so they never present
  empty.
- Moving a folder into its own descendant, or dropping on a missing collection,
  lost the item. That is now guarded.
- `cURL` escaped only the body, so a `'` in a URL or header broke the command.

**Render-path performance (keystroke stalls)**
- `AppModel` is now `@Observable`: views re-render only for the properties they read.
  - `@StateObject` → `@State`, and `@EnvironmentObject` → `@Environment(AppModel.self)`.
  - Commands read the model directly.
  - `GitHubReleaseCatalog` is migrated as well.
- Keychain reads happened on every URL preview. They now go through
  `CachedSecretStore`, which is read-through and invalidated on write.
- Source snapshots are parsed once (`snapshotCache`, keyed by immutable hash). Before,
  they were re-parsed per conflict check and per Fix-sheet keystroke.
  `CollectionOverviewView` read the store in `body`.
- The response body was parsed up to 3× and re-highlighted on every model change.
  It is now rendered once per (response, pretty) off the main thread.
- Sidebar rows look up operations in an id index, not a linear scan.

**Architecture / clean code**
- `App/` is reorganised into `Model/`, `Support/`, `Views/` and `Design/`.
  - `AppModel` is split by feature into `AppModel+{Import,Collections,Tabs,Drafts,
    Edits,Overlay,Execution,Sync,Export}.swift`.
  - All stored state stays in `AppModel.swift`.
- Dependencies are injected behind protocols.
  - `SecretStoring` covers the Keychain and its cache.
  - `SaveLocationPicking` keeps `NSSavePanel` out of the model.
  - `AppPreferences` and `PreferenceKey` centralise the `redline.*` keys.
  - `SecretAccount` centralises Keychain account names.
- `CollectionTree.swift` replaces six folder-rebuild helpers. They copied fields by
  hand and would have silently dropped any new `Collection` field.
- `RequestBuilder.applyAuth` (ContractKit) is the only place auth headers are
  built. The edited-URL path skipped `{{var}}` substitution on credentials.
- `RequestComposer` builds edited-URL and draft requests. `CurlFormatter` formats
  cURL commands.
- Menu commands no longer go through `NotificationCenter`. The add menu and sidebar
  expansion are model state.
- Sparkle starts at launch (scheduled checks never ran before), and the app menu has
  Check for Updates…
- Dead code removed:
  - the unused `PasteImportSheet`
  - five unused overlay setters
  - two export wrappers
  - an unused `isCustomized`
  - the duplicate `folderOptions`

**Notes / next**
- Swift 5 language mode is kept, as before. With these changes the app compiles
  warning-free, so a Swift 6 strict-concurrency switch is now a small step.
- Session runtime values (server override, undeclared path vars, non-remembered auth)
  are now released when the last tab for that operation closes. This is intended:
  they are session-only client data.
- AppKit logged a "reentrant operation in its NSTableView delegate" warning once in
  the smoke run. It likely comes from the sidebar selection setter changing model
  state during List selection. Worth checking with Instruments.

## 2026-12-14

### Session — One request model: from-scratch requests are OpenAPI operations

**Problem.** Requests created with ⌘T, pasted cURL, or living in a collection made in
the app used a separate draft editor (`DraftEditorView`). That editor's UI didn't match
the OpenAPI request editor. Headers, server and auth often didn't persist:
- A server or query typed in the URL went to session-only runtime.
- Headers added to an operation with no `parameters` produced an orphaned action.
- Auth was kept in memory unless "Remember" was ticked, for bearer only.
- Runtime and auth were evicted on tab close.

**Decision.** Every collection owns an OpenAPI source. A collection made in the app
gets an empty document (`WorkspaceSource`), and every request in it is an
Overlay-created operation edited in `OperationDetailView`. Exports, sync and
diagnostics then treat it like any imported request.

**ContractKit**
- `WorkspaceSource` is the empty OpenAPI 3.1 document, marked `x-redline-workspace`.
- `RequestURLParts` splits a URL tolerantly: `{{host}}`, `{{baseUrl}}/x`, no scheme,
  fragment.
- `OperationDraftConverter` turns cURL or draft input into an operation:
  - query and headers become parameters, the body becomes an example;
  - the server becomes the operation's own `servers`;
  - Authorization is returned separately for the Keychain.
- `OverlayAuthor` gains the created-operation helpers, moved out of the app, and
  `apply(OperationPatch)`:
  - Created operations are owned, so the patch rewrites their object in place.
  - Provider operations get actions chosen from the **source** operation, so a second
    save never targets something only the first save created. For example, a body
    with only a schema doesn't orphan `remove .example`.
  - Servers are a primitive replace, never an array concat.
  - Added parameters are edited or removed inside the action that added them.
- `PathSyntax`: `{{var}}` is no longer read as a `{var}` path parameter. That bug made
  `{{host}}` URLs throw `missingPathVariable`.
- 112 tests pass (11 new).

**App**
- One save path (`saveRequest` → `OperationPatch`). URL edits persist the server and
  query to the Overlay.
  - A query value that is still what its raw `{{var}}` resolves to keeps the raw text,
    so resolved secrets never reach `overlay.json`.
  - A path that only differs by substituted parameter values keeps its template.
- Headers tab: declared header parameters and added headers are one editable,
  removable list. The Body tab can add a body to an operation that has none. The
  server picker saves with the request.
- Auth: the whole profile (bearer, basic or API key) is stored in the Keychain under
  the request reference id, with a debounced write. "No auth" is stored explicitly,
  so turning auth off isn't undone by the legacy token fallback.
  - The old bare-token entries keyed by operation id are still read.
  - The "Remember" toggle is gone.
  - Closing a tab no longer evicts runtime or auth.
- ⌘T and "New Request…" create Overlay operations with unique paths (`/new-request`,
  `/new-request-2`, …). Creating a request never overwrites an existing method+path.
  Transient drafts and their save-to-collection sheet are removed.
- `AppModel+Migration` (idempotent) runs on load:
  - backs up `workspace.json` to `workspace.pre-unified-requests.json`;
  - gives sourceless collections an empty source;
  - converts drafts in place, reusing the draft id;
  - copies (doesn't move) draft auth in the Keychain;
  - keeps any colliding draft as a draft and reports it;
  - adopts a created operation left behind by an interrupted run.
- `KeychainStore` honours `REDLINE_KEYCHAIN_SERVICE`, so test runs are isolated.

**Verified**
- Isolated home with a copy of the real workspace: "BA Selection" (no source, 4
  drafts) migrated to 4 Overlay operations with their servers and query. ⌘T created
  `GET /new-request`.
- A headless harness compiled the real `AppModel` against ContractKit (21 checks):
  - create, then edit URL, header, body, summary and auth;
  - save twice, then relaunch: everything persisted with zero orphans;
  - a provider operation with a schema-only body saved twice stays clean;
  - a resolved secret is not written to the Overlay;
  - turning auth off survives a relaunch even with a legacy remembered token;
  - on the real-data copy, each migrated BA Selection request sends exactly its
    draft's URL, including `cards?limit=10` on staging.
- GUI editing was not driven: the screen was locked during the run.

**Next**
- The draft editor stays only for legacy drafts with a method+path collision. It can
  be removed once none are left.
- "Reset customizations" is a no-op for created operations. Hide it there.

### Session — Postman import; import on paste

**Postman import.** A Postman collection (v2.0 or v2.1) can be imported from a file, a
paste or a URL. It becomes a new collection that owns an empty OpenAPI source, like any
collection made in the app.

- `ContractKit/PostmanCollection` parses the export into a neutral tree:
  - folders, and requests with their enabled headers;
  - URLs: the raw URL, or one rebuilt from host/path/query;
  - path variables;
  - bodies: raw, with the media type taken from `options.raw.language`; urlencoded;
    formdata (text fields only); graphql.
- Auth inheritance (request → folder → collection, `inherit` / `noauth`) is resolved
  in the parser. Bearer, basic and header API keys become auth profiles. A query-string
  API key is appended to the URL, so it isn't lost.
- `OperationDraftConverter` maps Postman's `:id` segments to OpenAPI `{id}` path
  parameters, using Postman's example value.
- `AppModel+Postman`:
  - writes every request into the Overlay with a single save;
  - stores auth per request in the Keychain;
  - keeps plain variables as collection variables and puts `secret` variables in the
    Keychain.
- If several requests share a method and path, which Postman allows and OpenAPI
  doesn't, the first becomes an operation and the rest stay drafts. The import message
  reports them.
- File, paste and URL imports detect Postman before falling back to OpenAPI.

**Import on paste.** In the + popover, a paste (many characters arriving at once) that
`ImportInput.recognize` accepts imports right away. Accepted input:
- a parseable cURL command;
- an http(s) URL;
- a Postman collection;
- an OpenAPI 3.x document in JSON or YAML.

Typing never triggers an import. The field is now multi-line, so pasted YAML keeps its
line breaks.

**Verified**
- 115 engine tests pass (3 new for Postman).
- The headless model harness passes 38 checks. On the Postman side:
  - the collection imports through the real paste path;
  - variables and the secret variable are stored correctly;
  - the colliding request is kept as a draft;
  - the Overlay applies clean;
  - after a relaunch the request sends `https://api.shop.test/users/42` with the
    inherited `Bearer {{token}}` resolved.
- The paste recognizer rejects partial and garbage input.
- Not tried in the GUI.

### Session — Double-click expands/collapses sidebar collections and folders

- Collection and folder rows toggle open or closed on double-click, as in Finder. The
  handler is a simultaneous `TapGesture(count: 2)`, so a single click still selects
  through the `List`.
- Not tried in the GUI.

### Session — Collection-level auth, overridable per request

- Auth now lives at two levels, both in the Keychain:
  - The collection's auth is stored under `auth.collection:<id>` and is edited in the
    collection overview under "Authorization".
  - A request's setting is `.inherit` (the default) or `.custom`, which overrides the
    collection. `.custom(.none)` is an explicit "No auth".
  - Send uses the request's override, or else its collection's auth.
- The request Auth tab gains "Inherit", which shows what the collection provides.
- The Keychain format gains `{"type":"inherit"}`. Old per-request tokens still decode
  as overrides, so nothing changes for existing requests.
- Deleting a collection deletes its auth.
- Postman import: the collection's auth becomes the collection auth. A request gets
  an override only when its effective auth differs (folder auth, `noauth`, or its own).
- Harness: 44 checks pass, covering inheritance, a change to the collection's auth,
  an override, an explicit "No auth" override and switching back to inherit, each
  across a relaunch. Not tried in the GUI.

### Session — `{{variable}}` autocomplete everywhere; advanced variables editor

- `VariableTextField` is a text field with the native macOS 15
  `textInputSuggestions` list. Typing `{{` lists the variables in scope (active
  environment over collection, secrets masked) and filters them as you type; picking
  one completes `{{name}}`. It is used in:
  - the URL bar, server and base URL fields;
  - parameter, query and path values;
  - header values;
  - the basic-auth username;
  - the legacy draft URL.
- `VariableTextEditor` is the body editor. It tracks the caret with
  `TextEditor(selection:)`, and while the caret is after an unclosed `{{` it shows a
  strip of matching variables that inserts at the caret. Existing `}}` are not doubled.
- `VariablesEditor` is now used by both the collection variables sheet and Settings →
  Environments. It adds:
  - inline rename and value editing, which commit on Return or when focus leaves;
  - a secret/plain toggle per row (moves the value into or out of the Keychain) and a
    show/hide control for secret values;
  - copying a value or a `{{name}}` reference;
  - multi-select with ⌘C / ⌘V and Delete;
  - Paste / Copy All buttons.
- `VariableClipboard` reads and writes the copy/paste formats:
  - `KEY=VALUE` lines, also with `export`, `KEY: VALUE` or tab-separated columns;
  - a JSON object;
  - a Postman environment or variable list.

  Pasting updates existing names and keeps their secret flag.
- Harness: 55 checks pass. The new ones cover partial and completion detection, both
  at the end of the text and mid-text, the suggestion sources, and every clipboard
  format with round trips. Not tried in the GUI.

### + popover: open reliably, also from a focused `{{` field

- Reported: the sidebar + popover didn't open, and with focus in a request's URL
  field it closed right away.
- `AddMenu.present(model)` is now the one way to open it: + button, ⌘N, the menu
  commands, Settings, and the empty-state button. It ends editing in the focused
  field (`makeFirstResponder(nil)`), then opens the popover on the next run-loop turn.
  Suspected cause: the URL field's `.textInputSuggestions`. Not confirmed by a
  reproduction.
- The + button is its own `AddMenuButton` view. Clicking it while the popover is
  open closes it: a click within 0.3 s of the popover's own outside-click dismissal
  doesn't reopen it.
- Build succeeds. GUI check left to the user, because the machine was in use.

### Window at minimum size: content no longer wider than the window

- Reported with a screenshot from a Retina laptop: at the smallest window size the
  content was clipped on both sides. The sidebar lost its left edge ("quests"), and
  the editor's Send button went past the right edge.
- Measured offscreen by hosting the real views in a window that was never shown.
  With a request open, the content needed about 1180 pt, but the root
  `.frame(minWidth: 1000, minHeight: 650)` told the window 1000 was enough. A
  flexible frame reports its own minimum and ignores its child's, so the oversized
  content was centred and clipped.
- Cause: the editor's `VSplitView` reports a minimum width about 300 pt wider than its
  panes need. Plain texts gave 300, panes with a 200 pt minimum gave 500. On top of
  that, the six-tab picker needs about 578 pt.
- Fix:
  - The detail column states its own floor, `DS.detailMinWidth` = 600, which caps
    the `VSplitView`'s inflated minimum.
  - The root min frame is gone. The window uses `.windowResizability(.contentMinSize)`
    and `.defaultSize(1280×820)`, so its minimum is the real content minimum:
    sidebar width + 600, 900 pt with the default sidebar.
- Probe after the fix: the content minimum is 900 pt, and the render at that width
  shows the sidebar's left edge and the Send button.

### Tabs as Liquid Glass bubbles; no white slabs over the editor

- The open-tabs bar and the request header (name + URL) were full-width
  `glassPanel(cornerRadius: 0)` slabs. Over dark content they read as a whitish
  band. Both now sit on the window background, with a divider below.
- Each tab is a Safari-style capsule (`View.tabBubble(active:)`), using interactive
  Liquid Glass on macOS 26. The active tab is tinted with the accent and uses primary
  text; inactive tabs use secondary text. The tabs sit in a `GlassGroup`
  (`GlassEffectContainer`), so neighbouring bubbles blend. Before macOS 26 the
  capsules are a soft fill.
- Build succeeds. Glass can't be captured offscreen, so the look is unchecked until
  it's seen on screen.
- Follow-up (user report): a tab switched only when you clicked its text, because the
  bubble's padding was outside the select button. The whole capsule now takes the
  click (`contentShape(Capsule())` + `onTapGesture`). The close button still handles
  its own clicks.

### Performance: typing and switching

Measured with an offscreen probe that hosts the real views on a copy of the user's
workspace, with the 102-request Business Account collection. App code was compiled
`-O` and ContractKit in release.

| Action | Before | After |
|---|---|---|
| One keystroke in the URL field (edit + frame) | 48 ms | 13.7 ms (13.4–14.8) |
| Switch request | ~200 ms | 111 ms (108–121) |
| Switch collection | ~210 ms | 174 ms (168–191) |
| `refreshEffective` (big collection) | 8.4 ms | 0.35 ms |

"After" figures are medians of 5 runs, with the range. One earlier run had a 203 ms
request-switch outlier.

What changed:
- **Sidebar no longer redraws on every keystroke.** Each row read the whole
  `pendingEdits` dictionary to draw its unsaved dot, so every keystroke re-rendered
  all rows (27 ms). Rows and tabs now read `dirtyKeys`, a set kept in sync from
  `pendingEdits`/`draftEdits` and assigned only when membership changes. The sidebar's
  share of a keystroke fell to about 1 ms.
- **The request editor is reused, not rebuilt, on switch.** `ContentView` used to
  `.id` it by request, which threw away and rebuilt the `VSplitView` (~10 ms), the
  segmented tab picker (~11 ms), the scroll view (~8 ms), the response pane and the
  `{{` URL field (~8 ms; `.textInputSuggestions` costs about 6 ms per field).
  Building the editor took 107 ms; now it's about 33 ms. It resets its own state on
  a request change: tab, server popover, media type, half-typed query, scroll
  position. The header (name + `{{` URL field) and the tab content are still `.id`-ed
  by request. That way a focused URL field can never keep request A's text while its
  binding already points at B, for example after switching tabs by mouse or ⌘W
  without focus moving. The header rebuild costs about 15 ms per switch.
- **The collection overview is reused the same way** (~87 ms to build). It resets
  its scroll position and dialogs. `BaseURLEditor` is `.id`-ed by collection, so a
  half-typed draft can't carry over.
  `AuthEditor` now writes the previous key's auth to the Keychain when its key
  changes, because the key change cancels the 400 ms debounce task (before, its
  `onDisappear` did this).
- **`DetailColumn` is its own view**, so a selection change no longer re-evaluates
  the window-level body: split view, toolbar, title, and every sheet and alert.
- **`refreshEffective` applies the Overlay to the cached parsed snapshot** instead of
  re-reading and re-parsing it from disk. The store path remains the fallback, so a
  read or parse failure still surfaces.

Memory: the running app uses 83 MB (96 MB peak). Nothing large stands out, and
responses are dropped when their tab closes.

Checks:
- engine tests: 115 pass;
- harness: all checks pass, including 6 new dirty-tracking checks and a check that
  `refreshEffective` is idempotent. The cached snapshot now feeds
  `OverlayEngine.apply`; `JSONValue` / `JSONObject` are pure value types, and on the
  real data 5 refreshes leave the same 102 operations;
- app build succeeds.

Not checked in the GUI: scroll reset on switch.

Remaining costs:
- the editor's body re-evaluates on every keystroke (~11 ms), because `pendingEdits`
  is observed as one value per request;
- the sidebar re-renders the open collection's rows when the projection changes
  (~50 ms on collection switch).

### Schemas: `$ref` bodies, variants, validation, parameter hints, array parameters

- **Bug fixed:** every body in the user's Business Account (35 of 35) generated `""`.
  Their schemas are `$ref`s to `#/components/schemas/…`, which the projection never
  resolved for request bodies, and `SchemaExample` didn't follow refs.
  - `ApiProjection` now keeps its effective `document` (copy-on-write) and exposes
    `resolver: SchemaResolver`, which follows local refs one node at a time.
  - Probe on the real data: 35 of 35 bodies generate full skeletons, and all 35 pass
    `SchemaValidator` against their own schema.
- **`SchemaExample`:**
  - follows refs, with a cycle stop at the first repeat and a 5,000-node budget;
  - chooses a branch of the top-level `oneOf`/`anyOf` (`Options.variant`), and merges
    base `properties` next to the combiner;
  - `allOf` merges through refs;
  - `requiredOnly`;
  - leaves out `readOnly` properties in requests and `writeOnly` ones in responses;
  - format placeholders (date-time, date, uuid, email, uri, ipv4/6, …);
  - OAS 3.1 `examples` arrays and type arrays, `const`, and `minimum` bounds.
- **`SchemaVariants`:** variant labels from the discriminator mapping, `title`, or the
  `$ref` name.
- **`SchemaValidator`:** a practical subset for editing feedback:
  - type (`nullable`, type arrays), enum, const, required;
  - additionalProperties: false, items and min/max items;
  - string length and pattern, numeric bounds and multipleOf;
  - allOf / anyOf / oneOf;
  - readOnly properties sent in a request.
  The repeat guard applies per value, so recursive schemas validate values of any
  depth.
- **`ParameterHints`:**
  - suggestions: enum values (also of array items), the default, `example`, named
    `examples`, and true/false;
  - a one-line schema summary.
- **Array parameters:** previously an array example was dropped (`stringify` → nil).
  - Query arrays now follow `style`/`explode`: exploded form (the default) repeats the
    name, non-exploded form uses commas, and spaceDelimited / pipeDelimited use a
    space / `|`.
  - Input is read as a JSON array or as comma-separated text.
  - Path and header arrays are comma-joined (simple style).
  - `deepObject` and object-valued parameters are still sent as typed (not yet
    supported).
- Send still sends what the body editor shows. An untouched body is the generated
  skeleton, which is now a real payload instead of `""`.
- Tests: 22 new; 137 pass. Harness: all checks pass. App build succeeds.

### `{{` autocomplete: a real completion list

- User request: a window listing every match, navigable with the arrow keys or the
  mouse. `.textInputSuggestions` didn't give a usable list, and it only completed at
  the end of the text.
- New `View.variableCompletion(text:)` (`VariableCompletionPanel.swift`), used by both
  `VariableTextField` and `VariableTextEditor`:
  - one shared borderless, non-activating `NSPanel` (menu material), placed under the
    caret through `firstRect(forCharacterRange:)` of the focused text view, the field
    editor or the editor's `NSTextView`;
  - the caret comes from that text view, so `{{` completes mid-text too, and after a
    pick the caret is placed after `}}`;
  - a local key monitor while the list is showing: ↑/↓ move, ↩/⌤/⇥ insert, Esc
    closes, ←/→ close and pass through;
  - clicks in the window, losing key status and losing focus all close it;
  - hovering selects, a click inserts (`acceptsFirstMouse`);
  - it opens above the caret when there's no room below.
- The body editor's strip of variable buttons is gone; the editor uses the same list.
- `.textInputSuggestions` is no longer used. It also cost about 6 ms to build per
  field.
- Build succeeds. Not tried in the GUI: the machine was in use.

### Params and Body built from the contract

- User request: use the OpenAPI data in Params and Body (suggest enum values, apply the
  body schema, support `oneOf`) so requests are easier to build.
- Params (`ParameterCard.swift`, replaces the private card in `OperationDetailView`):
  - a menu next to each value with the spec's values: enum values, `default`,
    `example`, true/false for booleans, with a checkmark on the current one and
    "Use Spec Value";
  - a one-line summary under the field (`ParameterHints.summary`): type, format,
    bounds, pattern, array serialization, and "one of N values";
  - an orange warning when the typed value doesn't fit (`ParameterHints.problem`):
    not in the enum, not an integer/number/boolean, out of bounds. `{{…}}` values
    aren't checked. Array values are checked item by item.
- Body (`RequestBodyTab.swift`, replaces the body helpers in `OperationDetailView`):
  - content-type picker when the spec offers several;
  - variant picker for a top-level `oneOf`/`anyOf` (labels from the discriminator
    mapping, `title`, or the `$ref` name); picking one fills that shape;
  - Fill menu: the spec's `example` / named `examples`, all fields, required fields
    only, reset to the spec body, format JSON;
  - filling over typed text asks first;
  - live check 250 ms after typing stops, with variables substituted first:
    "Not valid JSON", the schema problems (path + message, first 8), or "Matches the
    schema". Form-urlencoded bodies are checked for missing/unknown fields only;
  - the schema as a property tree (required, read-only, type, format, enum,
    default, bounds, description), nested objects expandable, the selected variant's
    fields for a `oneOf`; recursive schemas stay finite. Raw JSON behind a toggle.
- The untouched body (and the Send fallback) is `AppModel.defaultBody`: media
  `example`, else the first named example, else the schema skeleton, encoded for the
  media type (`key=value&…` for form-urlencoded via `SchemaExample.formEncoded`).
- Requests without a declared body still get an editor to type one.
- Tests: 139 pass (enum summary checks added). Harness passes. Real data: 35/35 bodies
  generate and validate with 0 issues; perf unchanged (keystroke ~11 ms, request
  switch ~97 ms). Offscreen snapshots checked for layout; not tried in the GUI.

### Collection home: grouped layout, quick actions, health, endpoints

- User request: improve the collection home view. User picked all four options:
  native grouped layout, an endpoints summary, quick actions on top, and health at a
  glance.
- Header: icon, name, `info.version` + OpenAPI version (the title is left out when
  the collection is named after it), and the API's `info.description` (3 lines).
- Quick actions: New Request (prominent), Sync Now (remote sources), Variables, an
  environment menu (same items as the toolbar's) and Export.
- Health tiles: endpoints (and how many are in the sidebar), Overlay customizations,
  problems (orphaned / failed actions, contract diagnostics; click opens
  Diagnostics), and the last sync or import time with the polling interval.
- Endpoints: one row per top-level folder (one per tag on import) with counts per
  method; expand to list the requests, click one to open it. Requests outside
  folders are grouped as "Other Requests". The first 8 folders are shown, then
  "Show All N Folders": with 37 folder rows the collection switch took ~35 ms more.
- Settings as grouped sections (`GroupedSection` + `SettingsRow`, label left, value
  trailing): Source, Base URL, Automatic Sync (menu picker instead of radio
  buttons), Authorization, Variables, Danger Zone, with explanatory footers.
- New `View.groupedBox()`: a quiet fill and a hairline border, as in a grouped
  macOS form. Glass stays for bars and floating controls.
- Real data: collection switch ~160 ms (was ~157 ms). Build succeeds. Offscreen
  snapshot checked; not tried in the GUI.

### Native look: grouped cards and one spacing scale

- User request: consistent padding and margins, so the app looks like a native Mac
  app.
- `contentCard()` is now a grouped-form box (`groupedBox()`: quiet fill + hairline
  border) instead of interactive Liquid Glass. Content cards aren't controls, so the
  glass hover feedback on them was wrong; the design system already said glass is for
  bars and floating controls. Tabs, the toolbar and the response bar keep glass.
- New tokens: `DS.space0` (2 pt, between stacked lines of text) and
  `DS.sheetPadding` (20 pt, the macOS sheet margin).
- Off-scale literals moved onto the scale: 6/7 → `space2`, 10/14 → `space3`, sheet
  margins 16/20 → `sheetPadding`, the add popover's corner 9 → `cornerMedium`. In:
  Diagnostics, the add popover, the variables sheet, Settings' sidebar header, sidebar
  rows, the variables editor, the response bar and the diagnostics badge. The tab bar's
  bubble geometry is left as tuned.
- Params: added query parameters and path names missing from the spec use the same
  card as declared parameters (no "Value" label column, the same field font, a
  one-line hint).
- Light and dark snapshots checked offscreen. Perf unchanged (keystroke ~10 ms,
  request switch ~94 ms, collection switch ~163 ms). Build succeeds.

### Collection home in tabs; environment name in the toolbar

- User request: tabs in the collection home instead of one long page.
- The header (name, contract, quick actions) stays on top, then a segmented picker
  as in the request editor: Overview (health tiles + endpoints), Source (source, base
  URL, automatic sync, Danger Zone), Authorization, Variables.
- Variables are edited in place in their tab. `CollectionVariablesEditor` is shared
  with the sidebar's Edit Variables sheet. The tab doesn't scroll: the editor's list
  fills it. The Variables quick action is gone, since the tab replaces it.
- Switching collections returns to Overview at the top. Only the visible tab is
  built.
- User request: show the environment's name in the toolbar. The menu label is now
  title + icon (`.labelStyle(.titleAndIcon)`, `.fixedSize()`), so its capsule fits the
  name. Names over 24 characters are cut; the tooltip has the full name.
- Build succeeds. Overview snapshot checked offscreen. Per the user, small design
  changes skip the perf measurement.

### Collection home: tabs at the top, an Export tab

- User correction: the tabs belong at the very top, with the header and its quick
  actions inside Overview, and Export as its own tab.
- Tabs (top, segmented, as in the request editor): Overview · Source · Authorization
  · Variables · Export.
- Overview: name, contract line and description, New Request / Sync / Environment,
  then health tiles and endpoints.
- Export lists the three exports, each with what it contains and JSON / YAML
  buttons:
  - Effective OpenAPI: the contract with customizations applied;
  - Original OpenAPI: original bytes in the source's own format, a conversion in the
    other;
  - Overlay: the customizations as an Overlay 1.2.0 document, with a note when there
    are none.
  The Export menu is no longer in the header; the toolbar and File menu keep theirs.

### Sidebar: soft glass-style bubbles in the rows

- User request: a more Liquid Glass, bubble-styled sidebar without overdoing it.
- The sidebar and its selection stay native: on macOS 26 they already are Liquid Glass.
  Inside the rows:
  - methods are tinted capsules (`MethodBubble`) instead of colored text;
  - collections show their icon on a small accent-tinted tile, and the name in medium
    weight;
  - folder counts are small capsules (`CountBubble`).
- On a selected row (`backgroundProminence == .increased`) the bubbles turn white
  on a translucent white fill, so blue-on-blue never happens.
- Checked with an offscreen mock of the rows (the real `List` doesn't render
  offscreen), light and dark. Build succeeds.

### Glass tab bars and glass quick actions

- User report (screenshots): the tab pickers in the request editor and the
  collection home, and the home's quick-action buttons, weren't glass. Segmented
  pickers and bordered buttons only get the glass look in toolbars.
- New `GlassTabBar` (DesignSystem): one Liquid Glass capsule holding the tabs, with
  an accent pill (28 %) that slides to the selected tab (`matchedGeometryEffect`,
  0.25 s smooth). Selected tabs are semibold primary, the others secondary, with the
  selected trait for VoiceOver. Before macOS 26 it falls back to the segmented picker.
  Used by the request editor (leading) and the collection home (centered).
- New `View.glassButton(prominent:)`: `.glassProminent` / `.glass` on macOS 26,
  bordered before. New Request is prominent; Sync and the environment menu are glass.
- The sidebar's selection highlight stays native. It's drawn by the system list, and
  replacing it would mean giving up native selection and keyboard navigation.
- Build succeeds. Glass doesn't render offscreen; not yet seen on screen.

### Glass selection in the sidebar; glass Send button

- User request: the sidebar's solid-blue selection and the Send button weren't glass.
- Send (request editor and draft editor) uses `glassButton(prominent: true)`.
- Sidebar: SwiftUI's `List` is an AppKit outline view (`SwiftUIOutlineListView`)
  whose highlight SwiftUI can't restyle. `NativeHighlightRemover`, a zero-size
  `NSViewRepresentable` in the section header, finds that table and sets
  `selectionHighlightStyle = .none`. The selected row instead gets
  `.listRowBackground(SelectionBubble)`: Liquid Glass tinted with the accent (40 %),
  inset 8 pt. Collections, requests and drafts follow the same selection rule as the
  List's binding.
- Probe on the real sidebar: selection still follows the model (row 1 → 4); the
  table keeps `style = .sourceList` and its transparent source-list background; the
  selected row's interior style stays normal, so its text doesn't turn white.
  Keyboard navigation, type-select, VoiceOver and drag & drop are untouched.
- If a future SwiftUI doesn't use an `NSTableView`, nothing is found and the native
  highlight stays.
- Discussed with the user first: a full custom sidebar was the alternative, rejected
  for the keyboard/accessibility/drag-and-drop rework it would need.
- Build succeeds. Glass isn't rendered offscreen; not yet seen on screen.

### Collection bar above the request tabs

- User request: a bar above the request tabs, in the same style, with All first and
  then each collection that has open tabs, to filter and move between collections'
  requests faster. Plus a setting in Appearance: always, with 2 or more collections,
  or off.
- `CollectionTabsBar` (OpenTabsBar.swift): glass bubbles like the request tabs. "All"
  and one chip per collection with open tabs (sidebar order), each with its tab
  count. Context menu on a collection: Show Overview, Close N Tabs.
- Model (`AppModel+Tabs`):
  - `tabCollectionFilter`;
  - `visibleTabs(filtered:)`;
  - `tabCollections`;
  - `showTabs(ofCollection:)`, which returns to the tab last used in that collection
    (`lastActiveTabByCollection`);
  - `requestCloseTabs(inCollection:)` with a new `PendingClose.collection` case for
    unsaved edits;
  - `activeTabId.didSet` → `noteActiveTab()`: opening a request of another collection
    (from the sidebar, say) moves the filter there, so the active tab is never hidden;
  - closing the active tab while filtered picks the next tab from the same collection.
- A filter whose collection has no tabs left shows all; hiding the bar clears it.
- Setting: `PreferenceKey.collectionBar` / `CollectionBarMode` (`always`,
  `multiple` (default), `off`), a radio group in Settings ▸ Appearance.
- Harness: 13 new checks (filtering, last-tab return, filter follows the active tab,
  close within the collection, close per collection, stale filter, modes). All pass.
  App build succeeds. Not yet tried in the GUI.

### Glass label pills; capsule glass buttons

- User report: the method labels (GET, POST…) in the request view weren't glass,
  and all label pills should be; the Send button was a rounded rectangle.
- New `View.glassPill(_:opacity:)`: Liquid Glass tinted with the color, in a
  capsule; a soft capsule fill before macOS 26. Now used by:
  - `MethodPill` (request and draft header; capsule now, 80 % tint, white text);
  - `Badge` (query/path/required/unsaved/status…; 22 %, prominent 35 %);
  - `MethodBubble` (sidebar, 25 %) and `CountBubble` (gray 18 %);
  - the home's per-method counts;
  - the response's language label.
- `glassButton(prominent:)` sets `.buttonBorderShape(.capsule)`: Send, New Request,
  Sync and the environment menu are capsules like the tabs and pills.
- Build succeeds. Not seen on screen (glass doesn't render offscreen).

### Collection bar: longer names

- User request: wider collection pills. The name's maximum width goes from 180 to
  300 pt before it's cut in the middle.

### Syntax highlighting: Xcode palette

- User request: richer, more macOS-like syntax colors.
- `SyntaxHighlighter` uses Xcode's Default theme palette, as dynamic light/dark
  `NSColor`s: keys teal, strings red, numbers blue/yellow, `true`/`false`/`null`
  pink and semibold, XML tags and attribute names in their own colors, comments
  gray, punctuation secondary. YAML: unquoted scalars are strings; `|`, `>`, `&`,
  `*` are punctuation.
- Fix: the JSON scan indexed UTF-16 offsets through `String` characters, so text
  after an emoji was colored at the wrong place. It now scans `Array(text.utf16)`.
- The Body tab's raw schema view is highlighted too.
- Light/dark snapshots checked, including emoji alignment.

### Tabs share the bar's width; request tabs show the path

- User request: collection and request tabs fill the bar and shrink as more open.
- `View.sharedTabWidth(count:min:max:)`: `containerRelativeFrame` gives each tab
  the bar's visible width divided by the tab count, clamped (requests 140–280 pt,
  collections incl. All 120–320 pt). Past the minimum the bar scrolls.
- Request tabs are labeled with the operation's path (`/pet`), not its summary:
  `AppModel.tabLabel(_:)`; drafts keep their name. Method, path and summary are in
  the tooltip; `tabTitle` stays for accessibility.
- Width probe: 3 tabs → 280 pt each, 8 tabs at 900 pt → 140 pt. Build succeeds.

### Settings: System Settings layout, glass sidebar, colored icons

- User report: the blue glyph icons in Settings looked poor, and Settings had no glass.
- `SettingsView` is a `NavigationSplitView`: on macOS 26 the sidebar is the system's
  floating glass panel. The custom HStack/List/Divider and the "Settings" header
  are gone.
- `SettingsTab` gains `title`, `symbol` and `color`. Each row shows a white symbol
  on a colored rounded tile, like System Settings (Appearance indigo, Environments
  green, Import & Export orange, Workspace blue, Shortcuts and About gray, Updates red).
- The window title follows the section (`navigationTitle`), replacing the
  `SettingsWindowTitle` NSView hack.
- Build succeeds. Icon tiles checked in a snapshot; the glass sidebar renders only on screen.

### Red is the default accent

- User decision: Redline's default and first accent color is red.
- `AppAccent` lists `red` first, and `AppAccent.standard` (red) is the default for
  the stored preference and the fallback. A color the user already chose is kept;
  users who never picked one move from blue to red.
- Build succeeds.

### Accent from the design system everywhere

- User report: after switching to red, many highlights stayed blue, especially glass.
- Cause: `Color.accentColor` is the system accent and ignores `.tint`. The active tab
  bubble, the home tab bar's pill, the sidebar selection bubble and collection tile,
  the unsaved dot and badges, the drop indicator, the overview icons, the secret
  lock and the `{{` panel's selected row all used it.
- New `EnvironmentValues.accent` (`@Entry`, default `AppAccent.standard`) and
  `View.appAccent(_:)` (`.tint` + `\.accent`), applied at both scene roots. Every
  `Color.accentColor` now reads `\.accent`; `tabBubble` became a `ViewModifier` to
  read it. `Badge` without a color uses the accent. The completion panel lives in
  its own `NSPanel`, so the accent is passed through `CompletionPanel.show`.
- "Show All Folders" is a plain button in the tint instead of the system link blue.
- Kept on purpose: semantic colors (GET and 3xx blue, external refs), and what
  AppKit draws with the system accent (focus rings, text selection, native list
  selection in Settings ▸ Environments).
- Rule added to CLAUDE.md. Probe: `\.accent` and `.tint` follow `appAccent`. Build succeeds.

### Settings rebuilt on the native TabView

- User report: the Settings sidebar (NavigationSplitView) was buggy; rebuild it
  with a better native tab component, same content.
- `SettingsView` is a `TabView(selection:)` with `.tabItem` labels: the standard
  macOS Settings layout, tabs in the window toolbar (glass on macOS 26), window
  title following the tab. The colored tiles and `SettingsIcon` are gone; tabs use
  outline SF Symbols as the system's own panes do.
- Every pane has the same fixed size (`paneSize`, 720 × 540), so switching tabs
  never resizes the window. Environments fills the pane instead of its own 720 × 440.
- The selected tab is still stored in `PreferenceKey.settingsTab` (the Shortcuts
  menu command opens that tab). Panes unchanged. Build succeeds.

### Drag to reorder tabs; close a collection's tabs from the collection bar

- User request: drag tabs in both bars to reorder them; right-click a collection
  chip to close all its tabs.
- `View.reorderable(id:dragging:move:)`: `onDrag` + a `DropDelegate`, Safari-style
  live reordering (the other chips make room as the dragged one passes, animated).
  Each bar keeps its own `dragging` state, so chips only move among their siblings.
  The payload is an app-private type, `dev.redline.app.tab` (declared in Info.plist,
  `.ownProcess`), so a tab dropped on a text field inserts nothing.
- Model: `moveTab(_:onto:)` moves within `openTabs` (in a filtered bar the other
  collections' tabs keep their order); `moveTabCollection(_:onto:)` stores
  `tabCollectionOrder`. `tabCollections` follows it, then the rest in sidebar order;
  a reopened collection keeps its dragged place, a new one goes last. "All" stays first.
- Context menus: "All" closes every tab; a collection chip offers "Close All n
  Tabs" first, then "Show Overview".
- Harness: 9 new checks, all pass. App build succeeds. Dragging itself not tried in
  the GUI.

### README for the community, with screenshots

- User request: an open-source README, best practice, no version references.
- Rewritten: tagline and badges (license, platform, SwiftUI, latest release), hero
  screenshot, why Redline, features grouped (import, requests, organize, variables,
  sync, export), install with the Gatekeeper note, three-step quick start, keyboard
  shortcuts (checked against `RedlineCommands`), data and privacy, build from source,
  project layout, contributing, security, license. The release script moved out of
  the README; contributors are pointed to RELEASING.md.
- Screenshots in `docs/screenshots/` (request with response, collection home),
  captured from the real `ContentView` in an on-screen window that never becomes key
  (probe `SHOW` mode, a demo workspace importing Petstore and APIs.guru by URL, one
  real send). Dark only for now; the user will replace them later.

### Open tabs survive quitting and closing the window

- User request: keep the open tabs across app quit/relaunch and window close/reopen.
- Window close/reopen: `AppModel` lives in the `App` struct, so its tabs already
  outlive the window (a `WindowGroup` app keeps running with no window). Quitting
  lost them.
- New `TabSession` in the workspace's `session.json` (UI state only, kept out of
  `workspace.json`): tab ids and collections in order, the active tab, the
  collection filter and the collection bar order. `didSet` on those four properties
  schedules one save per run-loop turn (`scheduleTabSessionSave`).
- `restoreTabSession()` runs at launch after the first collection is selected: it
  rebuilds each tab from the collection's current reference or draft (a removed one
  is skipped, a retargeted one shows its current method and path), reopens the
  active tab and restores the filter. Unsaved edits are not part of the session.
- Harness: 8 new checks (order, active tab, filter, collection order, round trip,
  stale tabs dropped, missing active tab, no file). All pass. App build succeeds.
  Not yet tried by quitting the real app.

### Release script: no README version edit

- The README no longer names a version (it links to the latest release), so
  `scripts/release.sh` would have stopped at "Could not update the README release
  paragraph". It now updates only the project's version settings and commits only
  the project file.

### Sparkle "Version History" opens the releases page

- User report: the update window's Version History link downloaded a file instead
  of opening the release page.
- Cause: the appcast had no `sparkle:fullReleaseNotesLink`, so Sparkle fell back to
  `releaseNotesLink`, the signed `Redline-<version>.md` asset, which GitHub serves
  as a download.
- `scripts/release.sh` now adds `fullReleaseNotesLink` =
  `https://github.com/<repo>/releases` to every appcast item, before the feed is
  signed. Since the script rewrites every historical item, the next release fixes
  the link for all versions in the feed. Checked on a copy of the live appcast:
  every item gets it, `xmllint` passes.

### A request body can be removed

- User report: a body added to a request (a GET, say) couldn't be unset.
- Cause: `OperationPatch` could only set a body; clearing the editor saved `""` as
  the example, and the request kept sending a body (`httpBody` was set even when
  empty), so a GET kept failing.
- Engine: `OperationPatch.removesBody`. On a created operation it drops
  `requestBody`; on a provider operation it removes only the Overlay's body actions
  (`removeActions(under: …['requestBody'])` + the `requestBody` key of the operation
  update), so a body the provider declares comes back as the contract has it, and
  one the Overlay added disappears without a trace. 4 new ContractKit tests (143 pass).
- App: a cleared (blank) body edit saves as `removesBody` and sends no body, instead
  of falling back to the saved one. `RequestBuilder` and the edited-URL composer
  never set an empty `httpBody`. The Body tab has a **Remove Body** button and says
  what saving will do (remove, or restore the contract's body);
  `sourceDeclaresBody` tells the two apart from the cached snapshot.
- Harness: 10 new checks (GET body set, sent, saved, cleared, removed with no Overlay
  trace; provider body restored). All pass. App build succeeds.

### GET requests can send a body

- User request: allow a request body on GET APIs.
- URLSession refuses it on Apple platforms: a GET with `httpBody` (or a body
  stream) fails with -1103 "resource exceeds maximum size". An empty GET body, HEAD
  with a body and DELETE with a body all go through. Checked with a probe.
- `CurlTransport` (ContractKit): `RequestExecutor.execute` routes a GET with a
  non-empty body to `/usr/bin/curl`; everything else stays on URLSession.
  - Nothing secret on the command line (`ps` shows it): URL, method, headers and
    options go in a curl config file, the body in another, both 0600 in a 0700 temp
    folder removed when the request ends. `--disable` ignores `~/.curlrc`.
  - Follows redirects, decompresses, honors the request timeout; headers come from
    the last block of the dump (redirects, `100 Continue`); the status from
    `%{http_code}`; no declared Content-Type means none is sent.
  - Cancellation terminates curl; common exit codes become plain errors.
  - Not covered: curl ignores the system proxy settings.
- 6 ContractKit tests (149 pass). Live check against httpbin: method GET, body and
  quoted headers intact, bad host error, cancel after 0.8 s, no temp files left.
  App build succeeds.

### Auth fields take variables, secret or not; `{{` hint without variables

- User request: use (secret and plain) collection variables in the Auth tab, and in
  the API key's header name. User report: typing `{{` showed no completion.
- Send already resolved `{{name}}` in every auth field (`applyAuth`), but the token,
  password and API key value were bare `SecureField`s: no completion, nothing visible.
- New `SecretField`: a raw secret stays masked (eye to show it); a value that is just
  a `{{name}}` reference is shown as typed (it names the secret, it isn't one); the
  `{{ }}` menu lists the variables, secret (Keychain) ones first, then the others,
  for the current collection and active environment; the masked field has `{{`
  completion too. Used for bearer token, basic password, API key value.
- API key header name: a `VariableTextField`, and `applyAuth` now substitutes the
  name too (test added; 149 ContractKit tests pass).
- `{{` with no variables at all used to show nothing, which read as broken: the
  panel now opens with a "No variables yet" hint saying where to add them; there,
  only Esc is the panel's, every other key goes to the field. With variables that
  don't match, it still stays hidden.
- App build succeeds. Not tried in the GUI (completion in a SecureField's field
  editor is expected to work, untested).

### Hover a request tab to preview it

- User request: with many tabs open, hovering one should show what request it is.
- `TabChip` opens a popover after 600 ms of hover (closed on leave, on click, and when
  the tab list changes). `TabPreview` shows the method and full path, the summary when
  it differs, a draft's URL or an unsaved URL edit, the collection, the last response
  (status, time, size, how long ago; or the error; or "Not sent yet") and "Unsaved
  changes".
- `RequestRun` records `finishedAt` for the "how long ago".
- App build succeeds. Offscreen snapshots can't render the glass pill and clipped the
  card, so the layout is only checked in parts; not tried in the GUI (whether the
  popover takes focus from the editor is untested).

### Query parameters typed in the URL show in the Query section

- User request: a query parameter typed in the request's URL should appear in the
  Query params section.
- Before, a query typed in the URL lived only in the URL edit until ⌘S; the section
  didn't show it, and editing the section while the URL was edited didn't reach the
  URL (Send uses the edited URL as typed).
- `mutateEdits(for:operation:)` keeps the two in step, used by the editor and the
  parameter cards:
  - URL → section: each name in the URL sets a declared parameter's value (left
    unedited when it is the example or default the URL already showed) or an added
    one; added ones the URL stops naming are removed (so typing `?li`→`?lim` renames,
    not accumulates). Declared ones stay, they are the contract's. Values that are
    still what their `{{variable}}` text resolves to keep that text (rule 8).
  - Section → URL, only while there is a URL edit: the changed parameters are
    rewritten in the URL's query (in place, appended, or dropped, percent-encoding
    `% & # + space`); the rest of the text stays as typed. Without a URL edit the URL
    is already built from the parameters.
- 17 harness checks (typing, renaming, declared vs added, section edits/adds/removes,
  encoding round-trip, fragment, save keeps each once); all pass. App build succeeds.
  Not tried in the GUI.

### Tab preview: no footer, 200 ms

- User feedback: the collection name and the last-response line meant nothing in the
  preview; removed both (and the divider). It keeps the method and path, the summary,
  an unsaved URL, and "Unsaved changes". `RequestRun.finishedAt` went with it.
- Hover delay 600 → 200 ms (user's choice). App build succeeds.

### Settings ▸ Appearance ▸ Tabs: hover preview options, collection bar redesigned

- User request: make the tab preview configurable (on/off, delay 200 / 300 / 600 ms)
  in Appearance, and redesign the collection bar setting ("ugly, not designed").
- New prefs `redline.tabPreview` (default on) and `redline.tabPreviewDelay`
  (`TabPreviewDelay`, default 200 ms). `TabChip` reads both; turning the preview off
  closes an open one and brings back the plain tooltip with the full path (the
  tooltip is empty while the preview is on, so the two never stack).
- Appearance gets a "Tabs" section: a small sketch of the tab area that follows the
  settings (collection bar row when it would show, the tabs, the hover card over a
  faint editor, animated), then Collection bar as a segmented control with short
  labels (Always / With 2+ collections / Never), "Preview on hover" switch, and
  "Preview delay" segmented (disabled when off). The footer explains the current
  choice (`CollectionBarMode.explanation`) instead of a fixed paragraph. Pretty-print
  moved under a "Responses" header, as a switch.
- Checked by rendering the pane offscreen, light and dark, on and off. App build
  succeeds, harness passes. Not tried in the GUI.

### Toolbar flicker

- User report: the toolbar (+, environment, sync…) flickers, while moving the window
  and sometimes with nothing happening.
- Likely causes found in the code (not reproduced; the app wasn't run):
  - Both toolbars were built from bodies that re-run often. `MainToolbar` read
    `model.clientData` (environments), and `clientData` changes on every poll stamp,
    tab move, expand/collapse or rename. Its `ContentView` root also read
    `projection` for the subtitle. The sidebar's + item was attached to the list,
    whose body reads the whole collection tree. Each re-run re-diffs the toolbar
    items and AppKit re-lays out their glass.
  - Every background poll toggled `isSyncing`, which swapped the Sync item between
    a Label and a ProgressView: a size change of the whole glass group, once a
    minute for collections with polling on.
- Fix: `MainToolbar` reads nothing; each item is its own view reading only what it
  shows. Sync keeps one label and spins its icon (`symbolEffect(.rotate)`). The
  window title and subtitle moved to `DetailColumn`. `SidebarView` is now a shell
  (toolbar +, search, column width) over a private `SidebarList` with the rows and
  dialogs.
- Flicker during a window drag may partly be the system's Liquid Glass; if a Finder
  window's toolbar shimmers the same way, that part isn't the app's.
- App build succeeds. Not tried in the GUI.

### AWS Signature (SigV4) auth; optional certificate verification

- User request: support AWS Signature in Auth, for internal APIs behind API Gateway
  IAM auth (signed with temporary credentials: access key, secret, session token).
- `AWSSignatureV4` (ContractKit, CryptoKit): `AWS4-HMAC-SHA256` in the
  `Authorization` header, `X-Amz-Date`, `X-Amz-Security-Token` with a session
  token, `X-Amz-Content-Sha256` for S3. Signs every request header except ones a
  client or proxy may change (`user-agent`, `expect`, `x-amzn-trace-id`), plus host.
  Canonical path as the AWS SDKs build it (the sent path encoded once more; S3
  decoded then encoded once), query encoded and sorted. Region/service may be blank
  for an `amazonaws.com` host (inferred); otherwise a readable error.
- `AuthProfile.awsSignature`; `applyAuth` now throws and runs last everywhere:
  `RequestBuilder.build` set the body after auth, and `send` changed the method
  after building; both now happen before signing.
- Keychain storage (`StoredAuth` type `awsSignature`), the Auth tab form (access
  key, secret, session token, region, service, all with `{{variables}}`), Postman
  `awsv4` import. Picker labels shortened (Bearer, API Key) for the sixth option.
- Checked: AWS's published examples (get-vanilla, IAM ListUsers) byte for byte; 5
  requests identical to an internal team script's signer (dummy keys, fixed clock);
  curl `--aws-sigv4` identical except encoded paths, where curl 8.7 encodes once
  and the SDKs (and that script) twice — we follow the SDKs.
- Settings ▸ Workspace ▸ "Verify server certificates" (on by default). Off accepts
  any server certificate (URLSession task delegate; curl `insecure`), for servers
  signed by a company CA this Mac doesn't trust. Checked against a local
  self-signed HTTPS server: refused when on, accepted when off, both transports.
- 160 ContractKit tests pass; app builds. Not tried in the GUI. Not done: cURL
  import of `--aws-sigv4`, a Postman awsv4 import test.

### Smaller release: Apple silicon only, stripped

- User request: build for arm only and reduce the download size.
- v0.1.4 measured: 22 MB app / 8.4 MB DMG. Main binary 18 MB = two 9 MB slices
  (x86_64 + arm64), each mostly symbol table (`__LINKEDIT` 5.8 MB of the arm64
  slice): `xcodebuild build` never stripped. Assets.car 1.9 MB (icon, 1.2 MB of
  it the 1024 px PNG). Sparkle.framework 2.7 MB, universal.
- `release.sh`: `ARCHS=arm64`, `generic/platform=macOS`, `DEPLOYMENT_POSTPROCESSING`
  + `STRIP_INSTALLED_PRODUCT` (the dSYM is still written first), and a guard that
  the binary is arm64 only. Sparkle 2.10.1's `generate_appcast` marks an
  arm64-only build `sparkle:hardwareRequirements` arm64, so Intel Macs stay on
  0.1.6 rather than updating to an app that can't launch.
- README and the release's install note say Apple silicon; 0.1.6 is the last
  Intel release (it was cut before this change).
- DMG compressed with LZMA (`ULMO`) instead of zlib (`UDZO`).
- Measured with release.sh's exact flags (unsigned): binary 18.1 → 3.5 MB, app
  22 → 8.1 MB, DMG 8.4 → 3.8 MB (UDZO 4.8, ULFO 4.5, ULMO 3.8). dSYMs still written.
- Not done: Sparkle stays universal (thinning it means re-signing its XPC
  services and helper app); the icon PNGs are already 8-bit, shrinking them
  further is lossy.

### Tab bar: fast clicks no longer swallowed by the hover preview

- User report: clicking quickly through request tabs is blocked by an animation.
- Cause (from the code; not reproduced in the GUI): the hover preview was a
  SwiftUI `.popover`. With a 200 ms delay one was open almost every time the user
  clicked another tab, and a click outside an open popover only closes it (with
  its fade-out), so the click never reached the tab.
- The preview is now `TabPreviewPanel`: a borderless, non-activating child panel
  with `ignoresMouseEvents`, under the tab (position from the chip's NSView via
  `ScreenAnchor`). On macOS 26 it is an `NSGlassEffectView`, before that the
  popover material. It can't receive clicks, so it can't eat one.
- A click hides the preview and suppresses it on that tab until the pointer
  leaves (both the label button and the chip go through `select()`). Moving from
  one previewed tab to the next shows the next at once, like tooltips (`isWarm`:
  one is showing, or one hid less than 0.4 s ago).
- App build succeeds. Not tried in the GUI: the glass look of the panel and the
  feel of the warm hand-off are unverified.

### Animations: an app-wide speed setting, and fast motion where things appear

- User asks: a fast, nice animation for the tab preview card, a look for other
  places that could use quick animations, and a setting to choose the speed (Off,
  Faster, Fast) with a designed Appearance section.
- `MotionSpeed` (Preferences): off / faster (0.1 s) / fast (0.2 s, default),
  stored at `redline.motion`. Every animation in the app goes through it:
  `withMotion { }` instead of `withAnimation`, and `.motion(value:)` instead of
  `.animation(_:value:)`. "Off", or the system's Reduce Motion, means no animation.
- Preview card (`TabPreviewPanel`): fades in while sliding 4 pt from the tab,
  glides to the next tab during a warm hand-off, and fades out. A show during
  the fade-out cancels it (generation counter). Durations scale with the speed
  (Fast 0.14 s in / 0.16 s glide / 0.1 s out, Faster half that); Off shows and
  hides at once; Reduce Motion keeps the fade and drops the slide.
- New motion: tabs scale in/out on open and close while the others make room;
  the unsaved dot scales in; the status toast slides up and fades (its
  transition existed but nothing animated it); the Send spinner; the response
  body fades in when it has rendered; the headers list fades; the status code
  and duration roll (`numericText`).
- Routed through the setting: tab scroll and reorder, sidebar expand, the glass
  tab bar pill, the Settings tabs sketch.
- Settings ▸ Appearance ▸ Motion: a looping sketch of the tab bar that plays at
  the chosen speed (pointer moving across tabs, preview card following, a tab
  opening and closing), a speed badge, an Off / Faster / Fast segmented control,
  and a footer.
- Skipped on purpose: the collection and tab bars appearing (they come with a
  content switch, and animating the column would animate the editor too);
  query cards while typing (distracting); the Sync spin (it means "working").
- App build succeeds. Not tried in the GUI: the feel of each animation and the
  sketch's layout are unverified.

### Sidebar: smoother with many expanded requests

- User report: with many requests expanded the sidebar is a little laggy, less
  smooth than with few.
- Causes, from the code (not profiled in the GUI):
  - Every request row read selection, dirty keys, last statuses, the selected
    source and the operation index itself. A click, a Send or a save therefore
    re-ran every row's body, with its drag, drop and context-menu modifiers.
  - The tree was nested `Group { header; if expanded { ForEach … } }`, so the
    List had to build every subtree to know its rows.
  - Expanding a big folder animated the insertion of every row.
- Now:
  - `sidebarRows(searchText:isExpanded:)` (CollectionTree) flattens the tree
    into `SidebarRow`s, one per List row, keeping the old semantics (unset means
    open; search opens everything, filters, and counts only matches).
  - `SidebarRows` is a single `ForEach` and the only view that reads that model
    state; rows get plain values (selected, dirty, status, summary, has remote)
    and are `Equatable`, so a change re-renders only the rows whose values
    changed. Menu actions look the operation or items up when they run.
  - Collection headers carry the collection without its items, so a header
    compares only what it shows.
  - Opening or closing a subtree of more than 40 items no longer animates the
    rows; the chevron always turns.
- Harness: 13 checks on the flattening (order, depth, parent folder, counts,
  collapse, default-open, search). App build succeeds. The gain is unmeasured:
  not tried in the GUI.

### Sidebar: clicking a request opens it again; double-click animates

- User report after the sidebar flattening (51649a3): clicking a request in the
  sidebar no longer opens it, and double-clicking a folder opens or closes it
  without the animation.
- Cause (from the code, not reproduced in the GUI): with one row per `ForEach`
  element, the List selects by the `ForEach` id. Request rows had the id
  `request:<id>` while their tag, and the selection setter, use the reference
  id, so a click selected nothing. Collections (`collection:<id>`) and drafts
  (`draft:<id>`) matched their tags by chance, which is why only requests broke.
- `SidebarRow.id` is now each row's selection tag; a harness check pins it.
- Double-click goes through the same toggle as the chevron: it animates for
  subtrees of up to 40 items (bigger ones open instantly, as with the chevron).
- App build and harness pass. Not tried in the GUI.

### Sidebar: the glass selection bubble is back; expanding animates at any size

- User report: after the flattening, the selected sidebar row has no glass
  bubble. (And: optimizations must never drop a feature.)
- Cause (from the code, not reproduced in the GUI): the rows set their
  `.tag` and `.listRowBackground(SelectionBubble)` inside their own body, and the
  rows are wrapped in `.equatable()`; the List no longer saw those row traits,
  and the native highlight is switched off, so nothing showed. (Selection still
  worked only because the row ids equal the tags.)
- `sidebarRow(tag:selected:)` now sets both on the List row itself, in
  `SidebarRows`, outside `.equatable()`. The rows no longer take `selected`,
  so a selection change re-renders that modifier, not the rows.
- Reverted the 40-item limit on the expand animation (it dropped the animation
  for big folders): opening and closing animates at any size again, as before.
- App build succeeds. Not tried in the GUI.

### Folder overview

- User asks: selecting a folder in the sidebar opens an overview like the
  collection's, with the requests it holds; the collection's tabs (source,
  auth, variables, export) aren't needed for a folder.
- Model: `selectedFolderId` (cleared by opening a request or draft, selecting a
  collection, clearing the selection, or deleting the folder or a parent),
  `selectFolder(_:collectionId:)` (selects the collection only when needed, so
  switching between folders of one collection doesn't reload its overlay), and
  `currentFolderPath` via `folderPath(to:)` (CollectionTree).
- Sidebar: folder rows are selectable (`folder:<id>` tag, the glass bubble);
  their menu has Show Overview. Chevron and double-click still open and close.
- `FolderOverviewView` (ContentView shows it after a request or draft, before
  the collection's home): header with a breadcrumb (collection and parent
  folders, each clickable) and the OpenAPI tag's description for top-level
  folders; quick actions New Request Here, New Subfolder, Rename; tiles for
  requests (here / in subfolders), subfolders, unsaved, last responses; the
  requests via `EndpointsSummary`, now taking items + folder, with the folder's
  own requests first and open.
- Collection overview unchanged (same groups, names and order).
- Harness: 6 checks on folder selection. App build succeeds. Not tried in the
  GUI.

### Selection highlights fade

- User asks: the selection highlights in the sidebar and the tab bar should
  fade in too.
- Sidebar: `SelectionBubble` keeps a container and fades the glass bubble in
  on the new row and out on the old one (`.transition(.opacity)` +
  `.motion(value: selected)`).
- Tab bar and collection bar: `TabBubble` animates the accent tint of the
  active chip (`.motion(value: active)`), glass on macOS 26, fill before.
- Both follow Settings ▸ Appearance ▸ Motion (Off: instant). App build
  succeeds. Not tried in the GUI: if the List rebuilds a row's background view
  rather than updating it, the sidebar fade may not show.

### Response panel: tabs, the sent request, line numbers

- User asks: improve the response panel's UX and UI the way common API
  clients do (line numbers as an example), and let it show the request as
  sent, recorded per request.
- `SentRequest` (App/Model): taken in `execute` right after the request is
  built (after variables, auth, signing), stored on `RequestRun.request`, in
  memory only (it holds credentials). Both `send` and `sendDraft` get it. A
  build failure has none ("Not sent" with the error). Sorted headers, body as
  text or binary size, query items, `curl` with the real values.
  `SensitiveValue` masks credential header and query values by name (exact
  names plus token/secret/key/auth/session fragments) for display only.
  `HTTPStatus` reason phrases and durations; `LineNumbers` counts `\n` code
  units (CRLF-safe).
- `ResponseView`: one glass bar with `GlassTabBar` (Body | Headers n |
  Request), then the status pill ("200 OK"), time (sent time in its tooltip)
  and size, then the tab's actions. Body: error banner, "no body", or the code
  view with a line-number gutter beside a single `Text` (selection still spans
  lines); Wrap lines (`redline.responseWrap`, off by default so numbers show)
  hides the gutter; pretty/raw, copy, save to file. Headers: an aligned,
  selectable table with copy menus and copy-all. Request: method + URL (final
  URL on redirect), query parameters, headers, body; secret values masked
  until the eye button (reset for each response); Copy as cURL, Copy URL.
  Sending: a Cancel card over the dimmed previous response, or alone.
- Kept: pretty toggle and its setting, copy body with toast, language badge,
  error text, off-main rendering with the run guard and spinner, the rolling
  status and time, the fade-in, the empty state, both host views.
- Changed on purpose: the body no longer wraps by default (line numbers);
  Wrap lines brings wrapping back.
- Harness: 15 checks (snapshot, masking incl. query, phrases, durations, line
  counts incl. CRLF). App build succeeds. Not tried in the GUI.
- Next: find in the body (⌘F), a send history per request.

### Code panel: the request as cURL and common languages

- User asks: a code menu, cURL first plus common languages, with the
  conversion isolated in one class.
- `CodeSnippetGenerator` (ContractKit/Export/CodeSnippets.swift): pure, takes a
  `SnippetRequest` (method, URL, ordered headers, body; or a `URLRequest`) and
  writes cURL, HTTPie 3 (`--raw`), the raw HTTP/1.1 message, JavaScript
  fetch, Python requests, Swift URLSession, Go net/http. String literals are
  escaped per language (C-like `\uXXXX`, Swift `\u{X}`), shell words
  single-quoted. 9 Swift Testing tests (golden output per language, escaping,
  from `URLRequest`).
- `CurlFormatter` now delegates to it (same output, so the existing "Copy as
  cURL" items and the Request tab's copy are unchanged).
- `send` builds through `requestBuilder(for:key:auth:)`, which the Code panel
  reuses via `currentSnippetRequest(includeAuth:)`, so the code is exactly the
  request Send would issue (variables filled in, auth and signing applied).
  Drafts go through `RequestComposer.draftRequest` as Send does.
- UI: `CodeSnippetButton` (`</>`) before the request menu, in both the request
  and draft editors; a popover with the language picker (remembered,
  `redline.codeLanguage`), line-numbered selectable code, "Include
  authorization" when auth is set, a footnote (credentials, AWS expiry), and
  Copy (⇧⌘C). Built in `.task(id:)`, never in `body`.
- Kept: the menus' "Copy as cURL" items.
- ContractKit: 160 XCTest + 9 Swift Testing pass; harness passes (2 new
  checks); app build succeeds. Not tried in the GUI.

### Paste cURL into a request; arrow keys in the add menu

- User asks: ⌘T then ⌘V with a cURL command on the clipboard should paste it
  into the new request; and ↑/↓ navigation in the ⌘N add menu.
- `applyCurl(_:toRequest:operation:)` (AppModel+Drafts): parses with
  `CurlRequestParser` and writes the request's unsaved edits, as typing would
  (method, URL with query sync, declared headers' values, added headers, body
  and media type from Content-Type or JSON detection). Authorization goes to
  the request's auth (Keychain), as the cURL import does.
- The URL field's binding spots a paste of a cURL command
  (`ImportInput.pastedCurl`: the clipboard is valid cURL and the field now
  contains its start, which typing never does) and applies the clipboard's
  text, since a single-line field may flatten its line breaks.
- ⌘T sets `pendingURLFocus`; the editor focuses its URL field once the new
  request shows (`VariableTextField` takes an optional focus binding), so ⌘V
  goes in.
- Add menu: the actions are rows (New Empty Request ⌘T and New Request… ⇧⌘N
  listed directly instead of a submenu, same actions); ↑/↓ on the field move a
  highlight, Return runs it (with none highlighted Return still imports), the
  pointer highlights too; the field is focused on open.
- Harness: 12 new checks (applyCurl edits, auth, dirty; paste detection vs
  typing). App build succeeds. Not tried in the GUI: whether programmatic
  focus selects the URL so ⌘V replaces it (if not, the paste still applies,
  since the field only has to contain the command's start).

### OpenAPI 3.2

- User asks for OpenAPI 3.2.0 support.
- ContractKit `OperationLocation` is the single place that knows where an
  operation lives: the fixed path-item fields (`get` … `trace`, plus 3.2's
  `query`) or `additionalOperations['<METHOD>']` for any other method, case
  kept as sent. Projection, `operationTarget` (and so property/parameter
  targets), reconciliation (identity and diff), workspace authoring
  (`setCreatedOperation` / `removeCreatedOperation`) and the app's key-path
  lookups all go through it. `wireMethod` uppercases standard methods only.
- Projection accepts 3.2.x. QUERY and custom methods are projected in 3.0/3.1
  documents too (a ⌘T request switched to QUERY lives in a 3.1 workspace
  document and must not vanish), with a "needs OpenAPI 3.2" diagnostic. A
  custom entry naming a standard method is ignored with a diagnostic (the spec
  forbids it).
- Media Type Objects are `$ref`-resolved (3.2 `components.mediaTypes`).
  Examples fall back to `dataValue` / `serializedValue` (`ExampleValue.of`).
- `in: querystring` parameters: reported as a diagnostic (write the query in
  the URL); not filled in yet.
- Import: 3.2 tag `parent` nests folders (a parent folder is created even when
  it tags nothing itself; unknown parents and cycles stay top level). Folder
  overview shows the tag description for nested folders too.
- Method menus offer QUERY (teal pill) and keep an imported custom method in
  the list. Settings shows "3.0 / 3.1 / 3.2".
- Workspace documents stay `3.1.0`, so exports of app-made collections still
  validate with 3.1 tools.
- Checked on the wire: URLSession sends QUERY and COPY with their bodies
  (loopback listener). 9 new XCTest; 169 XCTest + 9 Swift Testing pass;
  harness passes; app build succeeds.

### Response panel: Response | Request first

- User: Body, Headers and Request in one tab bar mixed two subjects.
- The bar is two rows. Row 1: a Response | Request switch, then the status,
  time and size (they describe the exchange). Row 2: on Response, Body |
  Headers as underline sub-tabs (`SubTabBar`, new in the design system) with
  their actions; on Request, when it was sent, with reveal, Copy as cURL and
  Copy URL. Every new response opens on Response. Nothing removed.
- App build succeeds. Not tried in the GUI.

### Sidebar follows the selection

- User asks: switching tabs in the tab bar should scroll the sidebar,
  animated, so the highlighted row is in view.
- `SidebarList` sits in a `ScrollViewReader`; on a selection change it calls
  `scrollTo(target, anchor: nil)` inside `withMotion` (follows the Motion
  setting): the minimum scroll, so a visible row (e.g. one just clicked)
  doesn't move.
- `sidebarScrollTarget(for:searchText:isExpanded:)` (CollectionTree, pure):
  the row itself, or the nearest shown folder / collection when a collapsed
  one hides it. Expansion state is never changed.
- Notes for this batch moved to `notes/0.3.0.md` (user: these changes are
  0.3.0).
- Harness: 5 new checks (plus 5 for 3.2 tag nesting); app build succeeds.
  Not tried in the GUI: whether List's scroll animates on macOS.

### Sidebar reveal scrolls exactly; response empty state

- User: revealing a far row (top to the very bottom) stopped short of it.
  SwiftUI's `scrollTo` places never-drawn rows by estimated heights. The
  sidebar now scrolls its AppKit table itself (handed over by
  `NativeHighlightRemover`): the row's real rect, an 8 pt margin, the
  toolbar/search inset, clamped to the document (`SidebarScrollGeometry`,
  pure); animated with `NSAnimationContext` at the Motion speed (instant when
  Off / Reduce Motion), and checked again once the animation ends. Falls back
  to `scrollTo` if the table's rows don't line up with the List's.
- User: before the first send the panel still had the old bar. The empty
  state keeps the two-row layout (Response | Request, Body | Headers, "Not
  sent yet" where the status goes) and each tab says what it will show, with
  a Send button.
- Harness: 5 geometry checks; app build succeeds. Not tried in the GUI.
- Follow-up (user: the empty state floated left): the response content area
  aligns top-leading for code, so the empty states ("No Response Yet" etc.
  and "Not Sent") take the full area and center.

### Markdown descriptions

- User: OpenAPI descriptions use Markdown a lot (PokéAPI's `info.description`
  has headings and links) and the overview showed it raw, cut at 3 lines.
- `MarkdownBlock` (App/Model, pure, cached per text): headings (ATX and
  setext), paragraphs, bullet and numbered lists, quotes, fenced code, pipe
  tables (as monospaced code) and rules. Inline syntax (bold, italic, code,
  links) goes through `AttributedString(markdown:)`, inline only.
- `MarkdownText` view: renders the blocks; with `collapsedHeight` a long text
  shows its start fading out with Show More / Show Less (measured with
  `onGeometryChange`, so short texts get no button). Links use the app accent.
- Used for the collection overview (`info.description`) and the folder
  overview (tag description), replacing the 3-line `Text`.
- Docs tab: the request's description shows rendered; a click opens the
  Markdown source editor (monospaced, focused); leaving the field, Done or Esc
  shows it rendered again. Empty: "Add a description (Markdown)…". Resets per
  request with the editor's other state.
- Harness: 4 parser checks (PokéAPI's description, every block kind, edge
  cases). App build succeeds. Checked rendering in captured windows (PokéAPI
  overview and Docs); the click-to-edit switch is not tried in the GUI.

### README screenshots refreshed

- User: fresh screenshots, without their own APIs, and not the Petstore
  server (it returned 500). Demo data only: PokéAPI (imported by URL, has a
  server) with a real 200 from `GET /api/v2/ability/`, plus APIs.guru as a
  second collection, in a temporary workspace with in-memory secrets.
- Captured from the real `ContentView` in a window that never becomes key
  (scratchpad shots tool, `SHOW` mode, file list rebuilt from App/). They
  show the 0.3 response panel and the Markdown descriptions. Resized to
  1600 px; the hero image's alt text names PokéAPI.

## 2026-12-16

### Smoothness and long-running responsiveness pass

- User: the sidebar doesn't scroll smoothly, and the app turns sluggish after a
  day in the background. Constraint: no UI/UX change; internals only.
- Evidence: the installed app had run for 22 h. Both polled collections point at
  an internal host, and their `lastPolledAt` was stuck at the previous afternoon.
  Every poll failed (off VPN), and `lastPolledAt` only moves on success, so each
  60 s tick retried both. Every retry also parsed the old snapshot on the main
  actor before fetching: a release-build bench timed the 474 KB YAML at about
  93 ms. That stall ran once a minute, all day. RSS was a normal 129 MB, so this
  is recurring main-thread work, not a memory leak. The hardened build can't be
  attached to for heap/sample.
- Polling (`AppModel+Sync`): an in-memory `pollAttemptAt` per collection. A due
  check takes the later of success and attempt, so a failing remote waits a full
  interval; nothing extra is written to `workspace.json`. The old snapshot is
  parsed only when a fetch brings new content. The new one goes through the
  snapshot cache, and `refreshEffective` reuses it. A repeated identical
  background failure no longer re-assigns `statusMessage`.
- Snapshot cache keeps only current snapshots: history stays on disk, not as
  parsed trees in memory.
- `RemoteFetcher`: the SSRF `getaddrinfo` check (blocking, slow when DNS is
  unreachable) runs on a dispatch queue, not a Swift concurrency thread.
- Main menu: `RedlineCommands` no longer reads model state in its body. Send,
  Save, Close Tab(s), Sync and Export are small views, so a keystroke (Save reads
  `activeURLConflict` → pending edits) or a poll (`isSyncing`) re-renders one
  item, not the whole menu bar.
- Sidebar: `SidebarRows` reads the Animations preference once and hands the
  animation to each row's `SelectionBubble`. Before, every realized row created
  its own `@AppStorage` observer plus an environment read while scrolling.
  `NativeHighlightRemover` skips the superview walk and async hop once its table
  is known.
- `CompletionPanel.hideNow` also cleans up when `hidesOnDeactivate` already hid
  the panel. Before, it left its key and mouse event monitors installed and the
  panel attached to the window.
- Not changed (it would change the look): every request row's `MethodBubble`
  and folder `CountBubble` is its own Liquid Glass effect. That is likely the
  biggest remaining per-row scroll cost; a flat tinted capsule would be cheaper.
- ContractKit tests pass; app Debug build succeeds. Not yet checked by
  scrolling a large sidebar in the GUI or by leaving the app running overnight.

### CI release workflow

- User: a GitHub Action that creates the Sparkle release, started with a title and
  a description.
- `.github/workflows/release.yml` (manual `workflow_dispatch`: version, title,
  description, dry run) runs `scripts/release.sh` on `macos-26`. It imports the
  signing certificate into a temporary keychain, writes the Sparkle key to a file,
  and always removes both at the end.
- `scripts/release.sh`: `RELEASE_TITLE` (release title), `SPARKLE_KEY_FILE`
  (`--ed-key-file` for `generate_appcast` and `sign_update`, instead of the
  Keychain prompts), `RELEASE_SIGN_IDENTITY` (manual signing with that identity),
  `RELEASE_DRY_RUN=1` (stop before commit/tag/push/release). Without them it works
  as before.
- `scripts/setup-release-ci.sh` sets the four repository secrets from the Mac that
  holds the Sparkle key and the certificate.
- The release is published last, with its assets: the app's feed is the latest
  release's `appcast.xml`.
- Checked: shell syntax, workflow YAML, bash 3.2 idioms. A dry run on the runner is
  the real check (Xcode version on the image, signing with the imported identity).

### Release workflow starts from a published GitHub release

- User published v0.3.2 from the GitHub page and no runner started: the workflow
  only had `workflow_dispatch`, and a published release doesn't trigger that. The
  intended flow is to publish a release with its title and description and have
  that start the build. Meanwhile the release had no assets, so the app's feed
  (latest release's `appcast.xml`) was broken.
- `release.yml` now also runs on `release: published` (checks out `main`, takes the
  version from the tag). `release.sh` has an attach mode for a release that already
  exists with no DMG: it takes the release's description as the notes, builds,
  commits the version bump, moves the tag onto that commit (force), uploads the
  files with `--clobber` and appends the Install note to the description, keeping
  the title. A release that already has its DMG is refused. The previous release is
  found with `git describe --exclude <tag>`, since the tag being released may
  already exist.
- Manual run is kept for re-running a release that has no build, and for creating
  one when none exists.

### Runner image as a repository variable

- The first real run of the release workflow failed twice with "The job was not
  acquired by Runner of type hosted … capacity constraints" on `macos-26` (queued
  ~15 min each, no step started). `runs-on` now reads the repository variable
  `RELEASE_RUNNER`, default `macos-26`; `macos-15` (arm64, Xcode 26.3 on the image)
  is the fallback. A re-run uses the workflow file of the original run, so after a
  change use Run workflow, not Re-run.

### Sidebar follows focus, collection badge, utilities, persisted expansion

- User: make the sidebar responsive and natural. Plan: `.claude/tasks/sidebar-responsive/plan.md`.
- Focusing a request from elsewhere (tab bar, breadcrumb, shortcut) now opens the
  collections/folders above it, then scrolls to it (`AppModel.revealInSidebar`, driven
  from the sidebar's selection `onChange`). A click inside the sidebar is unaffected.
  The "Follow active tab" toggle in the sidebar bar (`PreferenceKey.sidebarFollowsTab`,
  default on) turns it off. Not applied while a filter is active (everything is open).
- `sidebarAncestors(of:)` finds the containers above a row in one pass;
  `sidebarScrollTarget` uses it instead of building the flattened rows three times.
- Collection headers carry a count badge: requests and drafts anywhere below (folders
  keep their direct-child count). Counted while flattening, so the header stays Equatable.
- Utilities: a bar under the list (expand all, collapse all, collapse all except the
  active request, reveal active, follow toggle); context menus gain "Collapse Other
  Collections" and say "in Collection"; View menu gets "Collapse All Except Active" and
  "Reveal Active Request in Sidebar" (⇧⌘J).
- Expansion state is saved in `session.json` (optional field, older sessions load) and
  pruned of deleted collections/folders on restore.
- Next: macOS 26 minimum with pure Liquid Glass, a large-workspace benchmark, then
  per-row and rebuild costs (plan steps 6-9). Tests for the tree helpers need a test
  target for `App/` (none yet).

### macOS 26 minimum

- User decision: drop macOS 15 so the UI can be pure Liquid Glass with no fallbacks.
  Deployment target 26.0 in the app project; all eight `#available(macOS 26.0, *)`
  branches and their older-OS fallbacks removed (glass panel/pill/tab bubble/buttons,
  `GlassGroup` = `GlassEffectContainer`, the tab preview's `NSGlassEffectView`, the
  selection bubble). `ContractKit` (no UI) stays on macOS 15.
- README, CLAUDE.md and the release notes text say macOS 26. Sparkle's minimum system
  version comes from the app's `LSMinimumSystemVersion`, so `generate_appcast` should
  keep macOS 15 users on their last working build; confirm on the next release.
- Not measured yet: whether this alone helps scrolling (plan step 6 benchmark next).

### Sidebar rows cached

- The flattened rows (`sidebarRows`) were rebuilt for every body evaluation of the
  list, so a selection click, a Send status or a dirty dot rebuilt thousands of rows
  (plus up to 3 more rebuilds in the reveal/scroll path). `AppModel.sidebarRows(searchText:)`
  now caches them, keyed by a revision bumped when `clientData` or `sidebarExpansion`
  change, and the filter text. The reveal path reuses the same rows.
- Not measured: no Instruments run yet (plan step 6). Still open from the plan: the
  large-workspace benchmark, per-row drag/drop/hover state (7b), `DraftRow` equatable
  (7c), fixed row heights (9) and tests for the tree helpers (no `App/` test target).

### Send spinner: no scale transition

- Console showed "glassEffect() tried to update multiple times per frame" and AppKit
  "maximum length doesn't satisfy min <= max" for `AppKitProgressView` while a request
  was sending. Cause: the toolbar spinner in `OperationDetailView` entered with a
  `.scale` transition, resizing an AppKit-backed `ProgressView` (and the glass next to
  it) on every frame. It now sits in a fixed 16x16 slot and only fades. Not caused by
  the sidebar changes; not verified in the running app (build only).

### Sidebar auto-scroll is opt-in

- User: with a target (reveal) button, the automatic scroll should be removable or a
  setting, default off. Settings ▸ Appearance ▸ Sidebar now has "Scroll to the active
  request automatically" (`PreferenceKey.sidebarAutoScroll`, default off) and "Open
  folders of the active request" (the existing follow setting, default on, moved here
  from the sidebar bar). The target button / ⇧⌘J still scrolls on demand, and opens the
  folders above the request. Previously every selection change scrolled.
- Not run in the app; build only.

### Glass badges on collection headers

- User: auto-sync, remote OpenAPI and the other states were missing glass badges. The
  header's two plain icons are now `GlassBadge`s (new, DesignSystem; white on a selected
  row like `CountBubble`) in a `GlassGroup`: remote source (antenna, blue), auto-sync
  with its interval (5m / 15m / 1h, green), secret variables (lock, orange), collection
  variables with their count (purple), then the request count. All from the collection
  value, so the header stays Equatable and reads no model state.
- Not done: per-collection orphaned/conflicting overlay actions and a failed last sync
  (no cheap per-collection source for them yet; diagnostics are computed for the open
  collection only). The name truncates first when the sidebar is narrow.
- Build only; not looked at in the running app.

### Expand/collapse chevron: glass bubble, double-click bug, responsiveness

- User: the collection expand chevron was a bit buggy; make it a glass bubble and more
  responsive.
- Bug found: the double-click-to-toggle gesture covered the whole row including the
  chevron, so two quick clicks on the chevron toggled three times (end state wrong).
  The gesture now sits on the rest of the row (collections and folders).
- `DisclosureChevron` is a Liquid Glass circle (18 pt on collections, 16 on folders, with
  a slightly larger hit area), white on a selected row. It rotates with its own animation,
  so it reacts at once.
- `toggleExpansion` skips the row insert/remove animation above 60 descendants (it
  stalled the click on big collections); the rows appear at once, the chevron still turns.
- The user's exact "bug" wasn't described; this fixes the one found in the code. Build
  only, not looked at in the app.

### Sidebar pills: one height, centered content

- User: bubbles and pills weren't well centered. Cause: each had its own font (9 pt
  method, 10 pt count/badges) and hand-set 0-1 pt vertical padding, so heights differed
  and the text sat off-center in the capsule. `sidebarPill` (DesignSystem) now gives
  `MethodBubble`, `CountBubble` and `GlassBadge` the same 16 pt height, content centered,
  a minimum width equal to the height (one digit is a circle) and no truncation.
- Build only; not compared by eye in the app. Cap-only text can look a touch high in a
  centered box; if so, a ~0.5 pt offset on `MethodBubble` is the fix.

### One sidebar switch: reveal the active request

- User: with "scroll to active request" off the sidebar still moved; and opening the
  folders should only happen when scrolling is on, as a single switch.
- Most likely cause of the "always on": the separate "Open folders of the active request"
  setting defaulted to on, so a tab click expanded the collection and shifted the list.
  The follow setting (`sidebarFollowsTab`) is gone. `sidebarAutoScroll` (off by default)
  now gates both: with it on, a request focused elsewhere opens its folders and scrolls
  into view; off, the list never moves by itself. The target button / ⇧⌘J always
  reveals (opens folders and scrolls) on demand.
- Not reproduced or run in the app (build only). If the list still moves with the switch
  off, SwiftUI's own List is scrolling to the programmatic selection, which needs a
  different fix.

### Animated settings sketches: tabs and accent

- User: animate the accent color and tabs settings the way Motion is.
- `TabsSketch` now loops at the Animations speed: the active tab's highlight and the
  active collection pill slide (matched geometry), the pointer moves tab to tab, and the
  preview card glides under it when "Preview on hover" is on (dimmed pointer when off).
- New `AccentSketch` above the color picker: a mini sidebar (selected row glides), tab
  numbers, a prominent Send button, a switch that flips and a progress bar, all in the
  chosen accent; the colors cross-fade when another accent is picked and the chosen
  swatch scales up. Off / Reduce Motion: the same steps happen instantly.
- Build only; not watched running.

### Release runner: macos-26

- The app now needs macOS 26, so the release job runs on `macos-26` again: repository
  variable `RELEASE_RUNNER` set from `macos-15` to `macos-26` (it was the capacity
  workaround for 0.3.2). The workflow comment says `macos-15` is only a stopgap.
- Release is planned as 0.4.0 (not 0.3.3): macOS 26 minimum is a breaking change.

### Tab preview: no longer lost or stuck after tab changes

- User: the tab hover preview sometimes doesn't appear if the pointer rests, or goes wrong.
- Causes (from the code; not reproduced in the GUI): a tab-list change set `hovering = false`
  on every chip while the pointer was still on one, and `onHover` doesn't re-fire, so no
  preview until the pointer left and re-entered; same after the window became key again.
  A lost exit event could also leave `hovering` stuck on. `isWarm` trusted a stale `owner`
  after the system hid the panel on app deactivate.
- Fix: a tab-list change or window becoming key re-derives `hovering` from
  `NSEvent.mouseLocation` vs the chip's screen rect (after 350 ms for the slide); the card
  is only shown if the pointer is inside the chip; `isWarm` also needs the panel visible.
- Build only; not watched running.

## 2026-12-23

### Audit: cookies, `curl -b`, straight quotes, window-move flicker, bug fixes

User asked for an audit (bugs, performance), cookie support, `curl -b`, no curly quotes in
the body editor, no top-bar flicker while moving the window, and why macOS removes the app
as malware after about a week.

- **Cookies.** `CookieJar` per collection (from `Set-Cookie`, sent back to matching URLs,
  redirects included) plus a request's own cookies (Headers tab). Both are in the Keychain,
  never in the Overlay or `workspace.json`. Precedence: jar < contract cookie parameters <
  own < a typed `Cookie` header. Response ▸ Cookies tab; Settings ▸ Workspace ▸ Store and
  send cookies. Requests use their own `URLSession` (no shared cookies, no cache).
- **cURL import** moved to ContractKit and rewritten: `-b`/`--cookie`, `-G`, `--json`, `-F`,
  `--data-urlencode`, `$'…'`, combined short options. A cookie *file* is refused with a reason.
- **Curly quotes**: macOS smart quotes. `PlainTextInput` turns the typing substitutions off
  for the app at launch (checked on a live editor, with the opposite setting as a control).
  Also: a JSON body with a bare `{{variable}}` came back after saving as one escaped string.
- **Flicker**: `@AppStorage` re-renders on *any* `UserDefaults` write, and AppKit saves the
  window frame at each step of a move. `@Preference` (per key) replaces it: tab chips went
  from 890 to 6 re-renders in a 3 s move. User confirmed it is gone.
- **Data loss fixed**: unreadable `workspace.json` / Overlay were overwritten with empty ones
  (now set aside and reported); quitting dropped unsaved requests (now asks); Save & Close
  closed even when the save failed; one bad created request disabled all of them; sync
  accepted an error page as the new contract; moving a request to another collection broke
  it; retargeting to a provider path deleted its saved values.
- **Wrong request/values fixed**: background saves changed the selection; runtime values and
  statuses leaked between collections; editing a URL saved resolved `{{variables}}`, secrets
  included; the chosen body type was lost on save; switching environment while typing wrote
  into the other one; `$ref`/path-level parameters couldn't be edited.
- **Keychain**: deleting requests, folders, collections or the workspace now deletes their
  secrets.
- **Performance**: response bodies in an `NSTextView` that colors only what is on screen
  (4 MB of JSON: shown 0.4 s after Send, Release; longest main-thread stall 33 ms pretty,
  111 ms raw). Lines over 20,000 characters are broken for display only; YAML highlighting linear; clipboard no longer parsed on each
  keystroke; ⌘T no longer re-parses the document.
- **Repeated query keys** (`tag=a&tag=b`) survive import, editing and saving.
- **Malware warning**: most likely cause found, nothing changed (no system log entry confirms it). Builds are signed with an *Apple
  Development* certificate and not notarized. The one that signed the 0.4.0 builds was
  revoked on 2026-12-16 as "superseded" when a new one was issued, and macOS blocks and
  removes apps signed with a revoked certificate. Fix: Developer ID + notarization.
- Checks: 225 XCTest + 9 Swift Testing pass; Release build; 36 in-app checks in an
  isolated copy (own workspace and Keychain service). Not tried by hand: the quit prompt,
  the Settings toggle, dragging in the sidebar with the pointer.
- Known limits: created requests on the same path share one Overlay action; 5,000
  created requests take ~0.4 s to apply; the body tab still rebuilds its schema example on
  each keystroke.

### Releases signed with a self-signed certificate

User doesn't want to pay for a Developer ID and asked for scripts and CI to self-sign.
The 0.5.0 run had failed: `MAC_CERT_P12` held no valid identity (it dates from the day
the old Apple Development certificate was revoked).

- `scripts/signing-certificate.sh` (create / import / status), `scripts/sign-app.sh`
  (signs inside-out, then checks that every binary carries the certificate);
  `release.sh` builds unsigned and calls it; `setup-release-ci.sh` uploads only that
  certificate (it used to export every identity in the login keychain) and has
  `--cert-only`. The workflow no longer changes the keychain search list.
- Install notes said Control-click → Open, which macOS no longer accepts: now Open Anyway.
- Checked with throwaway certificates: create, import, the workflow's import step,
  Release build, signing, launch with Sparkle loaded (isolated workspace). An app
  updated under the same certificate reads its Keychain items without a prompt; one
  that moves from the Apple certificate is asked.
- Not checked: the workflow on GitHub, and a real Sparkle update from 0.4.0.
