import AppKit
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The detail column at `Size.detailMinWidth`, its width in a window of the minimum size (and, before the scene had
/// a default size, of every first launch). The Versions card's grid needed more than that for its four columns: the
/// detail cell got no width, wrapped a character per line and pushed the rows after it hundreds of points down,
/// while the card ran past both edges of the column. The header broke the name inside a word and cut the primary
/// button's title.
@Suite @MainActor struct NarrowDetailLayoutTests {
    /// The card's content width in the minimum column: less the column's and the card's padding.
    static let cardWidth = Size.detailMinWidth - 2 * Size.columnPadding - 2 * Size.cardPaddingH
    /// The same in the 720 pt column of the Versions renders.
    static let wideCardWidth = 720 - 2 * Size.columnPadding - 2 * Size.cardPaddingH

    static func size(_ view: some View, width: CGFloat) -> CGSize {
        _ = NSApplication.shared
        return NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    // MARK: - Versions card

    /// One row as `VersionsTab` builds it, with the Installed row's words.
    static func versionRows(trailing: String = "Linked into Claude Code") -> some View {
        VersionRows(
            labelWidth: VersionsTab.labelWidth, versionWidth: VersionsTab.versionWidth, spacing: Spacing.m,
            rowPadding: OverviewTab.rowPadding
        ) {
            Text("Installed")
                .font(Font.Token.callout)
                .frame(width: VersionsTab.labelWidth, alignment: .leading)
                .versionCell(.label)
            Text("1.1.0")
                .font(Font.Token.mono)
                .frame(width: VersionsTab.versionWidth, alignment: .leading)
                .versionCell(.version)
            VersionsTab.styled("Released 30 Nov 2026 · in skills.lock", monos: ["skills.lock"])
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .versionCell(.detail)
            Text(trailing)
                .font(Font.Token.caption)
                .versionCell(.trailing)
        }
    }

    @Test func theColumnsStayWhileTheDetailHasRoom() {
        let stacked = { (width: CGFloat, trailing: CGFloat) in
            VersionRows.isStacked(
                width: width, labelWidth: VersionsTab.labelWidth, versionWidth: VersionsTab.versionWidth,
                trailing: trailing, spacing: Spacing.m)
        }
        // 120 + 110 + three 12 pt gaps + the trailing cell leave the detail exactly its minimum.
        let fits = 120 + 110 + 36 + 130 + VersionRows.minDetailWidth
        #expect(!stacked(fits, 130))
        #expect(stacked(fits - 1, 130))
        #expect(!stacked(Self.wideCardWidth, 170))
        #expect(stacked(Self.cardWidth, 130))
        // Without any trailing cell the minimum column is still too narrow for three columns.
        #expect(stacked(Self.cardWidth, 0))
    }

    @Test func aWideCardIsOneLinePerRow() {
        let size = Self.size(Self.versionRows(), width: Self.wideCardWidth)
        #expect(size.width == Self.wideCardWidth)
        // One line of text between the row's paddings.
        #expect(size.height <= 18 + 2 * OverviewTab.rowPadding, "the row is \(size.height) pt tall")
    }

    /// In the minimum column the row keeps to the card's width and is a few lines tall: the version, the detail on
    /// two lines and the trailing note. The grid drew this row 465 pt tall.
    @Test func theMinimumColumnStacksTheDetailUnderTheVersion() {
        let size = Self.size(Self.versionRows(), width: Self.cardWidth)
        #expect(size.width == Self.cardWidth)
        #expect(size.height > Self.size(Self.versionRows(), width: Self.wideCardWidth).height)
        #expect(size.height <= 100, "the row is \(size.height) pt tall in a \(Self.cardWidth) pt card")
    }

    /// A probe narrower than the label and version columns measures the row at those columns' width, not a letter
    /// per line (`macos/DESIGN.md`, Layout).
    @Test(arguments: [CGFloat(0), 1, 100]) func aNarrowProbeMeasuresNoTallerThanTheMinimumColumn(width: CGFloat) {
        let narrow = Self.size(Self.versionRows(), width: width)
        #expect(narrow.height <= 140, "the row is \(narrow.height) pt tall measured at \(width) pt")
    }

    /// The whole tab asks for no more width than the minimum column, with every agent of a long list in the
    /// trailing note (the note wraps under the version there).
    @Test(arguments: [["Claude Code"], ["Claude Code", "Cursor", "Codex", "Gemini CLI", "Kiro", "Junie"]])
    func theTabFitsTheMinimumColumn(agents: [String]) {
        let entry = DesignFixtures.jiraCommunication
        let info = DesignFixtures.jiraPackageInfo
        let model = VersionsModel(
            entry: entry, policy: DesignFixtures.api.policy,
            allowedRange: DetailOverviewCopy.allowedRange(why: info.why), released: VersionsModel.released(in: info))
        let tab = VersionsTab(
            content: VersionsContent(
                model: model, versions: info.versions, agents: agents, checkedAt: nil, now: .now),
            package: entry.package ?? entry.id, versions: info.versions)
        _ = NSApplication.shared
        let minimum = NSHostingController(rootView: tab).sizeThatFits(in: .zero)
        #expect(
            minimum.width <= Size.detailMinWidth,
            "the tab needs \(minimum.width) pt, the column has \(Size.detailMinWidth)")
    }

    // MARK: - Placement

    /// Where the views of a layout were placed, by name, in the layout's own coordinates.
    final class Frames {
        var rects: [String: CGRect] = [:]

        func record(_ name: String, _ rect: CGRect) {
            rects[name] = rect
        }
    }

    static let space = "layout"

    /// `view` laid out `width` wide at its fitting height in an offscreen window, drawn once.
    @discardableResult static func host(_ view: some View, width: CGFloat) -> NSHostingView<AnyView> {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: AnyView(view.frame(width: width)))
        host.frame = NSRect(origin: .zero, size: CGSize(width: width, height: max(host.fittingSize.height, 1)))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Closed here, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        defer { window.close() }
        ActivityDrawerHostTests.settle(window, host)
        return host
    }

    /// Every recorded frame lies inside a layout `size` large (half a point of rounding allowed).
    static func expectInside(_ frames: Frames, _ size: CGSize, sourceLocation: SourceLocation = #_sourceLocation) {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
        for (name, rect) in frames.rects.sorted(by: { $0.key < $1.key }) {
            #expect(bounds.contains(rect), "\(name) is at \(rect) in \(size)", sourceLocation: sourceLocation)
        }
    }

    static func recordedVersionRows(
        _ frames: Frames, detail: String = "Released 30 Nov 2026 · in skills.lock"
    ) -> some View {
        VersionRows(
            labelWidth: VersionsTab.labelWidth, versionWidth: VersionsTab.versionWidth, spacing: Spacing.m,
            rowPadding: OverviewTab.rowPadding
        ) {
            Text("Installed")
                .font(Font.Token.callout)
                .frame(width: VersionsTab.labelWidth, alignment: .leading)
                .recording("label", in: frames)
                .versionCell(.label)
            Text("1.1.0")
                .font(Font.Token.mono)
                .frame(width: VersionsTab.versionWidth, alignment: .leading)
                .recording("version", in: frames)
                .versionCell(.version)
            VersionsTab.styled(detail, monos: ["skills.lock"])
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .recording("detail", in: frames)
                .versionCell(.detail)
            Text("Linked into Claude Code")
                .font(Font.Token.caption)
                .recording("trailing", in: frames)
                .versionCell(.trailing)
        }
        .coordinateSpace(.named(space))
    }

    @Test func theVersionCellsArePlacedInsideAWideCardInFourColumns() throws {
        let frames = Frames()
        let view = Self.recordedVersionRows(frames)
        let size = Self.size(view, width: Self.wideCardWidth)
        Self.host(view, width: Self.wideCardWidth)
        #expect(frames.rects.count == 4)
        Self.expectInside(frames, size)
        let (version, detail, trailing) = (
            try #require(frames.rects["version"]), try #require(frames.rects["detail"]),
            try #require(frames.rects["trailing"])
        )
        #expect(version.minX == VersionsTab.labelWidth + Spacing.m)
        #expect(detail.minX == version.maxX + Spacing.m && detail.width >= VersionRows.minDetailWidth)
        #expect(trailing.minX >= detail.maxX + Spacing.m - 0.5)
        // One line: every cell starts above the bottom of the version.
        #expect(detail.minY < version.maxY && trailing.minY < version.maxY)
    }

    @Test func theVersionCellsArePlacedInsideTheMinimumCardStacked() throws {
        let frames = Frames()
        let view = Self.recordedVersionRows(frames)
        let size = Self.size(view, width: Self.cardWidth)
        Self.host(view, width: Self.cardWidth)
        #expect(frames.rects.count == 4)
        Self.expectInside(frames, size)
        let (version, detail, trailing) = (
            try #require(frames.rects["version"]), try #require(frames.rects["detail"]),
            try #require(frames.rects["trailing"])
        )
        #expect(detail.minX == version.minX && trailing.minX == version.minX)
        #expect(detail.minY >= version.maxY && trailing.minY >= detail.maxY)
        #expect(detail.width >= 150, "the detail is \(detail.width) pt wide")
    }

    /// Without a proposed width the card is its four columns, and that is what it reports and places.
    @Test func anUnproposedCardReportsTheColumnsItPlaces() throws {
        let frames = Frames()
        // A detail shorter than `minDetailWidth`, as the Newest overall row's "Same".
        let view = Self.recordedVersionRows(frames, detail: "Same")
        let ideal = NSHostingController(rootView: view.fixedSize()).sizeThatFits(in: .zero)
        Self.host(view.fixedSize(), width: ideal.width)
        Self.expectInside(frames, ideal)
        #expect(try #require(frames.rects["detail"]).minY < (try #require(frames.rects["version"])).maxY)
    }

    // MARK: - Header

    static func header(_ entry: SkillEntry) -> some View {
        DetailHeader(entry: entry, selectedTab: .constant(.overview))
    }

    /// The detail column of a 1000 pt window: less the sidebar's and the list's ideal widths.
    static let detailAt1000 = 1000 - Size.sidebarWidth - Size.listWidth

    /// The frames of the header's push buttons in `host`, left to right. SwiftUI draws a button without an
    /// `NSButton`; each has a focus-ring view of its frame, and the header's bordered buttons are the 24 pt tall
    /// ones (the strip's text button is 16).
    static func buttonFrames(in host: NSView) -> [CGRect] {
        host.subviews
            .filter { String(describing: type(of: $0)).contains("FocusRing") && $0.frame.height == Size.button }
            .map(\.frame)
            .sorted { $0.minX < $1.minX }
    }

    /// Every button of the header is as wide as in a roomy column, and inside the column, in the minimum column
    /// and in a 1000 pt window's (420 pt): there the primary read "Update t…" beside a whole Remove….
    @Test(arguments: [CGFloat(400), 420], ["pdf", "review-pr", "jira-communication", "caveman"])
    func noButtonTitleIsCut(width: CGFloat, id: String) {
        let entry = DesignFixtures.entry(id, in: DesignFixtures.api)
        let roomy = Self.buttonFrames(in: Self.host(Self.header(entry), width: 900))
        let narrow = Self.buttonFrames(in: Self.host(Self.header(entry), width: width))
        #expect(!roomy.isEmpty, "the header's buttons were not found in the view tree")
        #expect(narrow.map(\.width) == roomy.map(\.width), "\(id) at \(width) pt: \(narrow), roomy: \(roomy)")
        for frame in narrow {
            #expect(
                frame.minX >= Size.columnPadding && frame.maxX <= width - Size.columnPadding,
                "a button of \(id) spans \(frame.minX)…\(frame.maxX) in \(width) pt")
        }
    }

    /// The name reads in full in the minimum column: review-pr beside "Update to 2.2.0…" and Remove… read "revi…",
    /// and jira-communication broke after `jira-`. The buttons go under the name there.
    @Test(arguments: ["review-pr", "jira-communication"]) func theNameReadsInFullInTheMinimumColumn(id: String) {
        let host = Self.host(Self.header(DesignFixtures.entry(id, in: DesignFixtures.api)), width: Size.detailMinWidth)
        let words = ActivityDrawerHostTests.texts(in: host)
        #expect(words.contains { $0.contains(id) }, "the header reads: \(words)")
    }

    /// The actions are beside the name while both fit and under it otherwise; a header without actions never
    /// stacks. In the 352 pt of the minimum column, pdf's name fits beside its two buttons, review-pr's does not.
    @Test func theActionsGoUnderTheNameOnlyWhenTheyDoNotFit() {
        #expect(!DetailHeaderRow.isStacked(width: 352, name: 100, actions: 213, spacing: Spacing.l))
        #expect(!DetailHeaderRow.isStacked(width: 352, name: 123, actions: 213, spacing: Spacing.l))
        #expect(DetailHeaderRow.isStacked(width: 352, name: 124, actions: 213, spacing: Spacing.l))
        #expect(!DetailHeaderRow.isStacked(width: 352, name: 500, actions: 0, spacing: Spacing.l))
        let pdf = Self.buttonFrames(in: Self.host(Self.header(DesignFixtures.pdf), width: Size.detailMinWidth))
        let review = Self.buttonFrames(
            in: Self.host(Self.header(DesignFixtures.reviewPr), width: Size.detailMinWidth))
        // Beside the name the buttons end at the column's trailing padding; under it they start at the leading.
        #expect(pdf.last?.maxX == Size.detailMinWidth - Size.columnPadding)
        #expect(review.first?.minX == Size.columnPadding)
    }

    /// `commit-message` (up to date: no strip under the tabs) under another name.
    static func named(_ name: String) -> SkillEntry {
        let entry = DesignFixtures.commitMessage
        return SkillEntry(
            id: entry.id, name: name, kind: entry.kind, source: entry.source, version: entry.version,
            state: entry.state, health: entry.health, update: entry.update, findings: entry.findings,
            path: entry.path, description: entry.description)
    }

    /// A name wider than the whole column stays on one line: the header is as tall as with a name that fits the
    /// column on a row of its own.
    @Test func aNameWiderThanTheColumnIsCutOnOneLine() {
        let fits = Self.size(Self.header(Self.named("a-name-of-thirty-characters-xx")), width: Size.detailMinWidth)
        let cut = Self.size(
            Self.header(Self.named("a-skill-name-that-is-much-longer-than-any-detail-column-is-wide")),
            width: Size.detailMinWidth)
        #expect(cut.height == fits.height, "\(cut.height) pt cut, \(fits.height) pt fitting")
    }

    /// A name wider than the column by itself is cut on its one line, inside the column, with the actions under it.
    @Test func aNameWiderThanTheColumnStaysInside() throws {
        let frames = Frames()
        let view = DetailHeaderRow(spacing: Spacing.l, actionsTop: Spacing.xxl, stackGap: Spacing.s) {
            Text("a-skill-name-that-is-much-longer-than-any-column")
                .font(Font.Token.title)
                .lineLimit(1)
                .recording("name", in: frames)
            Text("Update to 1.4.0…  Remove…")
                .font(Font.Token.body)
                .lineLimit(1)
                .recording("actions", in: frames)
        }
        .coordinateSpace(.named(Self.space))
        let size = Self.size(view, width: 352)
        Self.host(view, width: 352)
        #expect(size.width == 352)
        Self.expectInside(frames, size)
        #expect(try #require(frames.rects["actions"]).minY >= (try #require(frames.rects["name"])).maxY)
    }

    // MARK: - Available to

    nonisolated static let longTarget = "./tools/agents/shared/skills-for-everyone"

    static func agentLines(name: String = "Claude Code", state: String = "link wrong", _ frames: Frames) -> some View {
        AgentLines(spacing: Spacing.m, rowSpacing: Spacing.xs, displayScale: 2) {
            Text(name).font(Font.Token.body).lineLimit(1).recording("name", in: frames)
            Text(".claude/skills").font(Font.Token.mono).lineLimit(1).truncationMode(.middle)
                .recording("path", in: frames)
            Text(state).font(Font.Token.callout).lineLimit(1).recording("state", in: frames)
            Text("Cursor").font(Font.Token.body).lineLimit(1)
            Text(".agents/skills").font(Font.Token.mono).lineLimit(1).truncationMode(.middle)
            Text("installed").font(Font.Token.callout).lineLimit(1)
        }
        .coordinateSpace(.named(space))
    }

    /// The value column of the Overview card in the minimum detail column.
    static let valueColumn = cardWidth - OverviewTab.labelWidth

    @Test func theAgentColumnsStayWhileTheyFit() {
        #expect(!AgentLines.isStacked(width: 300, widths: [80, 100, 96], spacing: 12))
        #expect(AgentLines.isStacked(width: 299, widths: [80, 100, 96], spacing: 12))
    }

    /// Stacked, the name and the state share the first line inside the table's width: whole when they fit, else
    /// the state whole and the name cut, and below the name's floor the state gives way too.
    @Test func theFirstLineNeverExceedsTheWidth() {
        let whole = AgentLines.firstLine(width: 174, name: 78, state: 60, spacing: 12)
        #expect(whole.name == 78 && whole.state == 60)
        let cut = AgentLines.firstLine(width: 174, name: 78, state: 128, spacing: 12)
        #expect(cut.name == 34 && cut.state == 128)
        let path = AgentLines.firstLine(width: 174, name: 320, state: 60, spacing: 12)
        #expect(path.name == 102 && path.state == 60)
        let both = AgentLines.firstLine(width: 100, name: 320, state: 128, spacing: 12)
        #expect(both.name == AgentLines.minNameWidth && both.state == 56)
        for width: CGFloat in [0, 8, 20, 100, 174] {
            let line = AgentLines.firstLine(width: width, name: 320, state: 128, spacing: 12)
            #expect(line.name >= 0 && line.state >= 0 && line.name + line.state <= max(width - 12, 0))
        }
    }

    @Test func theAgentCellsArePlacedInsideAWideTableOnOneLine() throws {
        let frames = Frames()
        let view = Self.agentLines(frames)
        let size = Self.size(view, width: 474)
        Self.host(view, width: 474)
        #expect(frames.rects.count == 3)
        Self.expectInside(frames, size)
        let (name, path, state) = (
            try #require(frames.rects["name"]), try #require(frames.rects["path"]),
            try #require(frames.rects["state"])
        )
        #expect(path.minX >= name.maxX + Spacing.m - 0.5 && state.minX >= path.maxX + Spacing.m - 0.5)
        #expect(path.minY < name.maxY && state.minY < name.maxY)
    }

    /// In the value column of the minimum detail width and narrower, with a state or a name wider than the column
    /// leaves: the table is no wider than it is offered, every cell is inside it, the directory under the name.
    @Test(
        arguments: [CGFloat(174), 120, 60],
        [["Claude Code", "link wrong"], ["Claude Code", "store link broken"], [longTarget, "store link broken"]])
    func theAgentCellsArePlacedInsideANarrowTable(width: CGFloat, words: [String]) throws {
        let frames = Frames()
        let view = Self.agentLines(name: words[0], state: words[1], frames)
        let size = Self.size(view, width: width)
        Self.host(view, width: width)
        #expect(size.width <= width, "the table reports \(size.width) pt in \(width) pt")
        #expect(frames.rects.count == 3)
        Self.expectInside(frames, CGSize(width: width, height: size.height))
        #expect(try #require(frames.rects["path"]).minY >= (try #require(frames.rects["name"])).maxY)
    }

    /// A probe of any width measures the table no wider than the probe; no agents, no size.
    @Test func theTableIsNeverWiderThanProposed() {
        for width: CGFloat in [0, 1, 50, 174, 474, 2000] {
            #expect(Self.size(Self.agentLines(name: Self.longTarget, Frames()), width: width).width <= width)
        }
        let empty = AgentLines(spacing: Spacing.m, rowSpacing: Spacing.xs, displayScale: 2) {}
        #expect(Self.size(empty, width: 174) == .zero)
    }

    static func overview(_ reach: AgentReach) -> some View {
        let entry = DesignFixtures.agentsNotes
        return OverviewTab(
            content: OverviewContent(
                entry: entry, detail: SkillDetail(info: nil), snapshot: DesignFixtures.agents, scope: Boot.apiScope,
                isOffline: false, agents: reach),
            checkedAt: nil)
    }

    static let brokenStore = DesignFixtures.agentIndex(DesignFixtures.agents, isGlobal: false)
        .reach(of: DesignFixtures.agentsNotes)
    static let longPath = AgentReach(links: [
        AgentReach.Link(target: AgentTarget(entry: longTarget, directory: longTarget), state: .storeLinkBroken)
    ])

    /// The Overview tab in the minimum column with the widest state there is, and with a path target for a name:
    /// the tab needs no more than the column (it ran 15 pt past both edges), and every state reads whole, with
    /// the first directory under its agent (a grid cut all three: `Claude…  .cl…ills  link…`).
    @Test func theOverviewTabKeepsTheAgentsInsideTheMinimumColumn() {
        for reach in [Self.brokenStore, Self.longPath] {
            _ = NSApplication.shared
            let minimum = NSHostingController(rootView: Self.overview(reach)).sizeThatFits(in: .zero)
            #expect(minimum.width <= Size.detailMinWidth, "the tab needs \(minimum.width) pt")
        }
        let host = Self.host(Self.overview(Self.brokenStore).frame(height: 500), width: Size.detailMinWidth)
        let words = ActivityDrawerHostTests.texts(in: host)
        let states = words.filter { $0.contains("store link broken") }.count
        #expect(states == Self.brokenStore.links.count, "the tab reads: \(words)")
        // Without the leading dot: text recognition read it as a bullet on a CI runner.
        #expect(words.contains { $0.contains("claude/skills") }, "the tab reads: \(words)")
    }

    // MARK: - Window

    /// A window with no saved frame opens larger than the minimum, and inside a 13-inch display at 1440 × 900 less
    /// the menu bar and a Dock even if the toolbar came on top of it.
    @Test func theDefaultSizeIsRoomierThanTheMinimumAndFitsASmallDisplay() {
        let size = MainWindow.defaultSize
        #expect(size.width > Size.windowMinWidth && size.height > MainWindow.minHeight)
        #expect(size.width <= 1440)
        #expect(size.height + Size.toolbar <= 900 - 25 - 80)
        // The Versions card keeps its columns at the default size.
        let detail = size.width - Size.sidebarWidth - Size.listWidth
        let card = detail - 2 * Size.columnPadding - 2 * Size.cardPaddingH
        #expect(
            !VersionRows.isStacked(
                width: card, labelWidth: VersionsTab.labelWidth, versionWidth: VersionsTab.versionWidth,
                trailing: 200, spacing: Spacing.m))
    }
}

extension View {
    /// Records the view's frame in the coordinate space named `NarrowDetailLayoutTests.space` each time it is laid out.
    @MainActor func recording(_ name: String, in frames: NarrowDetailLayoutTests.Frames) -> some View {
        background(
            GeometryReader { proxy in
                let _ = frames.record(name, proxy.frame(in: .named(NarrowDetailLayoutTests.space)))
                Color.clear
            })
    }
}

/// Text on the system accent of a selected row, and the destructive title on a bordered button.
@Suite @MainActor struct SelectionContrastTests {
    /// WCAG 2 contrast of two `#RRGGBB` colours.
    static func contrast(_ first: String, _ second: String) -> Double {
        func luminance(_ hex: String) -> Double {
            let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
            // One typed step per channel: as a single expression this timed out the type checker on a CI runner.
            func channel(_ shift: UInt32) -> Double {
                let level: Double = Double((value >> shift) & 0xFF) / 255
                if level <= 0.03928 {
                    return level / 12.92
                }
                let base: Double = (level + 0.055) / 1.055
                return pow(base, 2.4)
            }
            let red: Double = 0.2126 * channel(16)
            let green: Double = 0.7152 * channel(8)
            let blue: Double = 0.0722 * channel(0)
            return red + green + blue
        }
        let (one, two) = (luminance(first), luminance(second))
        return (max(one, two) + 0.05) / (min(one, two) + 0.05)
    }

    /// The accent fill is the selection of the list with the keyboard in the key window, nowhere else.
    @Test func onlyAFocusedListInTheKeyWindowIsOnTheAccent() {
        // What the row passes: told by its list, or `backgroundProminence` raised; either only in the key window.
        #expect(ScopeRow.isOnAccent(isEmphasized: true, isKey: true))
        #expect(!ScopeRow.isOnAccent(isEmphasized: true, isKey: false))
        #expect(!ScopeRow.isOnAccent(isEmphasized: false, isKey: true))
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func aSidebarRowOnTheAccentIsWhite(appearance: NSAppearance.Name) throws {
        let hex = { (color: Color) in try DesignTokensTests.hex(of: color, under: appearance) }
        #expect(try hex(ScopeRow.nameColor(onSelection: true)) == "#FFFFFF")
        for isSetUp in [true, false] {
            #expect(try hex(ScopeRow.subtitleColor(isSetUp: isSetUp, onSelection: true)) == "#FFFFFF")
            #expect(try hex(ScopeRow.glyphColor(isSetUp: isSetUp, onSelection: true)) == "#FFFFFF")
        }
    }

    @Test func aSidebarRowOffTheAccentKeepsItsTokens() throws {
        #expect(try DesignTokensTests.hex(of: ScopeRow.nameColor(onSelection: false), under: .aqua) == "#1D1D1F")
        #expect(
            try DesignTokensTests.hex(of: ScopeRow.subtitleColor(isSetUp: true, onSelection: false), under: .aqua)
                == Color.Token.textSecondary.lightHex)
        #expect(
            try DesignTokensTests.hex(of: ScopeRow.subtitleColor(isSetUp: false, onSelection: false), under: .aqua)
                == Color.Token.textTertiary.lightHex)
        #expect(
            try DesignTokensTests.hex(of: ScopeRow.glyphColor(isSetUp: true, onSelection: false), under: .aqua)
                == Color.Token.accent.lightHex)
        #expect(
            try DesignTokensTests.hex(of: ScopeRow.glyphColor(isSetUp: false, onSelection: false), under: .aqua)
                == Color.Token.textTertiary.lightHex)
    }

    /// Remove… on the system's bordered button: the fills measured in the renders (white in light, `#565656` in
    /// dark, where `statusErrorText` is 2.9:1).
    @Test func theRemoveTitleReadsOnTheButtonFill() {
        #expect(Self.contrast(Color.Token.controlErrorText.lightHex, "#FFFFFF") >= 4.5)
        #expect(Self.contrast(Color.Token.controlErrorText.darkHex, "#565656") >= 4.5)
        #expect(Self.contrast(Color.Token.statusErrorText.darkHex, "#565656") < 3)
    }
}
