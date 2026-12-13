# Redline — Hands-on UI/UX Audit

A running, human-readable record of what I did while using the app on your Mac
(screenshots + real clicks/keystrokes via accessibility automation), what I found,
and what I changed. Screenshots live in `.audit/` (open that folder in Finder).
Major missing features are tracked separately in `UX_TODO.md`.

Design bar: **native macOS, Liquid Glass (macOS 26/27)** — glass as a functional
material with real interactive feedback, one spacing scale, semantic colors.

---

## How I tested

- Built a small automation kit in `.audit/` (`windowinfo`, `shot.sh`, `click.sh`,
  `clickrow.sh`, `search.sh`) using CGWindowList + `screencapture -l` + System Events.
- Drove the real app: imported sources, opened collections/requests, switched tabs,
  sent requests with the Send button and with ⌘↩, created a draft with ⌘⇧N.
- Captured before/after screenshots at each step (numbered files in `.audit/`).

## What I found and fixed immediately

### Usability / correctness
1. **⌘↩ did not send** (button-level `keyboardShortcut` is focus-dependent).
   → Moved Send to a real **menu command** (Request ▸ Send, ⌘↩) that works app-wide;
   also added Request ▸ New Request (⌘⇧N). Verified: 200 from Petstore via ⌘↩.
   (`05-response.png` shows the broken state; `25-search.png` the fixed one.)
2. **Added query parameters vanished from the Params list.** Runtime-added query
   params now render as their own cards in the Query section with an editable value
   and a remove button, marked "added".
3. **Empty query params were sent** (`?g=&s=` from empty-string examples) — fixed in
   both the request builder and the live URL preview; covered by tests.
4. **"unsupported URL" on Petstore** (relative `servers: [{url: "/api/v3"}]`) — relative
   servers now resolve against the source's retrieval URL; unresolvable cases give an
   actionable error. Base URL is editable as an Overlay customization + per-request
   runtime override.
5. **Deprecated/Customized badges were noise.** Removed the DEPRECATED markers; when an
   operation deviates from the provider source you now get a **Restore** button in the
   request line (and in Docs) that resets the Overlay customization.
6. **No way to add or duplicate requests.** Added workspace-owned **draft requests**:
   ⌘⇧N / sidebar + menu / collection context menu; full editor (method menu, editable
   name/URL, Body/Headers/Auth); **Duplicate** (drafts) and **Duplicate as Editable
   Request** (contract ops, pre-filled from the live preview); delete; per-draft auth
   in Keychain; drafts are client data and never touch the contract.
7. **No request action bar.** Added an ellipsis menu in every request line: Duplicate,
   Copy URL, **Copy as cURL**, Remove from Collection / Delete.
8. **Sidebar rows had no accessibility labels** (VoiceOver silent, automation blind).
   Added labels/hints to requests, drafts, folders, collections.
9. **Collection bubbles never expanded** (DisclosureGroup inside the glass wrapper
   swallowed state). Replaced with explicit chevron + animated expansion; folders too.
10. **TextEditors painted opaque backgrounds over glass.** `.scrollContentBackground(.hidden)`
    everywhere so the material shows through.
11. **Base-URL Save wrote an Overlay action even when unchanged** — now guarded.

### Visual / Liquid Glass
12. Introduced a design system (`App/Design/DesignSystem.swift`): 4-pt spacing scale,
    corner radii, method/status colors, `MonoText`, `Badge`, and a `glassPanel`
    modifier using **interactive Liquid Glass** (`glassEffect(.regular.interactive())`,
    material fallback before macOS 26).
13. **Each collection is a glass bubble** in the sidebar, as you asked; rows sit inside
    with consistent insets; separators hidden.
14. Request line + URL preview form one glass bar; the response header is a glass bar;
    status messages are a **floating glass toast** (bottom center, auto-dismiss).
    Content cards (params, body, responses, overview sections) are interactive glass.
15. Removed all "AI slop" explanatory copy ("Markdown supported by the provider's
    contract", "Enter saves an Overlay update…", long precedence lectures, etc.).
    Helpers remain only where they carry real information (placeholders, tooltips).
16. Docs tab: raw JSON moved into a collapsed **Raw effective operation** disclosure;
    metadata (operationId/tags) compacted into one row.
17. Response viewer: **copy body** and **pretty/raw** toggle added; empty state icon.
18. Toolbar: tooltips on every icon; **environment quick-switcher menu**; diagnostics
    button shows a red count badge; sidebar + menu gains New Request/New Collection.
19. Sidebar request rows show a **last-status dot** (green/orange/red) after sending.
20. Collection overview reorganized into consistent cards: Source, Base URL, Polling,
    Variables (with Edit Variables… surfaced), Requests, Danger zone (delete with
    explicit consequences).

## Verified end-to-end (screenshots)

- `01-current.png` … `05-response.png` — pre-redesign baseline + the ⌘↩ bug.
- `10-redesign-docs.png`, `11-redesign-request.png` — first redesign pass; 429 from
  SoundCloud rendered with orange badge; live URL preview; status dot.
- `20-glass-sidebar.png`, `21-draft-editor.png` — glass bubbles + draft editor (⌘⇧N).
- `23-final-sidebar.png` — expanded bubbles, folders, draft row, counts.
- `25-search.png` — Petstore request open, Params categorized, **200** response,
  edit bar, URL preview, glass everywhere.

## Second pass — native sidebar, tabs, drag & drop, highlighting

21. **Replaced the custom glass-bubble sidebar with native components** (`List` +
    `DisclosureGroup`, `.listStyle(.sidebar)`): native chevrons, native row sizing and
    selection (fixes the resize problems), native ↑/↓ keyboard navigation and
    type-select. Selection is bound to the model, so sidebar, tabs and editor stay in
    sync. Glass remains on functional bars/cards, not on custom row chrome.
22. **Drag & drop**: requests, drafts and folders are `Transferable` payloads; drop on
    a collection header (to root), a folder (into it), or a row (insert before it),
    with accent drop indicators. Moving never touches contract data.
23. **Folder right-click menu**: New Request Here, New Subfolder, Rename, Delete
    (confirmation explains references-only semantics). Collections gained Rename;
    requests gained Copy URL; drafts gained Save when dirty.
24. **Open-request tab bar** (glass, horizontal scroll): method badge + title, dirty
    dot, per-tab close, context menu Close/Close Others/Close All, trailing menu;
    ⌘W closes tab (falls through to native Close Window when none), ⌘S saves draft,
    ⌘⇧N new request. **Unsaved drafts prompt** Save & Close / Close Without Saving /
    Cancel; discarding reloads persisted client data.
25. **Syntax highlighting** for JSON, YAML, XML/HTML via a dependency-free tokenizer
    rendering `AttributedString` with semantic colors; language badge in the response
    header; applied to response body and Raw effective operation. Verified live:
    401 JSON from SoundCloud rendered with colored keys/strings/numbers (`32-highlight.png`).
26. Disabled the macOS Writing Tools affordance inside code TextEditors and hid their
    opaque scroll backgrounds so glass shows through.
27. **Expand All / Collapse All** right-click actions: on the sidebar header (whole
    tree), on collection headers and on folder headers (their subtree). Expansion
    state centralized so subtrees apply atomically.

## Known automation quirks (not product bugs)

- Setting a SwiftUI `searchable` field's value via AX does not update the binding;
  typing via keystrokes does. Some AX labels surface as description, not name.
- These affected my navigation scripts only; the app behaved correctly throughout.

## What's still missing (see UX_TODO.md)

Request history, undo/redo, response-schema validation, request tabs, drag & drop,
cURL import, schema-driven body form, external `$ref` policy, app icon, and a deeper
Liquid Glass pass on sheets/inspectors.