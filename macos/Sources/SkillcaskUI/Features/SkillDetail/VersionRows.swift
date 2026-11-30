import SwiftUI

/// The rows of the Versions tab's card: per row a label, a version, a detail sentence and a trailing note or link,
/// with a hairline between rows. In a wide card they are four columns on one text baseline (the Versions board's
/// `.vrow`): the label and version keep their widths, the trailing column is as wide as its widest cell, the
/// detail takes the rest and wraps. When that would leave the detail less than `minDetailWidth` (the detail column
/// at the window's minimum width), the detail and the trailing cell go under the version instead, each on lines of
/// its own, so no cell is ever narrower than the text it holds.
///
/// One layout for both arrangements (`macos/DESIGN.md`, Layout): the cells are the same views either way. A cell
/// says what it is with `versionCell(_:)`; a row starts at its label.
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
        let rows = rows(of: subviews)
        let width = width(for: proposal.width, rows)
        return CGSize(width: width, height: frames(rows, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for placement in frames(rows(of: subviews), width: bounds.width).placements {
            placement.subview.place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                anchor: .topLeading, proposal: placement.proposal)
        }
    }

    // MARK: - Rows

    private struct Row {
        var separator: LayoutSubview?
        var label: LayoutSubview?
        var version: LayoutSubview?
        var detail: LayoutSubview?
        var trailing: LayoutSubview?
    }

    private struct Placement {
        let subview: LayoutSubview
        let origin: CGPoint
        let proposal: ProposedViewSize
    }

    /// The cells in rows: a separator belongs to the row it precedes, and each label starts a row.
    private func rows(of subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var pending: LayoutSubview?
        for subview in subviews {
            switch subview[VersionCellKey.self] {
            case .separator:
                pending = subview
            case .label:
                rows.append(Row(separator: pending, label: subview))
                pending = nil
            case .version where !rows.isEmpty:
                rows[rows.count - 1].version = subview
            case .detail where !rows.isEmpty:
                rows[rows.count - 1].detail = subview
            case .trailing where !rows.isEmpty:
                rows[rows.count - 1].trailing = subview
            case .version, .detail, .trailing:
                break
            }
        }
        return rows
    }

    /// The width of the widest trailing cell on one line.
    private func trailingWidth(_ rows: [Row]) -> CGFloat {
        rows.compactMap { $0.trailing?.sizeThatFits(.unspecified).width }.max() ?? 0
    }

    /// Where the version column starts.
    private var versionX: CGFloat { labelWidth + spacing }

    /// The card's width: the proposed one, never under the label and version columns (a zero-width probe would
    /// otherwise measure the stacked text a letter per line); without a proposal, the four columns on one line,
    /// the detail at `minDetailWidth` at least, so that `frames` draws four columns at the width reported.
    private func width(for proposed: CGFloat?, _ rows: [Row]) -> CGFloat {
        guard let proposed, proposed.isFinite else {
            let detail = rows.compactMap { $0.detail?.sizeThatFits(.unspecified).width }.max() ?? 0
            return versionX + versionWidth + max(detail, Self.minDetailWidth) + trailingWidth(rows) + 2 * spacing
        }
        return max(proposed, versionX + versionWidth)
    }

    /// Every cell's place in a card `width` wide, and the rows' height.
    private func frames(_ rows: [Row], width: CGFloat) -> (placements: [Placement], height: CGFloat) {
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
        return (placements, y)
    }
}

private struct VersionCellKey: LayoutValueKey {
    static let defaultValue = VersionRows.Cell.detail
}

extension View {
    /// Which cell of a `VersionRows` row this view is.
    func versionCell(_ cell: VersionRows.Cell) -> some View {
        layoutValue(key: VersionCellKey.self, value: cell)
    }
}
