# Redline — UX & Feature Backlog

Major work only. Quick wins are fixed immediately and recorded in `UX_AUDIT.md`
(with screenshots in `.audit/`). Severity: 🔴 blocking / 🟠 important / 🟡 polish.
Design bar: native macOS, Liquid Glass (macOS 26/27), one spacing scale.

## Missing top-notch features

- [ ] 🔴 **Request history & saved responses** — client data; per-request timeline,
      reopen old responses, compare. (brief §3.3)
- [ ] 🔴 **Undo/redo for Overlay edits** — typed edit commands with an undo stack;
      ⌘Z / ⌘⇧Z in the editor. (brief §8)
- [ ] 🟠 **Request tabs** — several open requests side by side (Postman-style tab bar
      above the editor), middle-click close, ⌘W.
- [ ] 🟠 **Response validation against the contract** — validate the last response
      body against the declared response schema; show pass/fail + diffs in Responses.
- [ ] 🟠 **Schema-driven body editor** — generate example from JSON Schema, form mode
      for object bodies, type-aware fields.
- [ ] 🟠 **Raw Overlay inspector** — view/edit the collection's Overlay YAML, list
      actions with target + status (applied/orphaned), jump-to-target.
- [ ] 🟠 **External `$ref` resolution policy** — explicit fetch/cache/version with
      SSRF guards; show unresolved refs in diagnostics with a resolve action.
- [ ] 🟠 **cURL import** — paste a cURL command → draft request (export already done).
- [ ] 🟡 **Drag & drop** — reorder collections/folders/requests; drop a file on the
      window to import; drag requests between collections.
- [ ] 🟡 **Search in response body** + JSON tree view with collapse/search.
- [ ] 🟡 **Keyboard navigation** — ↑/↓ through sidebar requests, ⌘F focuses filter,
      ⌘1…⌘6 switch editor tabs.
- [ ] 🟡 **App icon + launch assets**; deeper Liquid Glass pass on sheets and the
      Settings window; consider `.containerBackground` glass for the sidebar column.
- [ ] 🟡 **Multiple workspaces** + switcher; workspace export/import (zip of store).
- [ ] 🟡 **Environment editor improvements** — inline rename, duplicate, per-collection
      environment override.
- [ ] 🟡 **Full RFC 9535 JSONPath** (match/search) for power-user Overlay targets.
- [ ] 🟡 **Sandbox + hardened runtime + notarization** for distribution; Keychain
      access groups.

## Fixed quick wins (this audit)

See `UX_AUDIT.md` §"What I found and fixed immediately" (20 items): ⌘↩ menu command,
added-query visibility, empty-query bug, relative-server resolution + base-URL
override, Restore-on-deviation, drafts + duplicate + action bar + cURL copy,
a11y labels, bubble expansion, glass TextEditors, slop-copy removal, design system,
glass bubbles/bars/toast, response copy + pretty/raw, toolbar tooltips + environment
switcher + diagnostics badge, status dots, overview reorganization.