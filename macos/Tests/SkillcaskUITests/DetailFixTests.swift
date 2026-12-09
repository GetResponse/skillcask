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
        states: [String: String] = [:], drifted: [String: String] = [:]
    ) -> ScopeSnapshot {
        let edited = statusJSON(status, without: dropped, states: states, drifted: drifted)
        return ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, json: edited),
            audit: audit.map { DesignFixtures.decode(AuditDocument.self, $0) },
            doctor: doctor.map { DesignFixtures.decode(DoctorDocument.self, $0) }, outdated: nil)
    }

    /// The `status --json` of a fixture scope with some entries left out or in another state: what `snapshot`
    /// decodes, and what a scripted client answers a refresh with.
    static func statusJSON(
        _ status: String, without dropped: Set<String> = [], states: [String: String] = [:],
        drifted: [String: String] = [:]
    ) -> String {
        let data = Data(DesignFixtures.text(status, "json").utf8)
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let rows = object["entries"] as? [[String: Any]]
        else { preconditionFailure("\(status) has no entries") }
        object["entries"] =
            rows.filter { row in
                !dropped.contains((row["skill"] as? String) ?? (row["package"] as? String) ?? "")
            }
            .map { row in
                // A drifted package is one row without a skill, as `status` prints it.
                if let why = (row["skill"] as? String).flatMap({ drifted[$0] }) {
                    return row.merging(["skill": NSNull(), "state": why, "ok": false]) { _, new in new }
                }
                guard let state = (row["skill"] as? String).flatMap({ states[$0] }) else { return row }
                return row.merging(["state": state, "ok": state == "ok"]) { _, new in new }
            }
        guard let edited = try? JSONSerialization.data(withJSONObject: object) else {
            preconditionFailure("\(status) cannot be written back")
        }
        return String(decoding: edited, as: UTF8.self)
    }

    /// The agents fixture without the package row that needs sync: jira-syntax is all Sync would touch.
    static let alone = snapshot("status.agents", doctor: "doctor.agents", without: ["acme/gone"])

    /// The agents fixture after a refresh that found jira-syntax installed: its header offers no Sync.
    static let installed = snapshot("status.agents", doctor: "doctor.agents", states: ["jira-syntax": "ok"])

    /// The api fixture with a drifted package (one row, no skill, as `status` prints it) beside its two skills that
    /// are not installed: Sync would both rewrite the lock and restore another skill.
    static let both = snapshot(
        "status.api", audit: "audit.api", drifted: ["commit-message": "constraint changed from ^3.0 to ^3.1"])

    /// The api fixture with commit-message changed on disk: Sync would replace its edits.
    static let edited = snapshot("status.api", audit: "audit.api", states: ["commit-message": "modified"])

    /// What the header's Sync asks in each case, as the user reads it.
    static let restoreOnlyMessage =
        "Sync installs exactly what skills.lock pins, in the whole scope, not only this skill.\n"
        + "Not installed: sql-review, jira-syntax."
    static let resolveLead =
        "Sync resolves skills.toml and updates skills.lock, then installs, in the whole scope, not only this skill. "
        + "A package that needs sync can add, remove or change the version of its skills. Edits inside those skills "
        + "may be replaced and are not kept."
    static let editedMessage =
        "Sync installs exactly what skills.lock pins, in the whole scope, not only this skill.\n"
        + "Changed on disk: commit-message.\nNot installed: sql-review, jira-syntax.\n\n"
        + "Sync replaces the edited files with the locked version. Your changes are not kept; copy them first if you "
        + "need them."
    static let resolveOnlyMessage =
        resolveLead + "\n"
        + "Needs sync: acme/gone.\nNot installed: jira-syntax."
    static let bothMessage =
        resolveLead + "\n"
        + "Needs sync: acme/commit.\nNot installed: sql-review, jira-syntax."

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
        #expect(DetailActions.syncResolved(in: api).isEmpty && !ActionRunner.syncResolves(api))

        // Alone: nothing else to restore, nothing to resolve.
        let jira = DesignFixtures.agentsJiraSyntax
        #expect(DetailActions.syncRestores(of: jira, in: Self.alone).map(\.skill) == ["jira-syntax"])
        #expect(!DetailActions.syncAsks(of: jira, in: Self.alone))
        #expect(DetailActions.syncQuestion(of: jira, in: Self.alone) == nil)
        #expect(!ActionRunner.syncResolves(Self.alone))

        // The agents fixture has a package row that is not in skills.toml: Sync would rewrite the lock.
        #expect(ActionRunner.syncResolves(DesignFixtures.agents))
        #expect(DetailActions.syncRestores(of: jira, in: DesignFixtures.agents).map(\.skill) == ["jira-syntax"])
        #expect(DetailActions.syncAsks(of: jira, in: DesignFixtures.agents))
        #expect(DetailActions.syncResolved(in: DesignFixtures.agents) == ["acme/gone"])
    }

    /// The question is Sync's own, not the Security tab's "Install … from the lock?": it names the restored skills
    /// and the packages that need sync, promises the pinned version only when the lock is not rewritten, and is
    /// destructive when a package needs sync (its skills are not listed, so an edit inside one may be replaced).
    @Test func theQuestionNamesWhatSyncTouches() throws {
        // Restore only: another locked skill is not installed, skills.toml and the lock agree.
        let api = DesignFixtures.api
        let restore = try #require(DetailActions.syncQuestion(of: DesignFixtures.entry("sql-review", in: api), in: api))
        #expect(restore.restores.map(\.skill) == ["sql-review", "jira-syntax"] && restore.resolved.isEmpty)
        #expect(restore.title == "Sync the whole scope?" && restore.confirm == "Sync" && !restore.isDestructive)
        #expect(restore.message == Self.restoreOnlyMessage)

        // Re-resolve only: this skill and a row that needs sync.
        let agents = DesignFixtures.agents
        let resolve = try #require(DetailActions.syncQuestion(of: DesignFixtures.agentsJiraSyntax, in: agents))
        #expect(resolve.restores.map(\.skill) == ["jira-syntax"] && resolve.resolved == ["acme/gone"])
        #expect(resolve.title == "Sync the whole scope?" && resolve.confirm == "Sync" && resolve.isDestructive)
        #expect(resolve.message == Self.resolveOnlyMessage)

        // Both.
        let both = try #require(
            DetailActions.syncQuestion(of: DesignFixtures.entry("sql-review", in: Self.both), in: Self.both))
        #expect(both.restores.map(\.skill) == ["sql-review", "jira-syntax"] && both.resolved == ["acme/commit"])
        #expect(both.title == "Sync the whole scope?" && both.confirm == "Sync" && both.isDestructive)
        #expect(both.message == Self.bothMessage)

        // A rewritten lock is never called the pinned version, and the Security tab's words stay its own.
        for question in [restore, resolve, both] {
            #expect(!question.message.contains(SecurityCopy.installNote))
            #expect(!question.title.contains("from the lock"))
            #expect(question.message.contains("exactly what skills.lock pins") == question.resolved.isEmpty)
        }
        #expect(DetailCopy.syncConfirm == DetailCopy.fix(.sync))
    }

    /// `install` takes only a locked skill from the lock: a package row without a skill, a project skill and a
    /// hand-written one are not named as restored, also when the header that offers Sync is their own.
    @Test func onlyALockedSkillIsRestoredFromTheLock() throws {
        let agents = DesignFixtures.agents
        let packageOnly = try #require(
            agents.entries.first { if case .packageOnly = $0.kind { true } else { false } })
        let rows = [packageOnly, DesignFixtures.myNotes, DesignFixtures.deployChecklist]
        for row in rows.map({ Self.entry($0, state: .notInstalled) }) {
            #expect(!row.isLocked && DetailActions.resolve(row, offline: false).primary == .sync, "\(row.name)")
            #expect(DetailActions.syncRestores(of: row, in: nil).isEmpty, "\(row.name)")
            #expect(DetailActions.syncQuestion(of: row, in: Self.alone) != nil, "jira-syntax is restored: \(row.name)")
            #expect(DetailActions.syncRestores(of: row, in: Self.alone).map(\.skill) == ["jira-syntax"], "\(row.name)")
            #expect(DetailActions.syncQuestion(of: row, in: nil) == nil, "\(row.name)")
        }
        // A locked skill is named first, whatever `audit` and its health say.
        let jira = DesignFixtures.agentsJiraSyntax
        #expect(jira.isLocked && DetailActions.syncRestores(of: jira, in: nil).map(\.skill) == ["jira-syntax"])
        let dependency = Self.entry(DesignFixtures.safeRefactor, state: .notInstalled)
        #expect(DetailActions.syncRestores(of: dependency, in: nil).map(\.skill) == [dependency.name])
    }

    /// Another skill changed on disk loses its edits to Sync: the question is destructive and names it, from
    /// `status` when `audit` lists no finding for it. A hand-written skill is not restored, whatever `audit` says.
    @Test func syncNamesTheSkillsWhoseEditsItReplaces() throws {
        let scope = Self.snapshot("status.api", audit: "audit.api", states: ["commit-message": "modified"])
        let local = DesignFixtures.entry("deploy-checklist", in: scope)
        #expect(local.health == .changedOnDisk && !local.isLocked)
        let restores = DetailActions.syncRestores(of: DesignFixtures.entry("sql-review", in: scope), in: scope)
        #expect(restores.map(\.skill) == ["sql-review", "jira-syntax", "commit-message"])
        #expect(restores.map(\.reason) == [.notInstalled, .notInstalled, .changed])
        let question = try #require(
            DetailActions.syncQuestion(of: DesignFixtures.entry("sql-review", in: scope), in: scope))
        #expect(question.isDestructive && question.restores == restores)
        #expect(question.message == Self.editedMessage)
        // The Security tab's own question, for the same skills, is as it was (`install --frozen`).
        #expect(SecurityCopy.restoreQuestion(restores) == "Reinstall 3 skills from the lock?")
        #expect(
            SecurityCopy.restoreMessage(restores)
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
