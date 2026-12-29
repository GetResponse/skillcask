import AppKit
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The skills list in an offscreen window: a row selected from outside the list is scrolled into view, whole.
@Suite(.serialized) @MainActor struct SkillListScrollTests {
    static let size = CGSize(width: Size.listWidth, height: 600)
    /// Forty rows without a source sort before the adoptable one.
    static let long: [(String, String?)] = (10..<50).map { ("a\($0)", nil) } + [("z", "github:o/r/z")]

    @Test(.timeLimit(.minutes(1))) func reviewScrollsToTheRowItSelects() async throws {
        let stores = Boot.fixtures(selecting: .personal, selection: nil)
        let store = try #require(stores.app.store(for: .personal))
        store.preload(snapshot: try FlowTests.untracked(Self.long, findings: []))
        let (window, host) = Self.open(Self.list(store, stores))
        defer { window.close() }
        let table = try #require(Self.table(in: host))
        #expect(table.visibleRect.minY < Size.row, "the list starts at its top")
        #expect(table.rect(ofRow: 0).height == SkillRow.height, "the height `scrollTo` is told")

        ScopeOverviewView.reviewNotManaged(in: store)
        #expect(store.selection == "z")
        try await Self.settle(window, host) { Self.showsLastRow(table) }
        #expect(Self.showsLastRow(table))

        // A click selects a row in view: the list stays where it is.
        let offset = table.visibleRect.minY
        store.selection = "a45"
        try await Self.settle(window, host, turns: 5) { false }
        #expect(table.visibleRect.minY == offset)
    }

    /// Another scope with the same skill selected: the list scrolls to it there too.
    @Test(.timeLimit(.minutes(1))) func aScopeWithTheSameSelectionScrollsToo() async throws {
        let stores = Boot.fixtures(selecting: .personal, selection: nil)
        let short = try #require(stores.app.store(for: .personal))
        short.preload(snapshot: try FlowTests.untracked([("z", "github:o/r/z")], findings: []))
        short.selection = "z"
        let other = try #require(stores.app.store(for: Boot.apiScope))
        other.preload(snapshot: try FlowTests.untracked(Self.long, findings: []))
        other.selection = "z"
        let (window, host) = Self.open(Self.list(short, stores))
        defer { window.close() }
        try await Self.settle(window, host, turns: 5) { false }

        host.rootView = Self.list(other, stores)
        try await Self.settle(window, host) {
            Self.table(in: host).map { $0.numberOfRows == 41 && Self.showsLastRow($0) } ?? false
        }
        let table = try #require(Self.table(in: host))
        #expect(table.numberOfRows == 41 && Self.showsLastRow(table))
    }

    /// Add Skill selects the new skill before the refresh that brings its row: the list scrolls once the row is
    /// there. Later refreshes, with the row or without it, leave the list where the user scrolled it.
    @Test(.timeLimit(.minutes(1))) func aRowThatArrivesAfterItsSelectionIsScrolledTo() async throws {
        let stores = Boot.fixtures(selecting: .personal, selection: nil)
        let store = try #require(stores.app.store(for: .personal))
        let before = try FlowTests.untracked(Array(Self.long.dropLast()), findings: [])
        let after = try FlowTests.untracked(Self.long, findings: [])
        store.preload(snapshot: before)
        let (window, host) = Self.open(Self.list(store, stores))
        defer { window.close() }
        let table = try #require(Self.table(in: host))

        store.selection = "z"
        try await Self.settle(window, host, turns: 5) { false }
        #expect(store.selection == "z" && table.numberOfRows == 40)
        #expect(table.visibleRect.minY < Size.row, "no row to scroll to yet")

        store.preload(snapshot: after, selection: "z")
        try await Self.settle(window, host) { table.numberOfRows == 41 && Self.showsLastRow(table) }
        #expect(table.numberOfRows == 41 && Self.showsLastRow(table))

        table.scrollRowToVisible(0)
        try await Self.settle(window, host, turns: 2) { false }
        let top: CGFloat = table.visibleRect.minY
        #expect(top < Size.row, "scrolled back to the top")
        // The row stays, then goes away with its selection kept.
        for (snapshot, count) in [(try FlowTests.untracked(Self.long, findings: ["a10"]), 41), (before, 40)] {
            store.preload(snapshot: snapshot, selection: "z")
            try await Self.settle(window, host, turns: 5) { false }
            #expect(table.numberOfRows == count)
            #expect(table.visibleRect.minY == top, "a refresh to \(count) rows moved the list")
        }
    }

    // MARK: - Host

    private static func list(_ store: ScopeStore, _ stores: Boot.Stores) -> AnyView {
        AnyView(
            SkillListView(store: store)
                .skillcaskEnvironment(
                    app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client
                )
                .frame(width: size.width, height: size.height))
    }

    private static func open(_ view: AnyView) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        // Closed by the test, released by ARC: AppKit's release on close would free it a second time.
        window.isReleasedWhenClosed = false
        ActivityDrawerHostTests.settle(window, host)
        return (window, host)
    }

    /// The list scrolls in a task: lets it run until `done`, at most `turns` times (each takes 0.1 s or more).
    private static func settle(
        _ window: NSWindow, _ host: NSView, turns: Int = 50, until done: () -> Bool
    ) async throws {
        for _ in 0..<turns where !done() {
            try await Task.sleep(for: .milliseconds(50))
            ActivityDrawerHostTests.settle(window, host)
        }
    }

    /// The last row is in view from its top to its bottom, within a point.
    private static func showsLastRow(_ table: NSTableView) -> Bool {
        let row = table.rect(ofRow: table.numberOfRows - 1)
        let visible = table.visibleRect
        return row.minY >= visible.minY - 1 && row.maxY <= visible.maxY + 1
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { table(in: $0) }.first
    }
}
