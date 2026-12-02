import SwiftUI

/// The detail's "Available to" table: per agent its name, the directory it reads and the link's state, three
/// subviews in that order. While the three columns fit, each as wide as its widest cell, a row is one line on
/// one text baseline, as a grid draws it. In a narrower column (the detail at the window's minimum width) the
/// directory goes under the name and the state at the column's width, so a long directory is cut, in its
/// middle, before anything else. When even the name and the state are wider than the column, the name is cut and
/// the state stays whole (it says what is wrong); nothing is ever placed outside the width the table is given.
/// The subviews come in threes: a view left over (a debug build stops at one) goes on a line of its own under the
/// agents, not over them, and widens no column (`StrayViews`).
///
/// One layout for both arrangements (`macos/DESIGN.md`, Layout): the cells are the same views either way.
struct AgentLines: Layout {
    /// The gap between columns.
    let spacing: CGFloat
    /// The gap between agents.
    let rowSpacing: CGFloat
    /// Pixels per point (`displayScale`): a cell's drop to the line's baseline is a whole number of pixels, as a
    /// grid places it. The state's warning glyph has a baseline a quarter point off the text's, which would
    /// otherwise make its line that much taller than a grid's.
    let displayScale: CGFloat

    /// The cells of one agent.
    static let columns = 3

    /// The directory goes under the name and the state: the three columns, `widths` wide, do not fit in `width`.
    static func isStacked(width: CGFloat, widths: [CGFloat], spacing: CGFloat) -> Bool {
        widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0)) > width
    }

    /// The subviews after the last whole agent, of `count` subviews: none when they come in threes.
    static func leftovers(count: Int) -> Range<Int> {
        (count - count % columns)..<count
    }

    /// The least of a cut name that is left beside the state: a few characters and the ellipsis.
    static let minNameWidth: CGFloat = 32

    /// The widths of the name and the state on the first line of a stacked agent, in a table `width` wide: both
    /// whole when they fit; else the state whole and the name cut, down to `minNameWidth`, where the state gives
    /// way too. Together with the gap they are never wider than `width`.
    static func firstLine(
        width: CGFloat, name: CGFloat, state: CGFloat, spacing: CGFloat
    ) -> (name: CGFloat, state: CGFloat) {
        let room = max(width - spacing, 0)
        let nameWidth = min(name, max(room - state, min(minNameWidth, room)))
        return (nameWidth, min(state, room - nameWidth))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let leftovers = Self.leftovers(count: subviews.count)
        if !leftovers.isEmpty {
            StrayViews.report("AgentLines takes a name, a directory and a state per agent")
        }
        let widths = columnWidths(subviews)
        let columnsWidth: CGFloat = widths.reduce(0, +) + spacing * CGFloat(Self.columns - 1)
        let widestLeftover: CGFloat = leftovers.map { subviews[$0].sizeThatFits(.unspecified).width }.max() ?? 0
        let ideal = max(columnsWidth, widestLeftover)
        // Never wider than proposed: every cell is one line and gives way (`firstLine`), so a narrow probe
        // measures the same height as the column does.
        let width = proposal.width.map { $0.isFinite ? min(max($0, 0), ideal) : ideal } ?? ideal
        return CGSize(width: width, height: frames(subviews, width: width, widths: widths).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for placement in frames(subviews, width: bounds.width, widths: columnWidths(subviews)).placements {
            placement.subview.place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                anchor: .topLeading, proposal: placement.proposal)
        }
    }

    /// The table's first text baseline is its first line's, as a grid's is: the card aligns the row's label on it.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGFloat? {
        guard guide == .firstTextBaseline else { return nil }
        let widths = columnWidths(subviews)
        let stacked = Self.isStacked(width: bounds.width, widths: widths, spacing: spacing)
        // The first line's cells: every column, or the name and the state when the directory is under them.
        let ascent = subviews.prefix(Self.columns).enumerated()
            .filter { !stacked || $0.offset != 1 }
            .map { $0.element.dimensions(in: .unspecified)[VerticalAlignment.firstTextBaseline] }
            .max()
        return ascent.map { bounds.minY + $0 }
    }

    // MARK: - Derived

    private struct Placement {
        let subview: LayoutSubview
        let origin: CGPoint
        let proposal: ProposedViewSize
    }

    /// Each column's width: its widest cell on one line, among the whole agents.
    private func columnWidths(_ subviews: Subviews) -> [CGFloat] {
        let cells = Self.leftovers(count: subviews.count).lowerBound
        return (0..<Self.columns)
            .map { column in
                stride(from: column, to: cells, by: Self.columns)
                    .map { subviews[$0].sizeThatFits(.unspecified).width }
                    .max() ?? 0
            }
    }

    private func frames(
        _ subviews: Subviews, width: CGFloat, widths: [CGFloat]
    ) -> (placements: [Placement], height: CGFloat) {
        let stacked = Self.isStacked(width: width, widths: widths, spacing: spacing)
        var placements: [Placement] = []
        var y: CGFloat = 0
        for start in stride(from: 0, to: subviews.count - Self.columns + 1, by: Self.columns) {
            if start > 0 {
                y += rowSpacing
            }
            let name = subviews[start]
            let path = subviews[start + 1]
            let state = subviews[start + 2]
            // The cells on the agent's first line, each with its x and the width it is offered.
            var line: [(LayoutSubview, CGFloat, ProposedViewSize)] = []
            if stacked {
                let first = Self.firstLine(width: width, name: widths[0], state: widths[2], spacing: spacing)
                line.append((name, 0, ProposedViewSize(width: first.name, height: nil)))
                line.append((state, first.name + spacing, ProposedViewSize(width: first.state, height: nil)))
            } else {
                line.append((name, 0, ProposedViewSize(width: widths[0], height: nil)))
                line.append((path, widths[0] + spacing, ProposedViewSize(width: widths[1], height: nil)))
                line.append(
                    (state, widths[0] + widths[1] + 2 * spacing, ProposedViewSize(width: widths[2], height: nil)))
            }
            let measured = line.map { cell in (cell, cell.0.dimensions(in: cell.2)) }
            let ascent = measured.map { $0.1[VerticalAlignment.firstTextBaseline] }.max() ?? 0
            var bottom = y
            for (cell, dimensions) in measured {
                let drop = ascent - dimensions[VerticalAlignment.firstTextBaseline]
                let top = y + (drop * displayScale).rounded(.toNearestOrEven) / displayScale
                placements.append(Placement(subview: cell.0, origin: CGPoint(x: cell.1, y: top), proposal: cell.2))
                bottom = max(bottom, top + dimensions.height)
            }
            y = bottom
            if stacked {
                let proposal = ProposedViewSize(width: width, height: nil)
                placements.append(Placement(subview: path, origin: CGPoint(x: 0, y: y), proposal: proposal))
                y += path.sizeThatFits(proposal).height
            }
        }
        // Views after the last whole agent, under the table (`StrayViews`).
        let proposal = ProposedViewSize(width: width, height: nil)
        let leftovers = Self.leftovers(count: subviews.count).map { subviews[$0] }
        let lines = StrayViews.lines(
            under: y, heights: leftovers.map { $0.sizeThatFits(proposal).height }, spacing: rowSpacing)
        for (subview, top) in zip(leftovers, lines.tops) {
            placements.append(Placement(subview: subview, origin: CGPoint(x: 0, y: top), proposal: proposal))
        }
        return (placements, lines.bottom)
    }
}
