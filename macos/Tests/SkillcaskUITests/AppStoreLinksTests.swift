import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// A link in the app: `AppStore` decides from its real state whether Add Skill opens for it.
@Suite @MainActor struct AppStoreLinksTests {
    static let review = LinkInboxTests.review
    static let pdf = LinkInboxTests.pdf

    let runner = ActionRunner(queue: MutationQueue())

    static func opened(_ package: String, loadsPreview: Bool = false) -> AppStore.Sheet {
        .addSkill(.link(package: package, loadsPreview: loadsPreview))
    }

    @Test func anIdleAppOpensAddSkillWithoutThePreview() {
        let app = Boot.fixtures().app
        app.receive(.package(Self.review), runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review))
        #expect(app.presentedSheet?.scope == Boot.apiScope && app.links.held == nil)
    }

    @Test func anInvalidLinkOpensNothing() {
        let app = Boot.fixtures().app
        app.receive(.invalid, runner: runner)
        #expect(app.presentation == nil && app.links.held == .invalid)
        app.showLink(runner: runner)
        #expect(app.presentation == nil)
    }

    @Test func aRunningCommandKeepsTheLinkUntilItIsClicked() throws {
        let app = Boot.fixtures().app
        let reading = try #require(runner.beginReading(in: Boot.websiteScope))
        app.receive(.package(Self.review), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .busy)
        app.showLink(runner: runner)
        #expect(app.presentation == nil && app.links.held == .waiting(package: Self.review))
        runner.endReading(reading)
        app.settleLink(runner: runner)
        #expect(app.presentation == nil && app.addSkillBlock(runner: runner) == nil)
        app.showLink(runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review, loadsPreview: true))
        #expect(app.links.held == nil)
    }

    @Test func anotherSheetIsNeverReplaced() throws {
        let app = Boot.fixtures(sheet: .updateAll).app
        let shown = try #require(app.presentation)
        app.receive(.package(Self.review), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .presenting)
        #expect(app.presentation == shown && app.links.held == .waiting(package: Self.review))
        app.dismiss(shown)
        app.settleLink(runner: runner)
        #expect(app.presentation == nil, "the link waits for its click once the sheet is closed")
    }

    @Test func theAppUpdateSheetKeepsTheLinkWaiting() {
        let app = Boot.fixtures().app
        app.isAppUpdatePresenting = true
        app.receive(.package(Self.review), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .presenting)
        #expect(app.links.held == .waiting(package: Self.review))
    }

    @Test func anOpenAddSkillSheetKeepsItsContent() throws {
        let app = Boot.fixtures().app
        app.receive(.package(Self.review), runner: runner)
        let shown = try #require(app.presentation)
        app.receive(.package(Self.review), runner: runner)
        #expect(app.presentation == shown && app.links.held == nil, "a double click is one link")
        app.receive(.package(Self.pdf), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .addSkillOpen)
        #expect(app.presentation == shown && app.links.held == .waiting(package: Self.pdf))
        app.dismiss(shown)
        #expect(app.links.shown == nil && app.links.package == Self.pdf)
        app.links.dismiss()
        app.receive(.package(Self.review), runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review), "a closed sheet shows no link")
    }

    @Test func aFolderWithoutSkillsTomlKeepsTheLink() async {
        let app = Boot.fixtures(selecting: Boot.infraScope, selection: nil).app
        await app.refreshSetUp()
        app.receive(.package(Self.review), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .notSetUp)
        app.showLink(runner: runner)
        #expect(app.presentation == nil && app.links.held == .waiting(package: Self.review))
        app.selectedScope = Boot.apiScope
        app.showLink(runner: runner)
        #expect(app.presentedSheet?.scope == Boot.apiScope, "another scope can take it")
    }

    @Test func aMissingFolderAndMySkillsBeforeSetUpSaySo() async {
        let gone =
            Boot.fixtures(
                selecting: Boot.infraScope, selection: nil, folderExists: { $0 != Boot.infraScope.root }
            )
            .app
        await gone.refreshSetUp()
        #expect(gone.addSkillBlock(runner: runner) == .folderMissing)
        let personal = Boot.fixtures(selecting: .personal, selection: nil, personalSetUp: false).app
        #expect(personal.addSkillBlock(runner: runner) == .notSetUp)
    }

    /// A cold start: the link is there before the CLI, the scope and the scope's first read are.
    @Test func aColdStartHoldsTheLinkUntilTheScopeIsRead() async throws {
        let client = await AppStoreTests.versionClient("skillcask 0.9.4 (abc)\n")
        let app = AppStore(settings: AppStoreTests.settings(), locator: AppStoreTests.found) { _ in client }
        app.receive(.package(Self.pdf), runner: runner)
        app.receive(.package(Self.review), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .noScope)
        await app.boot()
        app.settleLink(runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .loading)
        #expect(app.presentation == nil && app.links.package == Self.review && app.links.opensUntil != nil)
        try #require(app.selectedStore).preload(snapshot: DesignFixtures.personal)
        app.settleLink(runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review) && app.presentedSheet?.scope == .personal)
    }

    @Test func onboardingLeavesTheLinkWaiting() async {
        let app = await OnboardingTests.missingApp()
        app.receive(.package(Self.review), runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .onboarding)
        #expect(app.links.held == .waiting(package: Self.review))
        #expect(await app.locate(executable: OnboardingTests.good) == nil)
        app.settleLink(runner: runner)
        #expect(app.presentation == nil && app.links.held == .waiting(package: Self.review))
    }

    /// The first read of the scope failed: there is no list to add to, and trying again is the user's to decide.
    @Test func aScopeThatCouldNotBeReadKeepsTheLink() async throws {
        let app = AppStore(
            settings: AppStoreTests.settings(), client: FakeCLIClient(),
            capabilities: Capabilities(version: Capabilities.minimum))
        app.selectedScope = .personal
        app.receive(.package(Self.review), runner: runner)
        #expect(app.links.package == Self.review && app.links.opensUntil != nil)
        await (try #require(app.selectedStore)).refresh()
        app.settleLink(runner: runner)
        #expect(app.addSkillBlock(runner: runner) == .notLoaded)
        #expect(app.links.held == .waiting(package: Self.review))
    }
    /// The limit counts from the link's arrival, before the window attached the stores, and ends by itself.
    @Test(.timeLimit(.minutes(1))) func aStartThatTakesTooLongLeavesTheLinkWaiting() async {
        let app = AppStore(
            settings: AppStoreTests.settings(), client: FakeCLIClient(),
            capabilities: Capabilities(version: Capabilities.minimum))
        app.receive(
            .package(Self.review), runner: runner,
            arrival: LinkArrival(at: .now - LinkInbox.openingLimit + .milliseconds(200)))
        #expect(app.links.opensUntil != nil && app.linkOffer(runner: runner)?.canShow == false)
        await app.linkDeadline?.value
        #expect(app.links.held == .waiting(package: Self.review))
        app.selectedScope = .personal
        app.selectedStore?.preload(snapshot: DesignFixtures.personal)
        app.settleLink(runner: runner)
        #expect(app.presentation == nil && app.addSkillBlock(runner: runner) == nil)
    }

    @Test func aLinkOpensOverTheScopeSelectedWhenItOpens() {
        let app = AppStore(
            settings: AppStoreTests.settings(), client: FakeCLIClient(),
            capabilities: Capabilities(version: Capabilities.minimum))
        app.selectedScope = .personal
        app.receive(.package(Self.review), runner: runner)
        app.settings.recentProjects = [Boot.apiScope.root]
        app.selectedScope = Boot.apiScope
        app.selectedStore?.preload(snapshot: DesignFixtures.api)
        app.settleLink(runner: runner)
        #expect(app.presentedSheet?.scope == Boot.apiScope)
    }

    @Test func aLinkBehindAFilePanelOpensNothing() {
        let app = Boot.fixtures().app
        app.receive(.package(Self.review), runner: runner, arrival: LinkArrival(isBehindPanel: true))
        #expect(app.presentation == nil && !app.isPresenting, "the panel's choice can still open its sheet")
        app.showLink(runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review, loadsPreview: true))
    }

    /// The app while it reads its scope for the first time, with a link that opens once it has.
    func readingApp(arrival: LinkArrival = LinkArrival()) -> AppStore {
        let app = AppStore(
            settings: AppStoreTests.settings(), client: FakeCLIClient(),
            capabilities: Capabilities(version: Capabilities.minimum))
        app.selectedScope = .personal
        app.receive(.package(Self.review), runner: runner, arrival: arrival)
        #expect(app.addSkillBlock(runner: runner) == .loading && app.links.opensUntil != nil)
        return app
    }

    @Test func aFilePanelOpenedWhileTheScopeIsReadKeepsTheLinkWaiting() {
        let panel = LinkReceiverTests.FakeWindow()
        let app = readingApp()
        app.isBehindPanel = { panel.isModal }
        panel.isModal = true
        app.selectedStore?.preload(snapshot: DesignFixtures.personal)
        app.settleLink(runner: runner)
        #expect(app.presentation == nil && !app.isPresenting, "the panel's choice can still open its sheet")
        #expect(app.links.held == .waiting(package: Self.review, behindPanel: true))
        #expect(
            app.linkOffer(runner: runner)?.text
                == "A file panel was open, so this link had to wait. Show its preview to add it to My Skills.")
        app.showLink(runner: runner)
        #expect(
            app.presentation == nil && app.links.held == .waiting(package: Self.review, behindPanel: true),
            "Show Preview opens nothing under the panel either")
        panel.isModal = false
        app.settleLink(runner: runner)
        #expect(app.presentation == nil && app.links.package == Self.review, "the link waits for its click")
        app.showLink(runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review, loadsPreview: true))
    }

    /// A panel opened after the link arrived and gone before the scope is read stood in nobody's way: the link still
    /// opens by itself.
    @Test func aFilePanelClosedBeforeTheScopeIsReadChangesNothing() {
        let panel = LinkReceiverTests.FakeWindow()
        let app = readingApp()
        app.isBehindPanel = { panel.isModal }
        panel.isModal = true
        app.settleLink(runner: runner)
        #expect(app.presentation == nil && app.links.opensUntil != nil, "still within its time")
        panel.isModal = false
        app.selectedStore?.preload(snapshot: DesignFixtures.personal)
        app.settleLink(runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review) && app.links.held == nil)
    }

    @Test(.timeLimit(.minutes(1))) func theLimitUnderAFilePanelOpensNothing() async {
        let panel = LinkReceiverTests.FakeWindow()
        let app = readingApp(arrival: LinkArrival(at: .now - LinkInbox.openingLimit + .milliseconds(200)))
        app.isBehindPanel = { panel.isModal }
        panel.isModal = true
        await app.linkDeadline?.value
        #expect(app.links.held == .waiting(package: Self.review))
        app.selectedStore?.preload(snapshot: DesignFixtures.personal)
        for isUp in [true, false] {
            panel.isModal = isUp
            app.settleLink(runner: runner)
            #expect(app.presentation == nil && app.links.held == .waiting(package: Self.review))
        }
        app.showLink(runner: runner)
        #expect(app.presentedSheet?.sheet == Self.opened(Self.review, loadsPreview: true))
    }

    /// The Remove alert and Sync's question: neither is replaced.
    @Test(arguments: [true, false]) func anAlertKeepsTheLinkWaiting(isRemove: Bool) throws {
        let question = try #require(SyncQuestion.scopeSync(in: OverwriteConfirmTests.edited))
        let app = Boot.fixtures(sheet: isRemove ? .remove(skills: ["pdf"]) : .sync(question)).app
        let shown = try #require(app.presentation)
        app.receive(.package(Self.review), runner: runner)
        #expect(app.presentation == shown && app.links.held == .waiting(package: Self.review))
        #expect(app.linkOffer(runner: runner)?.text == "Finish what is open in this window to show its preview.")
    }

    @Test func anInvalidLinkSaysNothingInALaterSheet() {
        let app = Boot.fixtures().app
        app.receive(.invalid, runner: runner)
        #expect(app.linkOffer(runner: runner)?.place == .list)
        app.request(.addSkill(query: nil))
        #expect(app.linkOffer(runner: runner) == nil)
        app.receive(.invalid, runner: runner)
        #expect(app.linkOffer(runner: runner)?.place == .sheet)
    }

    @Test func aWaitingLinkIsAnnouncedOnceHoweverManyWindowsAsk() {
        let app = Boot.fixtures(sheet: .updateAll).app
        #expect(app.linkAnnouncement(runner: runner) == nil)
        app.receive(.package(Self.review), runner: runner)
        #expect(
            app.linkAnnouncement(runner: runner)
                == "Link to acme/review-tools. Finish what is open in this window to show its preview.")
        #expect(app.linkAnnouncement(runner: runner) == nil)
        app.receive(.invalid, runner: runner)
        #expect(app.linkAnnouncement(runner: runner)?.hasPrefix("This link isn’t valid.") == true)
    }
}
