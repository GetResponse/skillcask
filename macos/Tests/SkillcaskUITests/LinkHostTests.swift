import AppKit
import SkillcaskCore
import SkillcaskDomain
import SwiftUI
import Testing

@testable import SkillcaskUI

/// The main window's part in a link: it attaches the stores to the receiver, and opens the link once the scope is
/// read. Nothing here calls `settleLink` for it, so a link is lost when that wiring is.
@Suite(.serialized) @MainActor struct LinkHostTests {
    static let package = "acme/review-tools"

    /// The app after a link launched it: ready, with a selected scope whose first read does not end.
    static func startingStores() async -> Boot.Stores {
        let client = FakeCLIClient()
        await client.script(.status, in: .personal, .never)
        let app = AppStore(
            settings: AppStoreTests.settings(), client: client,
            capabilities: Capabilities(version: Capabilities.minimum))
        app.selectedScope = .personal
        return Boot.Stores(
            app: app, runner: ActionRunner(queue: app.queue), settings: app.settings, client: client)
    }

    static func receiver() -> LinkReceiver {
        LinkReceiver(
            scheme: "skillcask", interval: .zero,
            system: LinkReceiver.System(
                bringForward: { true }, isHidden: { false }, unhide: {}, isModal: { false }))
    }

    static func withWindow(
        _ stores: Boot.Stores, links: LinkReceiver? = nil, _ body: (NSWindow) throws -> Void
    ) throws {
        try SidebarCardLayoutTests.withMainWindow(
            updates: SidebarCardLayoutTests.updates(.init(consent: .declined)), stores: stores, links: links, body)
    }

    @Test(.timeLimit(.minutes(1))) func aLinkFromBeforeTheWindowOpensOnceTheScopeIsRead() async throws {
        let stores = await Self.startingStores()
        let app = stores.app
        let links = Self.receiver()
        links.receive([try #require(URL(string: "skillcask://add?package=\(Self.package)"))])
        #expect(app.links.held == nil, "no window took it yet")
        try Self.withWindow(stores, links: links) { window in
            #expect(app.links.package == Self.package, "the window attached the stores")
            #expect(app.presentation == nil && app.links.opensUntil != nil)
            app.selectedStore?.preload(snapshot: DesignFixtures.personal)
            try SidebarCardLayoutTests.settle(window)
            #expect(app.presentedSheet?.sheet == .addSkill(.link(package: Self.package, loadsPreview: false)))
            // The real sheet: AppKit may give a new window's keyboard to its first field by itself.
            let sheet = try #require(window.attachedSheet)
            #expect(sheet.firstResponder is KeyboardRest.RestView, "keys meant for another app would edit the name")
            sheet.sendEvent(try LinkSheetHostTests.key("\t", code: 48, [], in: sheet))
            #expect(sheet.firstResponder is NSTextView, "Tab reaches the field")
            app.dismiss(try #require(app.presentation))
            try SidebarCardLayoutTests.settle(window)
        }
    }

    /// Every window was closed when the link came, and the scope was read before the new one was up: no change is left
    /// for the window to see.
    @Test(.timeLimit(.minutes(1))) func aNewWindowOpensALinkNothingStandsInTheWayOf() async throws {
        let stores = await Self.startingStores()
        let app = stores.app
        app.receive(.package(Self.package), runner: stores.runner)
        #expect(app.links.opensUntil != nil)
        app.selectedStore?.preload(snapshot: DesignFixtures.personal)
        try Self.withWindow(stores) { window in
            #expect(app.presentedSheet?.sheet == .addSkill(.link(package: Self.package, loadsPreview: false)))
            app.dismiss(try #require(app.presentation))
            try SidebarCardLayoutTests.settle(window)
        }
    }

    /// Every window was closed when the link came: the new one finds it already in the stores.
    @Test(.timeLimit(.minutes(1))) func aNewWindowAnnouncesALinkThatAlreadyWaits() throws {
        let stores = Boot.fixtures()
        stores.app.receive(.invalid, runner: stores.runner)
        try Self.withWindow(stores) { _ in
            #expect(stores.app.links.held == .invalid)
            #expect(stores.app.linkAnnouncement(runner: stores.runner) == nil, "the window said it")
        }
    }

    /// Whatever covers the list and its strip says itself that a link waits: a sheet, the onboarding.
    @Test(
        .timeLimit(.minutes(1)),
        arguments: [
            AppStore.Sheet.update(package: "acme/pdf-tools", target: nil, reviewOnly: false), .updateAll,
            .adopt(skills: ["deploy-checklist"]), .findProjects(root: Boot.apiScope.root),
        ])
    func aSheetOverTheListNamesTheWaitingLink(sheet: AppStore.Sheet) async throws {
        let stores = Boot.fixtures(sheet: sheet)
        let store = try #require(stores.app.selectedStore)
        func words() -> [String] {
            MissingFolderHostTests.words(
                SheetHost(sheet: sheet, store: store, onClose: {})
                    .skillcaskEnvironment(
                        app: stores.app, runner: stores.runner, settings: stores.settings, client: stores.client),
                size: CGSize(width: 1000, height: 760))
        }
        #expect(!MissingFolderHostTests.has(words(), "is waiting"))
        stores.app.receive(.package(Self.package), runner: stores.runner)
        let drawn = words()
        #expect(MissingFolderHostTests.has(drawn, "is waiting"), "\(drawn)")
    }

    @Test(.timeLimit(.minutes(1))) func theUpdateSheetNamesTheWaitingLink() throws {
        let stores = Boot.fixtures()
        let updates = SidebarCardLayoutTests.updates(.init(consent: .declined))
        updates.presentSheet(for: Version(9, 0, 0))
        try SidebarCardLayoutTests.withMainWindow(updates: updates, stores: stores) { window in
            stores.app.receive(.package(Self.package), runner: stores.runner)
            try SidebarCardLayoutTests.settle(window)
            let sheet = try #require(window.attachedSheet?.contentView)
            let words = ActivityDrawerHostTests.texts(in: sheet)
            #expect(MissingFolderHostTests.has(words, "is waiting"), "\(words)")
            updates.dismissSheet()
            try SidebarCardLayoutTests.settle(window)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theOnboardingNamesTheWaitingLink() async throws {
        let app = await OnboardingTests.missingApp()
        let runner = ActionRunner(queue: app.queue)
        app.receive(.package(Self.package), runner: runner)
        let stores = Boot.Stores(app: app, runner: runner, settings: app.settings, client: FakeCLIClient())
        try Self.withWindow(stores) { window in
            let sheet = try #require(window.attachedSheet?.contentView)
            let words = ActivityDrawerHostTests.texts(in: sheet)
            #expect(MissingFolderHostTests.has(words, "is waiting until"), "\(words)")
        }
    }
}
