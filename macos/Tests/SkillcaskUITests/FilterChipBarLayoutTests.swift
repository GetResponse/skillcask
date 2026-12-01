import AppKit
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The list's filter bar (S2, G21) wraps: every chip whole and inside the bar at every list column width, one
/// line as an `HStack` draws it where all fit, and line breaks that do not depend on the counts. Where the chips
/// go is `StableFlowLayout.frames` over the chips' measured sizes; the real `FilterChipBar` must then be exactly
/// as large as those frames, and the layout's own placement is read back from boxes in a borderless window that
/// is never shown.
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
    /// it takes no place and breaks no line. Read from where the layout placed the two drawn boxes.
    @Test(.timeLimit(.minutes(1)), arguments: [(CGFloat(116), 1), (115.5, 2)])
    func templatesOnlyLendTheirWidth(width: CGFloat, lines: Int) throws {
        let frames = try Self.placed(width: width, count: 2) { placed in
            StableFlowLayout(spacing: 6) {
                Self.box(500).flowBreakTemplate()
                Self.box(40).placed(0, in: placed)
                Self.box(80).flowBreakTemplate()
                Self.box(60).flowBreakTemplate()
                Self.box(30).placed(1, in: placed)
            }
        }
        #expect(frames.map(\.size) == [CGSize(width: 40, height: 22), CGSize(width: 30, height: 22)])
        #expect(frames[0].origin == .zero)
        #expect(frames[1].origin == (lines == 1 ? CGPoint(x: 46, y: 0) : CGPoint(x: 0, y: 28)))
    }

    /// A subview wider than the bar is offered the bar's width: a one-line title truncates on a line of its own
    /// instead of running past the edge, and the next subview still starts a line below it.
    @Test(.timeLimit(.minutes(1))) func aSubviewWiderThanTheBarTruncatesInsideIt() throws {
        let title = String(repeating: "Needs attention ", count: 8)
        let own: CGFloat = NSHostingView(rootView: Text(title).lineLimit(1)).fittingSize.width
        #expect(own > 120)
        let frames = try Self.placed(width: 120, count: 2) { placed in
            StableFlowLayout(spacing: 6) {
                Text(title).lineLimit(1).placed(0, in: placed)
                Self.box(30).placed(1, in: placed)
            }
        }
        #expect(frames[0].minX == 0)
        #expect(frames[0].width <= 120)
        #expect(frames[0].width > 60)
        #expect(frames[1].origin == CGPoint(x: 0, y: frames[0].height + 6))
    }

    /// A subview that fits draws at its own measured size, not squeezed nor stretched to the bar, and the lines
    /// start at the bar's origin wherever the bar sits (here inside padding).
    @Test(.timeLimit(.minutes(1))) func subviewsThatFitDrawAtTheirOwnSizeFromTheBarsOrigin() throws {
        let chip = FilterChip("Updates", count: 3, countSeverity: .update, isActive: false) {}
        let chipSize: CGSize = Self.measure([chip])[0]
        let inset = EdgeInsets(top: 7, leading: 11, bottom: 5, trailing: 13)
        let frames = try Self.placed(width: 144, count: 2) { placed in
            StableFlowLayout(spacing: 6) {
                chip.placed(0, in: placed)
                // As wide as it is offered: its ideal 40 pt only when offered no more.
                Color.red.frame(minWidth: 10, idealWidth: 40, maxWidth: .infinity).frame(height: 22)
                    .placed(1, in: placed)
            }
            .padding(inset)
        }
        #expect(frames[0] == CGRect(origin: CGPoint(x: 11, y: 7), size: chipSize))
        let secondX: CGFloat = chipSize.width + 6 + 11
        let fitsAfter: Bool = chipSize.width + 6 + 40 <= 120
        let second = fitsAfter ? CGPoint(x: secondX, y: 7) : CGPoint(x: 11, y: 7 + chipSize.height + 6)
        #expect(frames[1] == CGRect(origin: second, size: CGSize(width: 40, height: 22)))
    }

    /// Placing offers a subview its own size's width, so a subview that fits draws exactly as measured.
    @Test func aSubviewThatFitsIsOfferedItsOwnWidth() {
        let bounds = CGRect(x: 10, y: 0, width: 120, height: 50)
        let fits = StableFlowLayout.proposal(CGSize(width: 80.5, height: 22), in: bounds)
        #expect(fits == ProposedViewSize(width: 80.5, height: nil))
        let tooWide = StableFlowLayout.proposal(CGSize(width: 400, height: 22), in: bounds)
        #expect(tooWide == ProposedViewSize(width: 120, height: nil))
    }

    // MARK: - The bar

    nonisolated static let counts: [Filter: Int] = [.needsAttention: 8, .updates: 3]

    /// The usable widths of the list column at its 300 pt minimum and 360 pt ideal (12 pt padding a side).
    nonisolated static let minimumWidth = Size.listMinWidth - 2 * Spacing.m
    nonisolated static let idealWidth = Size.listWidth - 2 * Spacing.m

    /// Every chip is inside the bar at its own untruncated size, in reading order, with no two overlapping.
    @Test(.timeLimit(.minutes(1)), arguments: [minimumWidth, idealWidth, 400, 640])
    func everyChipIsWholeAndInsideTheBar(width: CGFloat) {
        let placement = Self.place(counts: Self.counts, width: width)
        #expect(Self.barSize(counts: Self.counts, width: width) == placement.size)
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
    func theBarTakesAsManyLinesAsTheWidthNeeds(width: CGFloat, lines: Int) {
        let placement = Self.place(counts: Self.counts, width: width)
        #expect(Set(placement.frames.map(\.minY)).count == lines)
        let height: CGFloat = CGFloat(lines) * Size.chip + CGFloat(lines - 1) * Spacing.inline
        #expect(placement.size.height == height)
        #expect(Self.barSize(counts: Self.counts, width: width) == CGSize(width: width, height: height))
    }

    /// Where all five fit, the bar is the one line an `HStack` with `Spacing.inline` draws: each chip `Spacing.inline`
    /// after the one before, the same width in all, the same 22 pt height.
    @Test(.timeLimit(.minutes(1))) func aWideBarIsTheOneLineAnHStackDraws() throws {
        let placement = Self.place(counts: Self.counts, width: 640)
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
        #expect(Self.barSize(counts: Self.counts, width: 640) == placement.size)
        #expect(stack.height == Size.chip)
    }

    /// No count up to 99 draws a badge wider than the 88 a chip reserves: its digits are tabular (G21).
    @Test(.timeLimit(.minutes(1))) func noTwoDigitCountIsWiderThanTheReservedOne() {
        let counts: [Int] = Array(1...99)
        let badges: [CGSize] = Self.measure(counts.map { CountBadge($0, severity: .error, variant: .small) })
        let reserved: CGSize =
            Self.measure([CountBadge(FilterChipBar.reservedCount, severity: .error, variant: .small)])[0]
        for (count, badge) in zip(counts, badges) {
            #expect(badge.width <= reserved.width, "\(count) is \(badge.width) pt, 88 is \(reserved.width) pt")
            #expect(badge.height == reserved.height)
        }
        let twoDigits: Set<CGFloat> = Set(badges[9...].map(\.width))
        #expect(twoDigits == [reserved.width])
    }

    /// The bar's lines follow the width only: with no count, any count up to 99, or none offline, the real bar is
    /// as large as the reserved badges make it, at the named widths and on both sides of the one-line break.
    @Test(.timeLimit(.minutes(1))) func countsNeverMoveAChipToAnotherLine() {
        let countSets: [[Filter: Int]] = [
            [:], [.needsAttention: 0, .updates: 0], [.needsAttention: 8], [.updates: 3], Self.counts,
            [.needsAttention: 40, .updates: 17], [.needsAttention: 88, .updates: 88],
        ]
        let oneLine: CGFloat = Self.oneLineWidth()
        let widths: [CGFloat] = [Self.minimumWidth, Self.idealWidth, oneLine - 0.5, oneLine, 640]
        for width in widths {
            let expected: CGSize = Self.place(counts: [.needsAttention: 88, .updates: 88], width: width).size
            for counts in countSets {
                #expect(Self.barSize(counts: counts, width: width) == expected, "\(counts) at \(width) pt")
            }
        }
        #expect(Self.barSize(counts: [:], width: oneLine).height == Size.chip)
        #expect(Self.barSize(counts: [:], width: oneLine - 0.5).height > Size.chip)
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

    /// The bar's size and its chips' frames in it.
    struct Placement {
        let size: CGSize
        let frames: [CGRect]
    }

    /// Where the bar's chips go at `width`, and the bar's size: `StableFlowLayout.frames` over each chip's
    /// measured size, a counting chip's line break as wide as its 88 sizer when that is wider.
    static func place(counts: [Filter: Int], width: CGFloat) -> Placement {
        let frames = StableFlowLayout.frames(
            sizes: chipSizes(counts: counts), breakWidths: breakWidths(counts: counts), available: width,
            spacing: Spacing.inline)
        let height: CGFloat = frames.map(\.maxY).max() ?? 0
        return Placement(size: CGSize(width: width, height: height), frames: frames)
    }

    static func chipSizes(counts: [Filter: Int]) -> [CGSize] {
        measure(Filter.allCases.map { chip($0, counts: counts) })
    }

    static func breakWidths(counts: [Filter: Int]) -> [CGFloat] {
        let chips: [CGSize] = chipSizes(counts: counts)
        let sizers: [CGSize] = measure(
            Filter.allCases.map { FilterChipSizer(title: FilterCopy.title($0), count: FilterChipBar.reservedCount) })
        var widths: [CGFloat] = []
        for (index, filter) in Filter.allCases.enumerated() {
            let own: CGFloat = chips[index].width
            widths.append(FilterChipBar.reservesCount(filter) ? max(own, sizers[index].width) : own)
        }
        return widths
    }

    /// The narrowest width that holds every chip on one line with its reserved badge.
    static func oneLineWidth() -> CGFloat {
        StableFlowLayout.packedWidth(widths: breakWidths(counts: [:]), spacing: Spacing.inline)
    }

    /// The size the real bar takes when offered `width`.
    static func barSize(counts: [Filter: Int], width: CGFloat) -> CGSize {
        measure(
            [FilterChipBar(counts: counts, selection: .constant(.all))],
            proposal: ProposedViewSize(width: width, height: nil))[0]
    }

    /// The sizes `views` answer `proposal` with, unrounded, as a `Layout` asks its subviews.
    static func measure<V: View>(_ views: [V], proposal: ProposedViewSize = .unspecified) -> [CGSize] {
        let sink = Sink()
        let host = NSHostingView(
            rootView: Measure(proposal: proposal, sink: sink) {
                ForEach(views.indices, id: \.self) { views[$0] }
            })
        _ = host.fittingSize
        return sink.sizes
    }

    /// Records its subviews' answers to one proposal.
    private struct Measure: Layout {
        let proposal: ProposedViewSize
        let sink: Sink

        func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            sink.sizes = subviews.map { $0.sizeThatFits(proposal) }
            return .zero
        }

        func placeSubviews(in _: CGRect, proposal _: ProposedViewSize, subviews _: Subviews, cache: inout ()) {}
    }

    /// What `Measure` and `placed(_:in:)` record. Written by a layout pass or a geometry change and read by the
    /// test that hosts them, all on the main thread.
    final class Sink: @unchecked Sendable {
        var sizes: [CGSize] = []
        var frames: [Int: CGRect] = [:]
    }

    /// Where `content`'s subviews marked `placed(_:in:)` were drawn at `width`, in the bar's coordinates.
    static func placed(width: CGFloat, count: Int, @ViewBuilder content: (Sink) -> some View) throws -> [CGRect] {
        _ = NSApplication.shared
        let sink = Sink()
        let host = NSHostingView(
            rootView: content(sink)
                .frame(width: width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 200)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Closed here, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        ActivityDrawerHostTests.settle(window, host)
        return try (0..<count).map { try #require(sink.frames[$0]) }
    }

    static func box(_ width: CGFloat) -> some View { Color.red.frame(width: width, height: 22) }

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

extension View {
    /// Records where this view was drawn, in its window, as subview `index` of `FilterChipBarLayoutTests.placed`.
    fileprivate func placed(_ index: Int, in sink: FilterChipBarLayoutTests.Sink) -> some View {
        onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            sink.frames[index] = $0
        }
    }
}
