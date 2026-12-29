import AppKit
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The Overview strip with all five counts: whole in the minimum detail column, where the counts wrap, and on one line
/// in a wide one.
@Suite(.serialized) @MainActor struct OverviewStripLayoutTests {
    /// The Overview board's column: the five counts on one line, the checked time under them.
    static let board: CGFloat = 700
    /// The counts, the checked time and Check Now on one line.
    static let wide: CGFloat = 1000

    /// The board's project, or `copies` of it: ten give two or three digits in every count.
    static func snapshot(copies: Int) -> ScopeSnapshot {
        copies == 1 ? DesignFixtures.api : OverviewLayoutCostTests.large(copies: copies)
    }

    @Test(arguments: [1, 10]) func theCountsStayInsideTheMinimumColumn(copies: Int) throws {
        let snapshot = Self.snapshot(copies: copies)
        let sentence = OverviewStrip.ready(snapshot).sentence
        #expect(OverviewStrip.ready(snapshot).segments.count == 5, "\(sentence)")
        let needed: CGFloat = try Self.size(snapshot, CGSize.zero).width
        #expect(needed <= Size.detailMinWidth, "the column needs \(needed) pt: \(sentence)")
        for width in [Size.detailMinWidth, OverviewLayoutCostTests.narrow] {
            let ink = try Self.headerInk(snapshot, width: width)
            #expect(ink.lowerBound >= Size.columnPadding - 1, "drawn from \(ink.lowerBound) pt of \(width)")
            #expect(ink.upperBound <= width - Size.columnPadding + 1, "drawn to \(ink.upperBound) pt of \(width)")
        }
        // The counts take a second line.
        let grown: CGFloat =
            try Self.headerHeight(snapshot, width: Size.detailMinWidth)
            - Self.headerHeight(snapshot, width: Self.board)
        #expect(grown == Self.lineHeight + Spacing.xs, "the header grew \(grown) pt: \(sentence)")
    }

    @Test(arguments: [1, 10]) func aWideColumnKeepsTheCountsOnOneLine(copies: Int) throws {
        let snapshot = Self.snapshot(copies: copies)
        // The strip of two counts is one line at both widths.
        let short: CGFloat = try Self.headerHeight(DesignFixtures.website, width: Self.wide)
        let wide: CGFloat = try Self.headerHeight(snapshot, width: Self.wide)
        #expect(wide == short, "the header is \(wide) pt tall, \(short) with a strip of one line")
        let board: CGFloat = try Self.headerHeight(snapshot, width: Self.board)
        #expect(board == short + Self.lineHeight + Spacing.xs, "the header is \(board) pt tall")
    }

    // MARK: - Measurements

    /// One line of the strip's text.
    static var lineHeight: CGFloat {
        NarrowDetailLayoutTests.size(Text("1 update").font(Font.Token.callout), width: 400).height
    }

    static func overview(_ snapshot: ScopeSnapshot) throws -> some View {
        let stores = Boot.fixtures(selecting: Boot.apiScope, selection: nil, api: snapshot)
        return ScopeOverviewView(store: try #require(stores.app.store(for: Boot.apiScope)))
            .skillcaskEnvironment(
                app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client)
    }

    static func size(_ snapshot: ScopeSnapshot, _ proposal: CGSize) throws -> CGSize {
        _ = NSApplication.shared
        return NSHostingController(rootView: try overview(snapshot)).sizeThatFits(in: proposal)
    }

    /// The header and its hairline: the cards under them scroll, so they need no height.
    static func headerHeight(_ snapshot: ScopeSnapshot, width: CGFloat) throws -> CGFloat {
        try size(snapshot, CGSize(width: width, height: 0)).height
    }

    /// From the first to the last point across that the header draws something on, in a column `width` wide.
    static func headerInk(_ snapshot: ScopeSnapshot, width: CGFloat) throws -> ClosedRange<CGFloat> {
        let height: CGFloat = try headerHeight(snapshot, width: width) - 2 * Size.hairline
        let host = NarrowDetailLayoutTests.host(try overview(snapshot).frame(height: 600), width: width)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale: CGFloat = CGFloat(bitmap.pixelsWide) / width
        let background = try #require(bitmap.colorAt(x: 0, y: 0))
        let rows = 0..<Int(height * scale)
        let inked = (0..<bitmap.pixelsWide)
            .filter { x in rows.contains { y in bitmap.colorAt(x: x, y: y) != background } }
        let first = try #require(inked.first)
        let last = try #require(inked.last)
        return CGFloat(first) / scale...CGFloat(last + 1) / scale
    }
}
