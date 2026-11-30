import AppKit
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The list's filter bar (S2, G21) wraps: every chip whole and inside the bar at every list column width, one
/// line as an `HStack` draws it where all fit, and line breaks that do not depend on the counts. The real
/// `FilterChipBar` in a borderless window that is never shown; `StableFlowLayout` records what it placed.
@Suite(.serialized) @MainActor struct FilterChipBarLayoutTests {
    // MARK: - Line breaks

    @Test func noChipsMakeNoLines() {
        #expect(StableFlowLayout.lines(widths: [], available: 300, spacing: 6) == [])
    }

    @Test func chipsThatFitExactlyStayOnOneLine() {
        #expect(StableFlowLayout.lines(widths: [50, 50, 50], available: 162, spacing: 6) == [[0, 1, 2]])
        #expect(StableFlowLayout.lines(widths: [50, 50, 50], available: 161.5, spacing: 6) == [[0, 1], [2]])
    }

    @Test func aChipWiderThanTheLineGetsALineOfItsOwn() {
        #expect(StableFlowLayout.lines(widths: [400], available: 300, spacing: 6) == [[0]])
        #expect(StableFlowLayout.lines(widths: [40, 400, 40], available: 300, spacing: 6) == [[0], [1], [2]])
    }

    /// Lines break on the break widths, while every frame keeps its own size and packs from the leading edge.
    @Test func framesBreakOnTheBreakWidthsAndDrawTheOwnSizes() {
        let sizes = [CGSize(width: 40, height: 22), CGSize(width: 50, height: 22), CGSize(width: 30, height: 22)]
        let drawn = StableFlowLayout.frames(sizes: sizes, breakWidths: [40, 50, 30], available: 132, spacing: 6)
        #expect(drawn.map(\.origin) == [CGPoint(x: 0, y: 0), CGPoint(x: 46, y: 0), CGPoint(x: 102, y: 0)])
        let reserved = StableFlowLayout.frames(sizes: sizes, breakWidths: [40, 60, 30], available: 132, spacing: 6)
        #expect(reserved.map(\.origin) == [CGPoint(x: 0, y: 0), CGPoint(x: 46, y: 0), CGPoint(x: 0, y: 28)])
        #expect(reserved.map(\.size) == sizes)
    }

    /// The one-line width is summed as the line breaks sum it: proposed back, it never wraps, whatever the
    /// rounding of fractional widths.
    @Test func theIdealWidthNeverWraps() {
        let sets: [[CGFloat]] = [
            [39, 136.5, 93, 102, 98], [0.1, 0.2, 0.3, 0.7, 1.1, 1e9, 0.3], [33.3, 66.6, 99.9, 12.7, 0.05], [CGFloat](),
        ]
        let spacings: [CGFloat] = [6, 0.1, 1.0 / 3]
        for widths in sets {
            for spacing in spacings {
                let packed = StableFlowLayout.packedWidth(widths: widths, spacing: spacing)
                #expect(StableFlowLayout.lines(widths: widths, available: packed, spacing: spacing).count <= 1)
            }
        }
    }

    /// With no width proposed the bar is one line as wide as its break widths, for every count.
    @Test(arguments: [[Filter: Int](), counts, [.needsAttention: 88, .updates: 88]])
    func theBarWithoutAProposedWidthIsOneLine(counts: [Filter: Int]) {
        let own = NSHostingView(rootView: FilterChipBar(counts: counts, selection: .constant(.all))).fittingSize
        let widest = NSHostingView(
            rootView: HStack(spacing: Spacing.inline) {
                ForEach(Filter.allCases, id: \.self) { Self.chip($0, counts: [.needsAttention: 88, .updates: 88]) }
            }
        )
        .fittingSize
        #expect(own == widest)
        #expect(own.height == Size.chip)
    }

    /// A template lends its width to the subview before it, the widest of several; one with no subview before
    /// it takes no place and breaks no line.
    @Test(.timeLimit(.minutes(1)), arguments: [(CGFloat(116), 1), (115.5, 2)])
    func templatesOnlyLendTheirWidth(width: CGFloat, lines: Int) throws {
        func box(_ width: CGFloat) -> some View { Color.red.frame(width: width, height: 22) }
        let placement = try Self.place(width: width) {
            StableFlowLayout(spacing: 6) {
                box(500).flowBreakTemplate()
                box(40)
                box(80).flowBreakTemplate()
                box(60).flowBreakTemplate()
                box(30)
            }
        }
        #expect(placement.frames.map(\.size) == [CGSize(width: 40, height: 22), CGSize(width: 30, height: 22)])
        #expect(placement.frames[0].origin == .zero)
        #expect(placement.frames[1].origin == (lines == 1 ? CGPoint(x: 46, y: 0) : CGPoint(x: 0, y: 28)))
    }

    // MARK: - The bar

    nonisolated static let counts: [Filter: Int] = [.needsAttention: 8, .updates: 3]

    /// The usable widths of the list column at its 300 pt minimum and 360 pt ideal (12 pt padding a side).
    nonisolated static let minimumWidth = Size.listMinWidth - 2 * Spacing.m
    nonisolated static let idealWidth = Size.listWidth - 2 * Spacing.m

    /// Every chip is inside the bar at its own untruncated size, in reading order, with no two overlapping.
    @Test(.timeLimit(.minutes(1)), arguments: [minimumWidth, idealWidth, 400, 640])
    func everyChipIsWholeAndInsideTheBar(width: CGFloat) throws {
        let placement = try Self.place(counts: Self.counts, width: width)
        #expect(placement.size.width == width)
        #expect(placement.frames.count == Filter.allCases.count)
        for (filter, frame) in zip(Filter.allCases, placement.frames) {
            #expect(Self.isWhole(frame.size, Self.chip(filter, counts: Self.counts)), "\(filter) is \(frame.size)")
        }
        let bar = CGRect(origin: .zero, size: placement.size)
        for (index, frame) in placement.frames.enumerated() {
            #expect(bar.contains(frame), "chip \(index) at \(frame) leaves \(bar)")
            for other in placement.frames[..<index] {
                #expect(!frame.intersects(other))
                #expect(frame.minY > other.minY || (frame.minY == other.minY && frame.minX >= other.maxX))
            }
        }
    }

    /// The fifth chip, never in view before, and how many lines the column's two named widths take.
    @Test(.timeLimit(.minutes(1)), arguments: [(minimumWidth, 3), (idealWidth, 2), (640, 1)])
    func theBarTakesAsManyLinesAsTheWidthNeeds(width: CGFloat, lines: Int) throws {
        let placement = try Self.place(counts: Self.counts, width: width)
        #expect(Set(placement.frames.map(\.minY)).count == lines)
        #expect(placement.size.height == CGFloat(lines) * Size.chip + CGFloat(lines - 1) * Spacing.inline)
    }

    /// Where all five fit, the bar is the one line an `HStack` with `Spacing.inline` draws: each chip `Spacing.inline`
    /// after the one before, the same width in all, the same 22 pt height.
    @Test(.timeLimit(.minutes(1))) func aWideBarIsTheOneLineAnHStackDraws() throws {
        let placement = try Self.place(counts: Self.counts, width: 640)
        let stack = NSHostingView(
            rootView: HStack(spacing: Spacing.inline) {
                ForEach(Filter.allCases, id: \.self) { Self.chip($0, counts: Self.counts) }
            }
        )
        .fittingSize
        var x: CGFloat = 0
        for frame in placement.frames {
            #expect(frame.origin == CGPoint(x: x, y: 0))
            x = frame.maxX + Spacing.inline
        }
        let packed = try #require(placement.frames.last).maxX
        #expect(packed.rounded(.up) == stack.width)
        #expect(placement.size == CGSize(width: 640, height: stack.height))
        #expect(stack.height == Size.chip)
    }

    /// A count appearing, changing, reaching two digits or going away (offline drops Updates') moves no chip to
    /// another line and leaves the bar's height alone, at every width from the minimum to one line.
    @Test(.timeLimit(.minutes(1))) func countsNeverMoveAChipToAnotherLine() throws {
        let countSets: [[Filter: Int]] = [
            [:], [.needsAttention: 0, .updates: 0], [.needsAttention: 8], [.updates: 3], Self.counts,
            [.needsAttention: 40, .updates: 17], [.needsAttention: 88, .updates: 88],
        ]
        for width in stride(from: Self.minimumWidth, through: 520, by: 4) {
            let rows = try countSets.map { try Self.place(counts: $0, width: width) }
            let lines = rows.map { $0.frames.map(\.minY) }
            #expect(Set(lines).count == 1, "lines differ with the counts at \(width) pt: \(lines)")
            #expect(rows.allSatisfy { $0.size == rows[0].size })
        }
    }

    @Test func onlyTheChipsThatCountReserveABadge() {
        #expect(Filter.allCases.filter(FilterChipBar.reservesCount) == [.needsAttention, .updates])
        #expect(FilterChipBar.reservedCount == 88)
    }

    /// The hidden copy that reserves a count's room is exactly as large as the chip it stands for.
    @Test(arguments: [nil, 3, 88, 1234] as [Int?])
    func theSizerIsAsLargeAsItsChip(count: Int?) {
        let chip = NSHostingController(rootView: FilterChip("Updates", count: count, isActive: false) {})
        let sizer = NSHostingController(rootView: FilterChipSizer(title: "Updates", count: count))
        #expect(sizer.sizeThatFits(in: .zero) == chip.sizeThatFits(in: .zero))
        #expect(sizer.view.fittingSize == chip.view.fittingSize)
    }

    // MARK: - Accessibility

    /// VoiceOver finds one button per filter and nothing else, named by its title and count and enabled; the
    /// hidden copies that reserve a badge's room (count 88) are no part of the tree.
    @Test(.timeLimit(.minutes(1))) func theHiddenBreakTemplatesAreNotInTheAccessibilityTree() throws {
        _ = NSApplication.shared
        // Without it an offscreen hosting view builds no accessibility tree.
        // Sent by name: the method is the deprecated informal protocol's, and nothing newer sets this attribute.
        NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true),
            with: "AXEnhancedUserInterface")
        let host = NSHostingView(
            rootView: FilterChipBar(counts: Self.counts, selection: .constant(.all)).frame(width: Self.idealWidth))
        host.frame = NSRect(x: 0, y: 0, width: Self.idealWidth, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        defer { window.close() }
        ActivityDrawerHostTests.settle(window, host)

        let nodes = Self.accessibilityNodes(of: host)
        let buttons = nodes.filter { $0.accessibilityRole?() == .button }
        let expected = Filter.allCases.map { filter in
            guard let count = Self.counts[filter] else { return FilterCopy.title(filter) }
            let badge = CountBadge.accessibilityLabel(count: count, severity: FilterChipBar.countSeverity(filter))
            return FilterCopy.title(filter) + ", " + badge
        }
        #expect(buttons.map { $0.accessibilityLabel?() ?? "" } == expected)
        #expect(nodes.count == buttons.count)
        #expect(buttons.allSatisfy { $0.isAccessibilityEnabled?() == true })
        let spoken = nodes.compactMap { $0.accessibilityLabel?() }
        #expect(!spoken.contains { $0.contains(FilterChipBar.reservedCount.formatted()) }, "\(spoken)")
    }

    /// Every accessibility element under `element`, depth first. SwiftUI's nodes answer the accessibility
    /// methods without declaring the protocol, so they are asked as plain objects.
    static func accessibilityNodes(of element: AnyObject) -> [AnyObject] {
        let children = (element.accessibilityChildren?() ?? []).map { $0 as AnyObject }
        return children.flatMap { [$0] + accessibilityNodes(of: $0) }
    }

    // MARK: - Helpers

    /// What `StableFlowLayout` placed for the bar at `width`.
    static func place(counts: [Filter: Int], width: CGFloat) throws -> StableFlowLayout.Placement {
        try place(width: width) { FilterChipBar(counts: counts, selection: .constant(.all)) }
    }

    /// What `StableFlowLayout` placed for `content` at `width`. Nothing suspends between the layout and the read.
    static func place(width: CGFloat, @ViewBuilder content: () -> some View) throws -> StableFlowLayout.Placement {
        _ = NSApplication.shared
        StableFlowLayout.lastPlacement = nil
        let host = NSHostingView(
            rootView: content()
                .frame(width: width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Closed here, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        return try #require(StableFlowLayout.lastPlacement)
    }

    /// A filter's chip as the bar draws it, with its count's badge.
    static func chip(_ filter: Filter, counts: [Filter: Int]) -> FilterChip {
        FilterChip(
            FilterCopy.title(filter), count: counts[filter], countSeverity: FilterChipBar.countSeverity(filter),
            isActive: filter == .all
        ) {}
    }

    /// The placed size is the size the chip draws at on its own: nothing was squeezed, so no title is cut. A
    /// hosting view reports that size rounded up to whole points.
    static func isWhole(_ placed: CGSize, _ chip: FilterChip) -> Bool {
        let own = NSHostingView(rootView: chip).fittingSize
        return placed.height == own.height && placed.width.rounded(.up) == own.width
    }
}
