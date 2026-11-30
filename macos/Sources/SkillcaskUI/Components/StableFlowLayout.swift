import SwiftUI

/// Lays subviews out left to right at their own sizes and wraps them like `FlowLayout`, but can break lines on
/// a width other than the drawn one: a subview marked `flowBreakTemplate()` is never shown in a place of its own;
/// it lends its width to the subview before it, whose line break then counts the wider of the two. The list's
/// filter chips (G21) follow each count chip with a hidden copy that carries a two-digit badge, so the lines
/// change only with the width, never when a count appears, changes or goes away. Lines are packed from the
/// leading edge with `spacing` between subviews and between lines, exactly as an `HStack` places one line.
///
/// It claims the whole proposed width: reporting the packed width would get it re-proposed narrower than the
/// breaks were computed for, and it would wrap again.
struct StableFlowLayout: Layout {
    let spacing: CGFloat

    /// Marks a subview as the break template of the subview before it.
    struct BreakTemplate: LayoutValueKey {
        static let defaultValue = false
    }

    /// The indices of `widths` on each line: a subview goes to a new line when the current one is not empty and it
    /// would end past `available`. A subview wider than the line gets a line of its own.
    static func lines(widths: [CGFloat], available: CGFloat, spacing: CGFloat) -> [[Int]] {
        var lines: [[Int]] = []
        var lineWidth: CGFloat = 0
        for (index, width) in widths.enumerated() {
            let end = lineWidth + spacing + width
            if let last = lines.indices.last, end <= available {
                lines[last].append(index)
                lineWidth = end
            } else {
                lines.append([index])
                lineWidth = width
            }
        }
        return lines
    }

    /// The width of `widths` on one line, summed as `lines` sums it: a layout given exactly this width never wraps.
    static func packedWidth(widths: [CGFloat], spacing: CGFloat) -> CGFloat {
        guard let first = widths.first else { return 0 }
        return widths.dropFirst().reduce(first) { $0 + spacing + $1 }
    }

    /// Each subview's frame, origin at zero: `lines` over `breakWidths`, every subview drawn at its own `sizes`
    /// entry, a line as tall as its tallest subview.
    static func frames(sizes: [CGSize], breakWidths: [CGFloat], available: CGFloat, spacing: CGFloat) -> [CGRect] {
        var frames = sizes.map { CGRect(origin: .zero, size: $0) }
        var y: CGFloat = 0
        for line in lines(widths: breakWidths, available: available, spacing: spacing) {
            var x: CGFloat = 0
            for index in line {
                frames[index].origin = CGPoint(x: x, y: y)
                x += sizes[index].width + spacing
            }
            y += (line.map { sizes[$0].height }.max() ?? 0) + spacing
        }
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let items = Self.items(subviews)
        let breakWidths = items.map(\.breakWidth)
        // No width to fill: one line, as wide as its break widths, so the ideal width never wraps when proposed back.
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let frames = Self.frames(
            sizes: items.map(\.size), breakWidths: breakWidths, available: proposed ?? .infinity, spacing: spacing)
        let width = proposed ?? Self.packedWidth(widths: breakWidths, spacing: spacing)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let items = Self.items(subviews)
        let frames = Self.frames(
            sizes: items.map(\.size), breakWidths: items.map(\.breakWidth), available: bounds.width, spacing: spacing)
        for (item, frame) in zip(items, frames) {
            let origin = CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY)
            subviews[item.index].place(at: origin, proposal: .unspecified)
            // A template is hidden by its owner; it sits under the subview it measures for.
            for template in item.templates {
                subviews[template].place(at: origin, proposal: .unspecified)
            }
        }
        #if DEBUG
            Self.lastPlacement = Placement(size: bounds.size, frames: frames)
        #endif
    }

    /// A drawn subview: its index, its own size, and the width its line break counts.
    private struct Item {
        let index: Int
        let size: CGSize
        var breakWidth: CGFloat
        var templates: [Int] = []
    }

    /// The drawn subviews in order, each with the widest of the templates that follow it. A template with no
    /// subview before it measures for nothing: it takes no place and breaks no line.
    private static func items(_ subviews: Subviews) -> [Item] {
        var items: [Item] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if subview[BreakTemplate.self] {
                guard let last = items.indices.last else { continue }
                items[last].breakWidth = max(items[last].breakWidth, size.width)
                items[last].templates.append(index)
            } else {
                items.append(Item(index: index, size: size, breakWidth: size.width))
            }
        }
        return items
    }

    #if DEBUG
        /// What the last `placeSubviews` of any `StableFlowLayout` did: the bounds' size and the drawn subviews'
        /// frames in them (templates left out). Debug builds only, for `FilterChipBarLayoutTests`; a reader must
        /// not suspend between the layout and the read, or another layout's placement may be what it finds.
        struct Placement: Equatable {
            let size: CGSize
            let frames: [CGRect]
        }

        nonisolated(unsafe) static var lastPlacement: Placement?
    #endif
}

extension View {
    /// Makes this view the break template of the subview before it in a `StableFlowLayout`: hidden, so neither
    /// drawn, clickable nor in the accessibility tree, it only lends its width to that subview's line break. A
    /// template is never a control: a hidden button could still be a stop for the keyboard.
    func flowBreakTemplate() -> some View {
        hidden()
            .layoutValue(key: StableFlowLayout.BreakTemplate.self, value: true)
    }
}
