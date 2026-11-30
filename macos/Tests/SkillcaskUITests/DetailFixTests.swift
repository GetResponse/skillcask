import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// The detail header's fixing action (`DetailActions.resolve`, DESIGN.md Interaction): Sync for a skill that is
/// not installed, Repair for a link `doctor --fix` puts right, and where each stands beside the update rules; when
/// its button is enabled, and its words.
@Suite struct DetailFixTests {
    typealias State = AgentReach.State

    /// A reach over two agents, one of them reading the store, with `states` in order (the last one repeats).
    static func reach(_ states: [State]) -> AgentReach {
        let targets = [
            AgentTarget(entry: "claude", directory: ".claude/skills"), AgentTarget(entry: "codex", directory: nil),
        ]
        guard let last = states.last else { return .none }
        return AgentReach(
            links: targets.enumerated()
                .map { index, target in
                    AgentReach.Link(target: target, state: index < states.count ? states[index] : last)
                })
    }

    /// `entry` as `status` would report it in another state.
    static func entry(_ entry: SkillEntry, state: SkillState) -> SkillEntry {
        SkillEntry(
            id: entry.id, name: entry.name, kind: entry.kind, source: entry.source, version: entry.version,
            state: state, health: HealthMapping.health(state: state, update: entry.update, findings: []),
            update: entry.update, findings: [], path: entry.path, description: entry.description)
    }

    static let notInstalledPdf = entry(DesignFixtures.pdf, state: .notInstalled)

    /// A fixture scope with some `status` entries left out or in another state, and its `audit` and `doctor` when
    /// named.
    static func snapshot(
        _ status: String, audit: String? = nil, doctor: String? = nil, without dropped: Set<String> = [],
        states: [String: String] = [:]
    ) -> ScopeSnapshot {
        let data = Data(DesignFixtures.text(status, "json").utf8)
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let rows = object["entries"] as? [[String: Any]]
        else { preconditionFailure("\(status) has no entries") }
        object["entries"] =
            rows.filter { row in
                !dropped.contains((row["skill"] as? String) ?? (row["package"] as? String) ?? "")
            }
            .map { row in
                guard let state = (row["skill"] as? String).flatMap({ states[$0] }) else { return row }
                return row.merging(["state": state, "ok": false]) { _, new in new }
            }
        guard let edited = try? JSONSerialization.data(withJSONObject: object) else {
            preconditionFailure("\(status) cannot be written back")
        }
        return ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, json: String(decoding: edited, as: UTF8.self)),
            audit: audit.map { DesignFixtures.decode(AuditDocument.self, $0) },
            doctor: doctor.map { DesignFixtures.decode(DoctorDocument.self, $0) }, outdated: nil)
    }

    /// The agents fixture without the package row that needs sync: jira-syntax is all Sync would touch.
    static let alone = snapshot("status.agents", doctor: "doctor.agents", without: ["acme/gone"])

    // MARK: - Derivation

    /// What the primary is for every reach: of pdf, which has 1.4.0 inside its range, and of commit-message, which
    /// is up to date. The update keeps the button over a link; a reach alone never offers Sync (`status` decides
    /// "not installed").
    @Test(
        arguments: [
            ([], DetailActions.Primary.update(to: "1.4.0"), DetailActions.Primary.upToDate),
            ([.linked], .update(to: "1.4.0"), .upToDate),
            ([.missing], .update(to: "1.4.0"), .repair),
            ([.wrong], .update(to: "1.4.0"), .repair),
            ([.storeLinkBroken], .update(to: "1.4.0"), .repair),
            ([.linked, .missing], .update(to: "1.4.0"), .repair),
            ([.blocked, .wrong], .update(to: "1.4.0"), .repair),
            ([.blocked], .update(to: "1.4.0"), .upToDate),
            ([.storeBlocked], .update(to: "1.4.0"), .upToDate),
            ([.pending], .update(to: "1.4.0"), .upToDate),
            ([.unknown], .update(to: "1.4.0"), .upToDate),
            ([.notInstalled], .update(to: "1.4.0"), .upToDate),
            ([.notInstalled, .missing], .update(to: "1.4.0"), .repair),
        ] as [([State], DetailActions.Primary, DetailActions.Primary)])
    func theReachDecidesThePrimary(states: [State], update: DetailActions.Primary, current: DetailActions.Primary) {
        let pdf = DetailActions.resolve(DesignFixtures.pdf, offline: false, agents: Self.reach(states))
        #expect(pdf.primary == update)
        #expect(pdf.showsStrip)
        #expect(pdf.showsRemove)
        let upToDate = DetailActions.resolve(DesignFixtures.commitMessage, offline: false, agents: Self.reach(states))
        #expect(upToDate.primary == current)
        #expect(!upToDate.showsStrip && upToDate.showsRemove)
    }

    @Test func statusAloneSaysNotInstalled() {
        #expect(DetailActions.resolve(Self.notInstalledPdf, offline: false).primary == .sync)
        #expect(
            DetailActions.resolve(Self.notInstalledPdf, offline: false, agents: Self.reach([.linked])).primary == .sync)
        #expect(DetailActions.resolve(Self.notInstalledPdf, offline: true).primary == .sync)
        #expect(DetailActions.resolve(Self.notInstalledPdf, offline: false).showsStrip, "the update keeps its strip")
    }

    @Test func offlineHidesTheUpdateNotTheFix() {
        let offline = { DetailActions.resolve(DesignFixtures.pdf, offline: true, agents: Self.reach([$0])) }
        #expect(offline(.notInstalled).primary == .updatesUnknown)
        #expect(DetailActions.resolve(Self.notInstalledPdf, offline: true).primary == .sync)
        #expect(offline(.missing).primary == .repair)
        #expect(offline(.linked).primary == .updatesUnknown)
        #expect(offline(.blocked).primary == .updatesUnknown)
        #expect(!offline(.missing).showsStrip)
    }

    /// A moved tag keeps its plain Review changes… over what "Available to" names, and gives way to Sync only when
    /// `status` calls the skill not installed.
    @Test func aMovedTagKeepsReviewChangesOverALink() {
        let moved = DesignFixtures.managedCaveman
        let resolve = { DetailActions.resolve(moved, offline: false, agents: Self.reach([$0])) }
        #expect(resolve(.linked).primary == .reviewChanges)
        #expect(resolve(.wrong).primary == .reviewChanges)
        #expect(resolve(.notInstalled).primary == .reviewChanges)
        let missing = DetailActions.resolve(Self.entry(moved, state: .notInstalled), offline: false)
        #expect(missing.primary == .sync && !missing.showsStrip)
        // Offline the tag's update is unknown, so the link's Repair shows.
        #expect(DetailActions.resolve(moved, offline: true, agents: Self.reach([.wrong])).primary == .repair)
    }

    @Test func everyManagedKindOffersItsFix() {
        let dependency = DetailActions.resolve(
            Self.entry(DesignFixtures.safeRefactor, state: .notInstalled), offline: false,
            agents: Self.reach([.notInstalled]))
        #expect(dependency.primary == .sync && !dependency.showsRemove)

        // The state line says "Changed on disk"; its wrong link still gets Repair.
        let changed = Self.entry(DesignFixtures.commitMessage, state: .modified)
        #expect(changed.health == .changedOnDisk)
        #expect(DetailActions.resolve(changed, offline: false, agents: Self.reach([.wrong])).primary == .repair)
        #expect(DetailActions.resolve(changed, offline: false, agents: Self.reach([.linked])).primary == .upToDate)

        let project = DetailActions.resolve(
            DesignFixtures.myNotes, offline: false, agents: Self.reach([.storeLinkBroken]))
        #expect(project.primary == .repair)
        #expect(project.showsEditNote && !project.showsRemove && project.showsPath)
        for state in [State.linked, .storeBlocked, .blocked, .pending, .unknown] {
            let actions = DetailActions.resolve(DesignFixtures.myNotes, offline: false, agents: Self.reach([state]))
            #expect(actions.primary == nil, "\(state)")
        }

        let local = DetailActions.resolve(
            DesignFixtures.deployChecklist, offline: false, agents: Self.reach([.missing]))
        #expect(local.primary == .repair && !local.showsEditNote)
    }

    @Test func aNotManagedSkillOffersAdoptWhateverTheReach() {
        for state in [State.notInstalled, .missing, .wrong, .storeLinkBroken, .linked] {
            let actions = DetailActions.resolve(DesignFixtures.caveman, offline: false, agents: Self.reach([state]))
            #expect(actions.primary == .adopt, "\(state)")
        }
        #expect(DetailActions.resolve(DesignFixtures.caveman, offline: false).primary == .adopt)
    }

    // MARK: - What Sync touches

    /// Sync is `install` for the whole scope: it asks when it would restore another skill or rewrite the lock.
    @Test func syncAsksWhenItTouchesMoreThanThisSkill() {
        // api: sql-review and jira-syntax are both not installed (`status`; `audit` lists neither as modified).
        let api = DesignFixtures.api
        let sql = DesignFixtures.entry("sql-review", in: api)
        let restores = DetailActions.syncRestores(of: sql, in: api)
        #expect(restores.map(\.skill) == ["sql-review", "jira-syntax"])
        #expect(restores.map(\.reason) == [.notInstalled, .notInstalled])
        #expect(DetailActions.syncAsks(of: sql, in: api))
        #expect(SecurityCopy.restoreQuestion(restores) == "Install 2 skills from the lock?")
        #expect(
            RestoreConfirmation.message(restores, note: nil)
                == "The command-line tool restores every skill that differs from the lock, not only this one.\n"
                + "Not installed: sql-review, jira-syntax.\n\n" + SecurityCopy.installNote)
        #expect(!RestoreConfirmation.replacesFiles(restores))

        // Alone: nothing else to restore, nothing to resolve.
        let jira = DesignFixtures.agentsJiraSyntax
        #expect(DetailActions.syncRestores(of: jira, in: Self.alone).map(\.skill) == ["jira-syntax"])
        #expect(!DetailActions.syncAsks(of: jira, in: Self.alone))
        #expect(!ActionRunner.syncResolves(Self.alone))

        // The agents fixture has a package row that is not in skills.toml: Sync would rewrite the lock.
        #expect(ActionRunner.syncResolves(DesignFixtures.agents))
        #expect(DetailActions.syncRestores(of: jira, in: DesignFixtures.agents).map(\.skill) == ["jira-syntax"])
        #expect(DetailActions.syncAsks(of: jira, in: DesignFixtures.agents))
        #expect(
            RestoreConfirmation.message(Array(restores.prefix(1)), note: DetailCopy.syncAlsoResolves)
                == "Installs the version skills.lock pins.\n\nSync also resolves skills.toml and updates skills.lock.")
    }

    /// Another skill changed on disk loses its edits to Sync: the question is destructive and names it, from
    /// `status` when `audit` lists no finding for it. A hand-written skill is not restored, whatever `audit` says.
    @Test func syncNamesTheSkillsWhoseEditsItReplaces() {
        let scope = Self.snapshot("status.api", audit: "audit.api", states: ["commit-message": "modified"])
        let local = DesignFixtures.entry("deploy-checklist", in: scope)
        #expect(local.health == .changedOnDisk && !local.isLocked)
        let restores = DetailActions.syncRestores(of: DesignFixtures.entry("sql-review", in: scope), in: scope)
        #expect(restores.map(\.skill) == ["sql-review", "jira-syntax", "commit-message"])
        #expect(restores.map(\.reason) == [.notInstalled, .notInstalled, .changed])
        #expect(RestoreConfirmation.replacesFiles(restores))
        #expect(SecurityCopy.restoreQuestion(restores) == "Reinstall 3 skills from the lock?")
        #expect(
            RestoreConfirmation.message(restores, note: nil)
                == "The command-line tool restores every skill that differs from the lock, not only this one.\n"
                + "Changed on disk: commit-message.\nNot installed: sql-review, jira-syntax.\n\n"
                + SecurityCopy.reinstallNote)
    }

    /// The agents fixture as the store indexes it (`status.agents`, `doctor.agents`).
    @Test func theAgentFixturesOfferTheirFix() {
        let reach = { DesignFixtures.agentReach(of: $0, in: DesignFixtures.agents, scope: Boot.apiScope) }
        let resolve = { DetailActions.resolve($0, offline: false, agents: reach($0)) }
        #expect(resolve(DesignFixtures.agentsJiraSyntax).primary == .sync)
        #expect(resolve(DesignFixtures.agentsReviewNotes).primary == .repair)
        #expect(resolve(DesignFixtures.agentsNotes).primary == .repair)
        #expect(
            resolve(DesignFixtures.agentsReleaseChecklist).primary != .repair, "a blocked link is the user's to free")
        #expect(resolve(DesignFixtures.agentsHandyNotes).primary?.run == nil)

        // `doctor` failed or has not answered: no link is claimed broken, so nothing offers Repair.
        for check in [AgentIndex.LinkCheck.failed, .pending] {
            let index = DesignFixtures.agentIndex(DesignFixtures.agents, check: check)
            let notes = DesignFixtures.agentsReviewNotes
            #expect(DetailActions.resolve(notes, offline: false, agents: index.reach(of: notes)).primary == nil)
            let jira = DesignFixtures.agentsJiraSyntax
            #expect(DetailActions.resolve(jira, offline: false, agents: index.reach(of: jira)).primary == .sync)
        }
    }

    @Test func theListRowKeepsItsUpdate() {
        #expect(SkillRowActions.resolve(Self.notInstalledPdf, offline: false).updatePackage == "anthropics/skills")
        #expect(SkillRowActions.resolve(Self.notInstalledPdf, offline: true).updatePackage == nil)
        #expect(DetailActions.updateSlot(of: Self.notInstalledPdf, offline: false) == .update(to: "1.4.0"))
        #expect(DetailActions.updateSlot(of: DesignFixtures.myNotes, offline: false) == nil)
    }

    // MARK: - The run and its button

    @Test func aFixStartsTheToolbarsRun() {
        #expect(DetailActions.Primary.sync.run == .sync)
        #expect(DetailActions.Primary.repair.run == .repair)
        for primary in [DetailActions.Primary.update(to: "1.4.0"), .reviewChanges, .adopt, .upToDate, .updatesUnknown] {
            #expect(primary.run == nil)
        }
    }

    /// Sync as in the toolbar (`ToolbarRules.canSync`, idle, loaded), Repair as in the Scope menu (idle, loaded).
    @Test func theButtonIsEnabledAsTheToolbarsIs() {
        let agents = DesignFixtures.agents
        #expect(ToolbarRules.canSync(agents) && !ToolbarRules.canSync(DesignFixtures.website))
        #expect(DetailActions.canRun(.sync, snapshot: agents, isBusy: false))
        #expect(!DetailActions.canRun(.sync, snapshot: agents, isBusy: true))
        #expect(!DetailActions.canRun(.sync, snapshot: DesignFixtures.website, isBusy: false))
        #expect(!DetailActions.canRun(.sync, snapshot: nil, isBusy: false))
        #expect(DetailActions.canRun(.repair, snapshot: agents, isBusy: false))
        #expect(DetailActions.canRun(.repair, snapshot: DesignFixtures.website, isBusy: false))
        #expect(!DetailActions.canRun(.repair, snapshot: agents, isBusy: true))
        #expect(!DetailActions.canRun(.repair, snapshot: nil, isBusy: false))
    }

    // MARK: - Copy

    @Test func theButtonUsesTheToolbarsWordsAndSaysItsScope() {
        #expect(DetailCopy.fix(.sync) == "Sync" && DetailCopy.fix(.sync) == ShellCopy.sync)
        #expect(DetailCopy.fix(.repair) == "Repair" && DetailCopy.fix(.repair) == ShellCopy.repair)
        #expect(
            DetailCopy.fixHelp(.sync, resolves: false)
                == "Sync the whole scope, not only this skill: install exactly what skills.lock pins")
        #expect(
            DetailCopy.fixHelp(.sync, resolves: true)
                == "Sync the whole scope, not only this skill: resolve skills.toml, update skills.lock and install")
        #expect(
            DetailCopy.fixHelp(.repair, resolves: false)
                == "Repair the whole scope, not only this skill: fix links, the git index and .gitignore")
        #expect(DetailCopy.fixHelp(.repair, resolves: true) == DetailCopy.fixHelp(.repair, resolves: false))
        for action in [ActionRunner.Action.check, .setUp, .restoreFromLock] {
            #expect(DetailCopy.fix(action) == nil && DetailCopy.fixHelp(action, resolves: false) == nil)
        }
    }
}
