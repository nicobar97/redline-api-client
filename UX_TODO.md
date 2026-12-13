# Redline — UX & Feature Backlog

Collected from hands-on audits (screenshots + real navigation of the running app),
acting as staff frontend engineer + staff UI/UX designer. Design bar: **native macOS,
macOS 27 Liquid Glass direction** — system materials, semantic colors, native controls.

Convention: quick wins are fixed immediately and marked ✅ with the date; major work
stays open with a scope note. Severity: 🔴 blocking / 🟠 important / 🟡 polish.

## Usability findings

_(audit in progress — entries added as found)_

## UI / visual design findings

_(audit in progress)_

## Missing top-notch features (major tasks)

- [ ] 🔴 Request history & saved responses (client data; brief §3.3)
- [ ] 🔴 Undo/redo for Overlay edits (typed edit commands; brief §8)
- [ ] 🟠 Raw Overlay viewer/editor (YAML) with action list & orphan highlighting
- [ ] 🟠 Schema-driven body editor (generate example from JSON Schema, form mode)
- [ ] 🟠 Response validation against the contract's response schema
- [ ] 🟠 External `$ref` resolution policy (fetch/cache/version with SSRF guards)
- [ ] 🟡 App icon + Liquid Glass polish pass (toolbar, sidebar materials, inspector)
- [ ] 🟡 Drag & drop reordering of collections/folders/requests; drag file onto app to import
- [ ] 🟡 Multiple workspaces / workspace switcher
- [ ] 🟡 Environment quick-switcher in the toolbar
- [ ] 🟡 cURL import/export; copy-as-cURL on requests
- [ ] 🟡 Full RFC 9535 JSONPath (match/search) for power-user overlay targets

## Fixed quick wins

_(entries added as fixes land)_