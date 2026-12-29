import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// The designer's enablement rules for Sync and Update All, over the design fixtures and the Overview grid.
@Suite @MainActor struct ToolbarRulesTests {
    @Test func syncIsEnabledOnlyWhenTheLockAndFilesDisagree() {
        // api: jira-syntax and sql-review not installed, deploy-checklist changed on disk.
        #expect(ToolbarRules.canSync(DesignFixtures.api))
        #expect(ToolbarRules.canSync(DesignFixtures.apiOffline))
        // website: three installed rows, all matching the lock.
        #expect(!ToolbarRules.canSync(DesignFixtures.website))
        #expect(!ToolbarRules.canSync(DesignFixtures.personal))
        #expect(!ToolbarRules.canSync(DesignFixtures.emptyAfterSetUp))
        #expect(!ToolbarRules.canSync(nil))
    }

    /// The website fixture with one skill in another `status` state.
    static func website(changelog state: String) -> ScopeSnapshot {
        DetailFixTests.snapshot("status.website", states: ["changelog": state])
    }

    static func block(
        _ snapshot: ScopeSnapshot?, isSetUp: Bool = true, hasFolder: Bool = true, isBusy: Bool = false
    ) -> ToolbarRules.SyncBlock? {
        ToolbarRules.syncBlock(snapshot, isSetUp: isSetUp, hasFolder: hasFolder, isBusy: isBusy)
    }

    @Test func syncSaysWhatKeepsItDisabled() {
        #expect(Self.block(DesignFixtures.api) == nil)
        #expect(Self.block(DesignFixtures.website) == .nothingToSync)
        #expect(Self.block(nil) == .notLoaded)
        #expect(Self.block(DesignFixtures.api, isBusy: true) == .busy)
        #expect(Self.block(DesignFixtures.website, isBusy: true) == .busy)
        #expect(Self.block(nil, isSetUp: false) == .notSetUp)
        #expect(Self.block(nil, isSetUp: false, hasFolder: false, isBusy: true) == .folderMissing)
        // Not known to match the lock, and nothing Sync acts on.
        let duplicate = Self.website(changelog: "skill \"changelog\" is provided by both a/b and c/d")
        #expect(Self.block(duplicate) == .notFixable)
        #expect(Self.block(Self.website(changelog: "a new state")) == .notFixable)
    }

    @Test func eachReasonHasItsOwnTooltip() {
        let expected: [ToolbarRules.SyncBlock: String] = [
            .noScope: "Nothing to sync: no skills are open.",
            .folderMissing: "Nothing to sync: this project’s folder was not found.",
            .notSetUp: "Nothing to sync: there is no skills.toml here yet.",
            .busy: "A command is running.",
            .notLoaded: "The skills have not been checked yet.",
            .notFixable: "Sync cannot fix the skills reported here: see their state in the list.",
            .nothingToSync: "Nothing to sync: every locked skill matches skills.lock.",
        ]
        for block in ToolbarRules.SyncBlock.allCases {
            #expect(ShellCopy.syncHelp(blockedBy: block) == expected[block])
        }
    }

    /// The button's own tooltip, over the scopes of the fixtures: enabled, needs sync, nothing to sync, not set up
    /// (a project, and My Skills before its first Set Up), folder missing, no scope.
    @Test func theToolbarSaysWhatSyncDoesOrWhyItIsDisabled() async {
        func help(_ stores: Boot.Stores, _ scope: Scope) -> String {
            ScopeToolbar(app: stores.app, runner: stores.runner, store: stores.app.store(for: scope)).syncHelp
        }
        let stores = Boot.fixtures()
        await stores.app.refreshSetUp()
        #expect(help(stores, Boot.apiScope) == "Install exactly what skills.lock pins")
        #expect(help(stores, Boot.websiteScope) == "Nothing to sync: every locked skill matches skills.lock.")
        #expect(help(stores, Boot.infraScope) == ShellCopy.syncHelp(blockedBy: .notSetUp))
        let drifted = Boot.fixtures(api: Self.website(changelog: "not in skills.lock"))
        #expect(help(drifted, Boot.apiScope) == ShellCopy.resolveHelp)
        let missing = Boot.fixtures(manifestExists: { _ in false }, folderExists: { _ in false })
        await missing.app.refreshSetUp()
        #expect(help(missing, Boot.apiScope) == ShellCopy.syncHelp(blockedBy: .folderMissing))
        let fresh = Boot.fixtures(personalSetUp: false)
        #expect(help(fresh, .personal) == ShellCopy.syncHelp(blockedBy: .notSetUp))
        let none = ScopeToolbar(app: stores.app, runner: stores.runner, store: nil)
        #expect(none.syncBlock == .noScope)
        #expect(none.syncHelp == ShellCopy.syncHelp(blockedBy: .noScope))
    }

    @Test func theHealthFootnoteSaysWhySyncIsDisabled() {
        #expect(OverviewCopy.healthFootnote(DesignFixtures.api) == OverviewCopy.healthFootnote)
        // Repair has work, Sync has none: the card is open and its Sync is grey.
        #expect(!HealthCard.isCollapsed(DesignFixtures.websiteLinkMissing))
        #expect(
            OverviewCopy.healthFootnote(DesignFixtures.websiteLinkMissing)
                == "Repair fixes links, the git index and .gitignore. It downloads nothing. "
                + "Nothing to sync: every locked skill matches skills.lock.")
    }

    @Test func theHealthFootnoteAgreesWithTheCardAndTheTooltip() {
        // A row needs sync: Sync rewrites the lock first, as its tooltip says.
        #expect(
            OverviewCopy.healthFootnote(Self.website(changelog: "not in skills.lock"))
                == "Repair fixes links, the git index and .gitignore. It downloads nothing. "
                + "Sync resolves skills.toml, updates skills.lock and installs.")
        // An older doctor answer still says "Sync fixes this", while status finds nothing to sync.
        let stale = DetailFixTests.snapshot("status.website", doctor: "doctor.api")
        #expect(!ToolbarRules.canSync(stale))
        #expect(stale.doctor?.problemItems.contains { stale.doctor?.remedy(of: $0) == .sync } == true)
        #expect(OverviewCopy.healthFootnote(stale) == OverviewCopy.healthFootnote)
    }

    @Test func updateAllCountsPackagesWithAnUpdateInsideTheirRange() {
        #expect(ToolbarRules.updateAllCount(DesignFixtures.api) == 2)
        #expect(ToolbarRules.canUpdateAll(DesignFixtures.api))
        #expect(ToolbarRules.updateAllCount(DesignFixtures.website) == 0)
        #expect(!ToolbarRules.canUpdateAll(DesignFixtures.website))
        // Offline, `outdated` has not answered: nothing to update, the button is disabled.
        #expect(ToolbarRules.updateAllCount(DesignFixtures.apiOffline) == 0)
        #expect(!ToolbarRules.canUpdateAll(nil))
    }

    @Test func overviewGridIsTwoColumnsAtTheBoardAndOneAtTheMinimumWindow() {
        // The Overview board: 1280 − 220 − 360 = 700 pt detail column.
        #expect(ScopeOverviewView.columnCount(for: 700) == 2)
        // The 960 pt minimum window with the sidebar and list at their ideal widths.
        #expect(ScopeOverviewView.columnCount(for: 380) == 1)
        #expect(ScopeOverviewView.columnCount(for: ScopeOverviewView.twoColumnMinWidth) == 2)
        #expect(ScopeOverviewView.columnCount(for: ScopeOverviewView.twoColumnMinWidth - 1) == 1)
    }
}
