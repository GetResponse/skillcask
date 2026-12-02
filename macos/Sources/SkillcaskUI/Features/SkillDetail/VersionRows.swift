import SwiftUI

/// The rows of the Versions tab's card: per row a label, a version, a detail sentence and a trailing note or link,
/// with a hairline between rows. In a wide card they are four columns on one text baseline (the Versions board's
/// `.vrow`): the label and version keep their widths, the trailing column is as wide as its widest cell, the
/// detail takes the rest and wraps. When that would leave the detail less than `minDetailWidth` (the detail column
/// at the window's minimum width), the detail and the trailing cell go under the version instead, each on lines of
/// its own, so no cell is ever narrower than the text it holds.
///
/// One layout for both arrangements (`macos/DESIGN.md`, Layout): the cells are the same views either way. A cell
/// says what it is with `versionCell(_:)`; a row starts at its label. A view that does not say (a debug build stops
/// at one) is in no row and goes on a line of its own under the rows (`StrayViews`).
struct VersionRows: Layout {
    enum Cell {
        case separator
        case label
        case version
        case detail
        case trailing
    }

    /// The label and version columns (`VersionsTab.labelWidth`, `.versionWidth`).
    let labelWidth: CGFloat
    let versionWidth: CGFloat
    /// The gap between columns.
    let spacing: CGFloat
    /// The padding above and under each row.
    let rowPadding: CGFloat

    /// The narrowest detail column drawn beside the version: about the 24 characters of `Released 6 Oct 2026 ·`,
    /// so a detail sentence takes two lines there, not one word per line.
    static let minDetailWidth: CGFloat = 150
    /// The gap between the stacked version, detail and trailing lines.
    static let stackGap = Spacing.xs

    /// The detail and trailing cells go under the version: a card `width` wide, whose widest trailing cell is
    /// `trailing` wide, has less than `minDetailWidth` left for the detail.
    static func isStacked(
        width: CGFloat, labelWidth: CGFloat, versionWidth: CGFloat, trailing: CGFloat, spacing: CGFloat
    ) -> Bool {
        width - labelWidth - versionWidth - trailing - 3 * spacing < minDetailWidth
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let cells = cells(of: subviews)
        let width = width(for: proposal.width, cells.rows)
        return CGSize(width: width, height: frames(cells, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for placement in frames(cells(of: subviews), width: bounds.width).placements {
            placement.subview.place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                anchor: .topLeading, proposal: placement.proposal)
        }
    }

    // MARK: - Rows

    /// One row's cells.
    struct Row<Item> {
        var separator: Item?
        var label: Item?
        var version: Item?
        var detail: Item?
        var trailing: Item?
    }

    private struct Placement {
        let subview: LayoutSubview
        let origin: CGPoint
        let proposal: ProposedViewSize
    }

    /// The views of the layout: the rows, and the views that did not say which cell they are.
    struct Cells<Item> {
        var rows: [Row<Item>] = []
        var untagged: [Item] = []
    }

    /// The subviews in rows. A view without `versionCell(_:)` is in none: it used to count as a detail and took
    /// the place of its row's.
    private func cells(of subviews: Subviews) -> Cells<LayoutSubview> {
        let cells = Self.cells(of: subviews.map { (cell: $0[VersionCellKey.self], item: $0) })
        if !cells.untagged.isEmpty {
            StrayViews.report("a view in VersionRows has no versionCell(_:)")
        }
        return cells
    }

    /// `cells` in rows: a separator belongs to the row it precedes, and each label starts a row. A cell before
    /// the first label is left out; one without a kind is untagged.
    static func cells<Item>(of cells: [(cell: Cell?, item: Item)]) -> Cells<Item> {
        var rows: [Row<Item>] = []
        var untagged: [Item] = []
        var pending: Item?
        for (cell, item) in cells {
            switch cell {
            case .separator:
                pending = item
            case .label:
                rows.append(Row(separator: pending, label: item))
                pending = nil
            case .version where !rows.isEmpty:
                rows[rows.count - 1].version = item
            case .detail where !rows.isEmpty:
                rows[rows.count - 1].detail = item
            case .trailing where !rows.isEmpty:
                rows[rows.count - 1].trailing = item
            case .version, .detail, .trailing:
                break
            case nil:
                untagged.append(item)
            }
        }
        return Cells(rows: rows, untagged: untagged)
    }

    /// The width of the widest trailing cell on one line.
    private func trailingWidth(_ rows: [Row<LayoutSubview>]) -> CGFloat {
        rows.compactMap { $0.trailing?.sizeThatFits(.unspecified).width }.max() ?? 0
    }

    /// Where the version column starts.
    private var versionX: CGFloat { labelWidth + spacing }

    /// The card's width: the proposed one, never under the label and version columns, which are fixed (a zero-width
    /// probe would otherwise measure the stacked text a letter per line). That floor is the one place where the
    /// layout reports more than it is offered (`macos/DESIGN.md`, Layout). Without a proposal, the four columns on
    /// one line, the detail at `minDetailWidth` at least, so that `frames` draws four columns at the width reported.
    private func width(for proposed: CGFloat?, _ rows: [Row<LayoutSubview>]) -> CGFloat {
        guard let proposed, proposed.isFinite else {
            let detail = rows.compactMap { $0.detail?.sizeThatFits(.unspecified).width }.max() ?? 0
            return versionX + versionWidth + max(detail, Self.minDetailWidth) + trailingWidth(rows) + 2 * spacing
        }
        return max(proposed, versionX + versionWidth)
    }

    /// Every cell's place in a card `width` wide, and the rows' height.
    private func frames(
        _ cells: Cells<LayoutSubview>, width: CGFloat
    ) -> (placements: [Placement], height: CGFloat) {
        let rows = cells.rows
        let trailing = trailingWidth(rows)
        let stacked = Self.isStacked(
            width: width, labelWidth: labelWidth, versionWidth: versionWidth, trailing: trailing, spacing: spacing)
        var placements: [Placement] = []
        var y: CGFloat = 0
        for row in rows {
            if let separator = row.separator {
                let proposal = ProposedViewSize(width: width, height: nil)
                placements.append(Placement(subview: separator, origin: CGPoint(x: 0, y: y), proposal: proposal))
                y += separator.sizeThatFits(proposal).height
            }
            y += rowPadding
            // The cells on the row's first line, each with its x and the width it is offered.
            var line: [(LayoutSubview, CGFloat, ProposedViewSize)] = []
            if let label = row.label {
                line.append((label, 0, ProposedViewSize(width: labelWidth, height: nil)))
            }
            if let version = row.version {
                line.append((version, versionX, ProposedViewSize(width: versionWidth, height: nil)))
            }
            if !stacked {
                let detailX = versionX + versionWidth + spacing
                let detailWidth = width - detailX - spacing - trailing
                if let detail = row.detail {
                    line.append((detail, detailX, ProposedViewSize(width: detailWidth, height: nil)))
                }
                if let cell = row.trailing {
                    line.append((cell, detailX + detailWidth + spacing, .unspecified))
                }
            }
            // One text baseline for the line, as the board's grid row.
            let measured = line.map { cell in (cell, cell.0.dimensions(in: cell.2)) }
            let ascent = measured.map { $0.1[VerticalAlignment.firstTextBaseline] }.max() ?? 0
            var bottom = y
            for (cell, dimensions) in measured {
                let top = y + ascent - dimensions[VerticalAlignment.firstTextBaseline]
                placements.append(Placement(subview: cell.0, origin: CGPoint(x: cell.1, y: top), proposal: cell.2))
                bottom = max(bottom, top + dimensions.height)
            }
            y = bottom
            if stacked {
                let proposal = ProposedViewSize(width: width - versionX, height: nil)
                for cell in [row.detail, row.trailing].compactMap({ $0 }) {
                    let height = cell.sizeThatFits(proposal).height
                    // A row without a trailing note has an empty cell there: no line, no gap.
                    guard height > 0 else { continue }
                    y += Self.stackGap
                    placements.append(Placement(subview: cell, origin: CGPoint(x: versionX, y: y), proposal: proposal))
                    y += height
                }
            }
            y += rowPadding
        }
        // Views that are no cell, under the rows (`StrayViews`).
        let proposal = ProposedViewSize(width: width, height: nil)
        let lines = StrayViews.lines(
            under: y, heights: cells.untagged.map { $0.sizeThatFits(proposal).height }, spacing: Self.stackGap)
        for (subview, top) in zip(cells.untagged, lines.tops) {
            placements.append(Placement(subview: subview, origin: CGPoint(x: 0, y: top), proposal: proposal))
        }
        return (placements, lines.bottom)
    }
}

/// Which cell a view is; nil for a view that did not say.
struct VersionCellKey: LayoutValueKey {
    static let defaultValue: VersionRows.Cell? = nil
}

extension View {
    /// Which cell of a `VersionRows` row this view is.
    func versionCell(_ cell: VersionRows.Cell) -> some View {
        layoutValue(key: VersionCellKey.self, value: cell)
    }
}
