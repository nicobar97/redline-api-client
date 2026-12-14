import CoreGraphics

/// Where to scroll the sidebar so a row is fully in view, with a margin, in
/// the table's flipped document coordinates. Pure, so it is testable without
/// a window.
enum SidebarScrollGeometry {
    /// Room left between the revealed row and the sidebar's edge.
    static let margin: CGFloat = 8

    /// The clip view's new bounds origin y, or nil when the row is already fully
    /// visible. `bounds` is the clip view's bounds; the insets are the scroll
    /// view's content insets (the toolbar and search field sit over the top).
    static func originY(row: CGRect, bounds: CGRect, topInset: CGFloat, bottomInset: CGFloat,
                        documentHeight: CGFloat, margin: CGFloat = margin) -> CGFloat? {
        let visibleTop = bounds.minY + topInset
        let visibleBottom = bounds.maxY - bottomInset
        if row.minY >= visibleTop, row.maxY <= visibleBottom { return nil }
        let y = row.minY < visibleTop
            ? row.minY - margin - topInset
            : row.maxY + margin + bottomInset - bounds.height
        let lowest = -topInset
        let highest = max(lowest, documentHeight - bounds.height + bottomInset)
        return min(max(y, lowest), highest)
    }
}
