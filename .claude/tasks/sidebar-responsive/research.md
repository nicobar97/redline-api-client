# Research (condensed, from reading the code)

- `App/Views/SidebarView.swift`: flat `List(selection:)` over `sidebarRows` (one `ForEach`), rows are
  `Equatable` (`CollectionHeaderRow`, `FolderRow`, `RequestRow`); `DraftRow` is not.
- Selection -> scroll already exists (`onChange(of: selection)` -> `sidebarScrollTarget` -> `reveal`), but
  it NEVER expands: it scrolls to the nearest *shown* ancestor (CollectionTree.swift `sidebarScrollTarget`).
- Expansion state: `AppModel.sidebarExpansion` (default expanded), `setExpanded/setSubtreeExpanded/setAllExpanded`
  in `AppModel+Collections.swift`. Collapse/Expand All already in: section-header context menu, View menu
  (RedlineApp.swift), collection and folder context menus. No visible toolbar/footer control.
- Tab click -> `activateTab` -> `openRequest` -> sets `selectedRequestId`; same path for sidebar clicks.
- `CountBubble` (DesignSystem.swift) is on folders only (direct child count). Collection header has none.
- Per-row cost suspects: `glassEffect` in `MethodBubble` and `CountBubble` (via `glassPill`) on every
  request row; `.draggable` + `.dropDestination` + `.contextMenu` + double-click gesture on every row;
  `sidebarRows` rebuilt in `SidebarRows.body`, again in `reveal`, and 2x in `sidebarScrollTarget`;
  `descendantCount` recomputed recursively per folder per rebuild (O(n*depth)).
- No app-level test target in the Xcode project; tests live in `ContractKit` only. `CollectionTree`
  is in `App/Model` (pure), so new tree logic needs a small test target or must move into ContractKit.
