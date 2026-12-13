# Redline

An **OpenAPI-first API contract workspace** for macOS — a native API client where the
provider's OpenAPI document remains the immutable source of truth, and your
customizations live in a workspace-owned [OpenAPI Overlay 1.2.0](https://spec.openapis.org/overlay/latest.html)
document that survives API evolution.

Not a Postman clone: collections reference operations instead of duplicating them, the
effective API definition is always *derived* (source snapshot + Overlay), and sync
never silently discards your customizations.

## Architecture

```
Remote URL / imported JSON·YAML
        → immutable source snapshot (SHA-256 keyed, raw bytes retained)
        → Overlay engine (JSONPath targeting, spec-exact merge/remove/copy)
        → effective OpenAPI document (derived, regenerable)
        → domain projection (UI / validation / execution only — never exported)
```

- **ContractKit/** — Swift package with the whole engine + test suite:
  lossless ordered JSON model (raw number lexemes, unknown fields, `x-*` extensions),
  YAML via Yams, RFC 9535 JSONPath subset with explicit unsupported-syntax diagnostics,
  Overlay 1.2.0 application with per-action reports (orphaned ≠ silent success),
  identity-based reconciliation with rename *suggestions*, conditional-GET remote sync
  with SSRF guards, request building/execution, two export modes.
- **App/** — SwiftUI macOS app: sidebar (sources, operations, collections), request
  editor (docs/params/body/headers/auth/responses), response viewer, diagnostics and
  sync-report sheets, Settings (⌘,) with environments + Keychain-backed secrets.

## Build & run

```sh
# Engine tests
cd ContractKit && swift test

# App
open Redline.xcodeproj   # then ⌘R in Xcode
# or:
xcodebuild -project Redline.xcodeproj -scheme Redline \
  -configuration Debug -destination 'platform=macOS' build
```

Requires Xcode 26+ / macOS 15+ deployment target.

## Guarantees (enforced by tests)

- Original export is **byte-for-byte** the imported document (comments included).
- Customized export = snapshot + Overlay; unknown properties, extensions and `$ref`s
  survive; the source snapshot is never modified.
- `update: {deprecated: null}` sets null; only `remove: true` deletes.
- Overlay actions matching zero nodes are reported as **orphaned**, never silent.
- Same source + same Overlay → identical effective document, every time.
- Sync stores a new immutable snapshot and classifies every customization
  (intact / changed / orphaned); renames are suggested, never auto-applied.

See `WORKLOG.md` for the running record of decisions and progress, and `CLAUDE.md`
for the architectural constraints.