# Plan: Responsive, natural sidebar

## Goal
- Focusing a request (tab click, shortcut, breadcrumb) expands its folder/collection and scrolls it into view.
- Collections show a glass count badge, like folders.
- Collapse/expand utilities are visible and scoped (all, one collection, others, to the active request).
- Fast scrolling stays smooth with thousands of rows expanded, like Finder or Xcode.

## Approach
Four independent slices, in this order: the cheap model/UI changes first (1-5), then performance (6-9),
measured on a synthetic large workspace so every perf change is justified by numbers, not guesses.
Architecture rules hold: sidebar expansion is client UI state, never Overlay or contract data.

## Steps
(12 steps including 7e.)

### 1. Pure "ancestors of a row" helper
- **Files**: `App/Model/CollectionTree.swift`
- **Action**: add `ancestorIds(of tag:)` (folder ids + collection id above a request/draft/folder).
  Rebuild `sidebarScrollTarget` on it so it no longer builds `sidebarRows` three times.
- **Verify**: unit tests (step 10) for nested folders, drafts, unknown tag.

### 2. Reveal-on-focus: expand ancestors
- **Files**: `App/Model/AppModel+Collections.swift`, `App/Views/SidebarView.swift`
- **Action**: `model.revealInSidebar(tag)` sets `sidebarExpansion[id] = true` for each collapsed ancestor
  (inside `withMotion`), then the existing `reveal` scrolls (it already runs after the update).
  Triggered from the existing `onChange(of: selection)` so tab clicks, sidebar clicks and shortcuts
  all take one path. Skipped while searching (everything is already open).
- **Verify**: collapse a collection, click a tab inside it: it opens, the row is selected and visible.
- **Decision to confirm**: a click *in the sidebar* never collapses siblings; only focus-from-elsewhere expands.

### 3. Count badge on collections
- **Files**: `App/Views/SidebarView.swift` (`CollectionHeaderRow`), `App/Model/CollectionTree.swift`
- **Action**: `CountBubble` at the trailing edge of the header showing **requests** (recursive, drafts
  included, folders excluded), carried on `SidebarRow` so the header stays `Equatable`. Folder badge
  keeps its direct-child count. Hide at 0.
- **Verify**: counts match an import with nested tags; light/dark; selected row keeps legible white badge.

### 4. Sidebar utilities (visible, not only context menus)
- **Files**: `App/Views/SidebarView.swift`, `App/RedlineApp.swift`, `App/Model/AppModel+Collections.swift`
- **Action**: a slim bottom bar (`safeAreaInset(.bottom)`) with: Expand All, Collapse All,
  "Reveal Active Request" (⌘⇧J-style, pick a free shortcut), and a "Follow active tab" toggle
  (persisted via `PreferenceKey`, default on; gates step 2). Add to context menus and View menu:
  "Collapse Others" (keep only the selected collection open), "Collapse All in Collection" on every
  collection row (exists as Collapse All; rename to say so), "Expand/Collapse Folders Only".
  Menu items stay small views (per the Smoothness WORKLOG entry) so they don't re-render on keystrokes.
- **Verify**: every action works from bar, context menu and View menu; shortcuts listed in Settings > Shortcuts.

### 5. Persist expansion
- **Files**: `App/Model/AppModel.swift`, workspace/session save path next to `scheduleTabSessionSave`
- **Action**: save `sidebarExpansion` with the tab session so a relaunch keeps the tree as left.
  Prune ids of deleted folders on load.
- **Verify**: collapse, quit, relaunch.

### 6. Baseline: synthetic large workspace + measurement
- **Files**: `scripts/` (generator for a ~3k-request OpenAPI), `WORKLOG.md`
- **Action**: generate a spec with ~40 tags / ~3k operations, import it, expand all. Record: scroll hitches
  (Instruments: Animation Hitches + SwiftUI template), CPU during a fast flick, time of `sidebarRows`
  (signpost). Write the numbers in the WORKLOG before changing anything.
- **Verify**: a repeatable before/after table.

### 7. Cut per-row cost
- **Files**: `App/Design/DesignSystem.swift`, `App/Views/SidebarView.swift`
- **Action** (apply one at a time, re-measure after each, keep only what moves the numbers):
  a. `MethodBubble` / `CountBubble` in sidebar rows: replace `glassEffect` with a flat tinted capsule
  (glass is for floating bars, and 12 glass call sites x thousands of rows is the prime suspect).
  Keep glass on the selection bubble (one row).
  b. Attach `.draggable`, drop target and the double-click gesture without per-row `@State`
  (`SidebarDropTarget` holds `isTargeted` state per row): lift hover/targeted state to one value
  in the list keyed by row id, so rows stay stateless.
  c. Make `DraftRow` `Equatable` like the others.
  d. Drop `@Environment(AppModel.self)` from rows that only call it in menu closures if it forces
  invalidation (pass closures or a lightweight actions object).
- **Verify**: step 6 numbers; no visual change besides the flatter pills (**UX change: confirm**).

### 7e. Raise the deployment target to macOS 26 (user decision)
- **Files**: `Redline.xcodeproj`, `ContractKit/Package.swift`, `App/Design/DesignSystem.swift`, `App/Views/SidebarView.swift`, `CLAUDE.md`
- **Why**: user wants pure Liquid Glass components, with no macOS 15 fallbacks to design around. It also
  lets us use `GlassEffectContainer` (batches glass rendering) and other macOS 26 APIs directly.
- **Action**: do it first in the performance block (before 7a-7d), as its own commit: set the target to 26.0
  (app and package), delete every `#available(macOS 26.0, *)` branch and its fallback
  (`glassPill`, `SelectionBubble`, the other glass call sites), wrap the sidebar's pills in a
  `GlassEffectContainer`. Update the deployment-target note in CLAUDE.md and mention in the release notes
  that macOS 15 is no longer supported (Sparkle: set the appcast minimum system version so 15 users
  don't get an update they can't run).
- **Verify**: builds with no `#available` left for glass; step 6 numbers compared before/after; whether
  glass pills are still the bottleneck then decides if 7a (flat pills) is needed at all.

### 8. Cache the flattened rows
- **Files**: `App/Model/CollectionTree.swift`, `App/Model/AppModel.swift`
- **Action**: compute `descendantCount` once bottom-up (O(n)) instead of per folder; keep one cached
  `[SidebarRow]` in the model, invalidated on `clientData.collections`, `sidebarExpansion` or the search
  text, and used by `SidebarRows`, `reveal` and the scroll target (today: up to 4 rebuilds per click).
- **Verify**: signpost shows one rebuild per change; selection click no longer rebuilds rows.

### 9. Scrolling behaviour
- **Files**: `App/Views/SidebarView.swift`
- **Action**: confirm the List is lazy at this size (no `.id` on rows, fixed-height rows where possible:
  an explicit `.frame(height:)` per row kind avoids self-sizing passes). Throttle `onChange(of: selection)`
  reveals during keyboard repeat. If SwiftUI `List` still hitches after 7-8, fall back to an
  `NSOutlineView`-backed sidebar only as a separate follow-up task (large, out of this plan).
- **Verify**: step 6 benchmark meets target: no hitches > 8 ms in a 3k-row fast flick on this machine.

### 10. Tests
- **Files**: `ContractKit` (move pure tree logic there) or a new `RedlineTests` target
- **Action**: tests for `ancestorIds`, `sidebarScrollTarget`, row counts, expansion-with-search,
  expansion pruning. Existing `SidebarScrollGeometry` is pure and a good home pattern.
- **Verify**: `cd ContractKit && swift test`; app build with `CODE_SIGNING_ALLOWED=NO`.

### 11. Worklog, backlog, commits
- **Files**: `WORKLOG.md`, `UX_TODO.md`
- **Action**: WORKLOG entry per slice (user requirement); tick sidebar items in UX_TODO.
  Commit per step as `nicobar97 <nicobar97@gmail.com>` (repo-local identity already set). No push
  unless asked.

## Risks
- Expanding on focus fights a user who just collapsed a folder → only on focus from elsewhere, plus the
  "Follow active tab" toggle in step 4.
- Flat pills in step 7a change the look → measure first; keep glass if it is not the bottleneck.
- macOS 26-only (7e) drops macOS 15 users → intended by the user; Sparkle minimum-system-version keeps them on their last working build.
- No app test target → tree logic moves to ContractKit or a small test target is added (step 10).
- Cached rows (step 8) can go stale → single invalidation point, tested.
- Animating many rows opening at once is itself laggy → keep `withMotion`, skip animation above a row threshold.

## Out of Scope
- Replacing `List` with a custom `NSOutlineView`, sidebar sorting, multi-select drag, tab bar redesign.

## Note on commits
Author: `nicobar97 <nicobar97@gmail.com>`. Trailer on every commit, as decided with the user:
`Co-Authored-By: Claude Code <noreply@anthropic.com>` (no model name).
