import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// Sync and Update never replace an edited skill without asking (DESIGN.md Interaction, Q15): plain `install` and
/// `update` both put back every locked skill whose folder differs from skills.lock. The Sync of the whole scope
/// (`AppStore.sync`, which the toolbar, the Scope menu and the Overview call) and the Review Update sheet's Update
/// (`ReviewStore.requestUpdate`, one package or Update All) ask first while a locked skill is changed on disk, name
/// the skills restored, run nothing on Cancel and run once on the yes; a scope without local changes is not asked.
/// The yes carries the question it answers, so it runs whether SwiftUI sets the dialog's binding back before or
/// after the button's action. Everything here is state: no window, no waiting (`OverwriteConfirmHostTests` presses
/// the Review Update sheet's button).
@Suite @MainActor struct OverwriteConfirmTests {
    let client = FakeCLIClient()
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/overwrite-confirm-tests"))
    let capabilities = Capabilities(version: Capabilities.minimum)
    static let sync = Invocation.Command.install(frozen: false)

    /// The api fixture with commit-message changed on disk, beside its two skills that are not installed.
    static let edited = DetailFixTests.edited

    /// What each question says for `edited`, as the user reads it.
    static let syncMessage =
        "Sync installs exactly what skills.lock pins, in the whole scope.\n"
        + "Changed on disk: commit-message.\nNot installed: jira-syntax, sql-review.\n\n"
        + "Sync replaces the edited files with the locked version. Your changes are not kept; copy them first if you "
        + "need them."
    static let updateMessage =
        "Update also restores every skill in the scope that differs from skills.lock, not only what it updates.\n"
        + "Changed on disk: commit-message.\nNot installed: jira-syntax, sql-review.\n\n"
        + "Update replaces the edited files with the version skills.lock pins. Your changes are not kept; copy them "
        + "first if you need them."

    /// A ready app whose sidebar lists `scope`, selected.
    func app() -> AppStore {
        let defaults = UserDefaults(suiteName: "OverwriteConfirmTests-\(UUID().uuidString)") ?? .standard
        let settings = SettingsStore(defaults: defaults)
        settings.remember(project: scope.root)
        let app = AppStore(settings: settings, client: client, capabilities: capabilities)
        app.selectedScope = scope
        return app
    }

    /// The app's store of `scope`, showing `snapshot`.
    func store(of app: AppStore, _ snapshot: ScopeSnapshot) throws -> ScopeStore {
        let store = try #require(app.store(for: scope))
        store.preload(snapshot: snapshot)
        return store
    }

    /// A store of `scope` outside any app, showing `snapshot`: what a Review Update sheet works on.
    func scopeStore(_ snapshot: ScopeSnapshot) -> ScopeStore {
        let store = ScopeStore(scope: scope, client: client, capabilities: capabilities) { _ in
            SkillText.parse("# fake")
        }
        store.preload(snapshot: snapshot)
        return store
    }

    /// The trio the runner's refresh after a mutation asks for.
    func scriptRefresh() async {
        await client.json(.status, in: scope, ScopeStoreTests.status([("pdf", "1.4.0")]))
        await client.json(.audit, in: scope, ScopeStoreTests.emptyAudit)
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
    }

    /// How often `command` ran so far.
    func count(of command: Invocation.Command) async -> Int {
        let commands: [Invocation.Command] = await client.commands
        let matching: [Invocation.Command] = commands.filter { $0 == command }
        return matching.count
    }

    /// The Review Update sheet's model over `store`, for one package or Update All, with its `diff` loaded.
    func review(all: Bool, store: ScopeStore) -> ReviewStore {
        let review = ReviewStore(package: all ? nil : "anthropics/skills", store: store)
        review.preload(all ? DesignFixtures.updateAllDiff : DesignFixtures.pdfDiff)
        return review
    }

    // MARK: - The question

    /// Nothing is changed on disk: neither run asks. Skills that are only missing, a hand-written skill `audit`
    /// calls modified and a package that needs sync are not edits of a locked skill.
    @Test func aScopeWithoutLocalChangesIsNotAsked() {
        let clean: [ScopeSnapshot?] = [DesignFixtures.api, DesignFixtures.website, DesignFixtures.agents, nil]
        for snapshot in clean {
            #expect(SyncQuestion.scopeSync(in: snapshot) == nil)
            #expect(SyncQuestion.update(in: snapshot) == nil)
        }
        let api = DesignFixtures.api
        #expect(api.syncRestores.map(\.skill) == ["jira-syntax", "sql-review"], "missing, not edited")
        #expect(api.syncRestores.map(\.reason) == [.notInstalled, .notInstalled])
        let handWritten = DesignFixtures.deployChecklist
        #expect(handWritten.health == .changedOnDisk && handWritten.syncRestore == nil)
        #expect(ActionRunner.syncResolves(DesignFixtures.agents), "a package that needs sync alone asks nothing")
    }

    /// Both questions list exactly the locked skills the run puts back, by what happens to them, and their yes is
    /// the destructive button.
    @Test func theQuestionNamesTheSkillsTheRunRestores() throws {
        let sync = try #require(SyncQuestion.scopeSync(in: Self.edited))
        #expect(sync.run == .scopeSync && sync.resolved.isEmpty)
        #expect(sync.restores.map(\.skill) == ["jira-syntax", "sql-review", "commit-message"])
        #expect(sync.restores.map(\.reason) == [.notInstalled, .notInstalled, .changed])
        #expect(sync.restores == Self.edited.syncRestores)
        #expect(sync.title == "Sync and replace edited files?" && sync.confirm == "Sync" && sync.isDestructive)
        #expect(sync.message == Self.syncMessage)

        let update = try #require(SyncQuestion.update(in: Self.edited))
        #expect(update.run == .update && update.resolved.isEmpty)
        #expect(update.restores == sync.restores)
        #expect(update.title == "Update and replace edited files?" && update.confirm == "Update")
        #expect(update.isDestructive)
        #expect(update.message == Self.updateMessage)

        // The detail header's question for the same scope keeps its own words.
        let header = try #require(
            DetailActions.syncQuestion(of: DesignFixtures.entry("sql-review", in: Self.edited), in: Self.edited))
        #expect(header.run == .skillSync && header.title == "Sync the whole scope?")
        #expect(header.message == DetailFixTests.editedMessage)
    }

    /// `audit` alone can name the edit (`status` still says ok): the skill is listed as changed on disk.
    @Test func anEditOnlyAuditReportsIsNamed() throws {
        let audit =
            #"{"ok":false,"skills":[{"skill":"pdf","kind":"package","path":".agents/skills/pdf","#
            + #""package":"acme/pdf","version":"1.2.0","findings":[{"rule":"modified","#
            + #""path":".agents/skills/pdf","line":null,"message":"modified after skillcask installed it"}],"#
            + #""commands":[],"network":[],"paths":[],"env":[],"scripts":[]}]}"#
        let status = ScopeStoreTests.status([("pdf", "1.2.0"), ("notes", "1.0.0")])
        let snapshot = ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, json: status),
            audit: DesignFixtures.decode(AuditDocument.self, json: audit), doctor: nil, outdated: nil)
        #expect(snapshot.syncRestores.map(\.skill) == ["pdf"])
        #expect(snapshot.syncRestores.map(\.reason) == [.changed])
        let sync = try #require(SyncQuestion.scopeSync(in: snapshot))
        #expect(sync.message.contains("Changed on disk: pdf.") && !sync.message.contains("Not installed"))
        let update = try #require(SyncQuestion.update(in: snapshot))
        #expect(update.message.contains("Changed on disk: pdf.") && !update.message.contains("Not installed"))

        let unaudited = ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, json: status), audit: nil, doctor: nil, outdated: nil)
        #expect(unaudited.syncRestores.isEmpty && SyncQuestion.scopeSync(in: unaudited) == nil)
    }

    /// When the question is asked in a scope that also holds a package that needs sync, Sync's names it and no
    /// longer promises the pinned version; Update leaves such a package to Sync.
    @Test func aPackageThatNeedsSyncIsNamedOnceTheQuestionIsAsked() throws {
        let snapshot = DetailFixTests.snapshot(
            "status.api", audit: "audit.api", states: ["review-pr": "modified"],
            drifted: ["commit-message": "constraint changed from ^3.0 to ^3.1"])
        let sync = try #require(SyncQuestion.scopeSync(in: snapshot))
        #expect(sync.resolved == ["acme/commit"] && sync.isDestructive)
        #expect(sync.restores.map(\.skill) == ["jira-syntax", "sql-review", "review-pr"])
        #expect(sync.message.hasPrefix(DetailCopy.scopeSyncResolvesFirst))
        #expect(sync.message.contains("Needs sync: acme/commit.\nChanged on disk: review-pr."))
        #expect(!sync.message.contains("exactly what skills.lock pins") && !sync.message.contains("only this skill"))
        let update = try #require(SyncQuestion.update(in: snapshot))
        #expect(update.resolved.isEmpty && !update.message.contains("Needs sync"))
        #expect(update.message.contains("Changed on disk: review-pr."))
    }

    // MARK: - Sync of the whole scope

    /// The toolbar's, the Scope menu's and the Overview's Sync in a scope without local changes: no question, one
    /// `install`.
    @Test(.timeLimit(.minutes(1))) func syncOfACleanScopeStartsAtOnce() async throws {
        await client.lines(Self.sync, in: scope, ["installed sql-review (acme/sql-review 0.9.2)"])
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        let task = try #require(started, "a clean scope was asked about")
        #expect(app.presentation == nil && app.syncQuestion == nil && !app.isPresenting)
        await task.value
        #expect(await count(of: Self.sync) == 1)
        #expect(runner.activity.count == 1 && runner.banner == nil)
    }

    /// With a skill changed on disk Sync asks first: the question is the window's one presentation, pinned to the
    /// scope, and nothing runs. Cancel leaves everything as it was, and a yes after it runs nothing.
    @Test(.timeLimit(.minutes(1))) func syncAsksBeforeItReplacesEditedFilesAndCancelRunsNothing() async throws {
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        let first: Task<Void, Never>? = app.sync(store, runner: runner)
        #expect(first == nil, "Sync started without asking")
        let question = try #require(app.syncQuestion)
        #expect(question == SyncQuestion.scopeSync(in: Self.edited))
        #expect(app.syncRequest?.scope == scope && app.isPresenting)
        #expect(app.presentedSheet == nil && app.removal == nil, "a confirmation, neither a sheet nor Remove's alert")
        #expect(!app.request(.updateAll), "nothing opens over the question")

        // A second Sync while the question is up neither runs nor replaces it.
        let asked = app.presentation
        let again: Task<Void, Never>? = app.sync(store, runner: runner)
        #expect(again == nil && app.presentation == asked)
        #expect(await client.commands.isEmpty)

        app.cancelSync()
        #expect(app.presentation == nil && app.syncQuestion == nil)
        let stray: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(stray == nil, "a yes after Cancel ran")
        #expect(await client.commands.isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning && runner.toast == nil && runner.banner == nil)
        #expect(store.snapshot == Self.edited)
    }

    /// The yes closes the question and runs `install` once, in the scope it was asked for: whether the dialog's
    /// binding was set back before the button's action (`bindingFirst`) or after it, and never for another question.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func theYesRunsSyncOnce(bindingFirst: Bool) async throws {
        await client.lines(Self.sync, in: scope, ["installed commit-message (acme/commit 3.0.2)"])
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        let asked: Task<Void, Never>? = app.sync(store, runner: runner)
        #expect(asked == nil)
        let question = try #require(app.syncQuestion)
        #expect(await client.commands.isEmpty, "nothing runs before the yes")
        // The sidebar moved on meanwhile: the run stays with the scope that was asked about.
        app.selectedScope = .personal
        let other = SyncQuestion(run: .scopeSync, restores: [], resolved: [])
        let wrong: Task<Void, Never>? = app.confirmSync(other, runner: runner)
        #expect(wrong == nil && app.syncQuestion == question, "a yes to another question ran")
        if bindingFirst {
            app.closeSyncQuestion()
            #expect(app.presentation == nil)
        }
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        let task = try #require(yes, "the yes started no run")
        #expect(app.presentation == nil)
        let twice: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(twice == nil, "a second yes ran again")
        app.closeSyncQuestion()
        await task.value
        #expect(await count(of: Self.sync) == 1)
        #expect(runner.activity.count == 1 && runner.activity.first?.scope == scope)
    }

    /// The toolbar's Sync button is `AppStore.sync`: on a scope with an edited skill it raises the question and runs
    /// nothing.
    @Test(.timeLimit(.minutes(1))) func theToolbarsSyncAsks() async throws {
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        ScopeToolbar(app: app, runner: runner, store: store).sync()
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited))
        #expect(await client.commands.isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning)
    }

    /// The banner's Retry of a failed Sync is a Sync: with nothing changed on disk it runs as before; when a skill
    /// was edited since, it asks, Cancel runs nothing, and the yes is that Retry (the old banner goes at once).
    @Test(.timeLimit(.minutes(1))) func theRetryOfAFailedSyncAsksToo() async throws {
        await client.script(
            Self.sync, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        #expect(runner.banner != nil && runner.failedSync === store && runner.failedRestore == nil)
        #expect(await count(of: Self.sync) == 1)

        // Nothing changed on disk: Retry runs as before (and fails again here).
        store.preload(snapshot: DesignFixtures.api)
        await client.script(
            Self.sync, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptRefresh()
        let plain: Task<Void, Never>? = app.retry(runner: runner)
        let retried = try #require(plain, "Retry of a clean scope did not run")
        await retried.value
        #expect(app.presentation == nil && runner.banner != nil)
        #expect(await count(of: Self.sync) == 2)

        store.preload(snapshot: Self.edited)
        let asked: Task<Void, Never>? = app.retry(runner: runner)
        #expect(asked == nil, "Retry replaced edited files without asking")
        let question = try #require(app.syncQuestion)
        #expect(question == SyncQuestion.scopeSync(in: Self.edited))
        app.cancelSync()
        let stray: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(stray == nil && runner.banner != nil)
        #expect(await count(of: Self.sync) == 2)

        await client.lines(Self.sync, in: scope, [])
        await scriptRefresh()
        let again: Task<Void, Never>? = app.retry(runner: runner)
        #expect(again == nil && app.syncQuestion == question)
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        let task = try #require(yes, "the yes started no run")
        #expect(runner.banner == nil, "the failed run's banner stayed up over its Retry")
        await task.value
        #expect(await count(of: Self.sync) == 3)
        #expect(runner.banner == nil && runner.failedSync == nil)
    }

    /// The banner's Retry of a failed "Reinstall from lock" asks the Security tab's question again when a skill it
    /// puts back is changed on disk, and its yes runs `install --frozen`, never a plain Sync.
    @Test(.timeLimit(.minutes(1))) func theRetryOfAFailedReinstallAsksToo() async throws {
        let restore = Invocation.Command.install(frozen: true)
        await client.script(
            restore, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        await runner.restoreFromLock(in: store)
        #expect(runner.banner != nil && runner.failedRestore === store && runner.failedSync == nil)

        store.preload(snapshot: Self.edited)
        let asked: Task<Void, Never>? = app.retry(runner: runner)
        #expect(asked == nil, "Retry replaced edited files without asking")
        let question = try #require(app.syncQuestion)
        #expect(question == SyncQuestion.restore(in: Self.edited) && question.run == .restore)
        #expect(question.title == "Reinstall 3 skills from the lock?" && question.confirm == "Reinstall")
        #expect(
            question.message
                == "Changed on disk: commit-message.\nNot installed: jira-syntax, sql-review.\n\n"
                + SecurityCopy.reinstallNote)
        #expect(question.isDestructive)
        #expect(await count(of: restore) == 1)

        await client.lines(restore, in: scope, [])
        await scriptRefresh()
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        let task = try #require(yes, "the yes started no run")
        await task.value
        #expect(await count(of: restore) == 2)
        #expect(await count(of: Self.sync) == 0, "the yes ran a plain Sync")

        // Nothing changed on disk: no question.
        #expect(SyncQuestion.restore(in: DesignFixtures.api) == nil)
    }

    // MARK: - Update and Update All

    /// Update of one package and Update All in a scope without local changes: no question, one `update`.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func updateOfACleanScopeStartsAtOnce(all: Bool) async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: all, store: store)
        let command = review.updateCommand
        await client.lines(command, in: scope, [])
        await scriptRefresh()
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false
        let started: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) { closed = true }
        let task = try #require(started, "a clean scope was asked about")
        #expect(review.overwriteQuestion == nil)
        await task.value
        #expect(closed && run.phase == .succeeded)
        #expect(await count(of: command) == 1)
    }

    /// With a skill changed on disk, Update (one package or Update All) asks first and names the skills restored.
    /// Cancel runs nothing and leaves the sheet as it was; the yes runs `update` once, for the reviewed packages,
    /// also when the dialog's binding was set back before the button's action (tried for Update All).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func updateAsksBeforeItReplacesEditedFiles(all: Bool) async throws {
        let store = scopeStore(Self.edited)
        let review = review(all: all, store: store)
        let command = review.updateCommand
        #expect(command == .update(packages: all ? ["anthropics/skills", "acme/review-pr"] : ["anthropics/skills"]))
        await client.lines(command, in: scope, [])
        await scriptRefresh()
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false

        let first: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) { closed = true }
        #expect(first == nil, "Update started without asking")
        let question = try #require(review.overwriteQuestion)
        #expect(question == SyncQuestion.update(in: Self.edited))
        #expect(question.restores.map(\.skill) == ["jira-syntax", "sql-review", "commit-message"])
        #expect(question.message == Self.updateMessage)
        #expect(await client.commands.isEmpty, "nothing runs before the yes")

        review.cancelUpdate()
        #expect(review.overwriteQuestion == nil)
        let stray: Task<Void, Never>? = review.confirmUpdate(question, with: run, in: store, runner: runner) {
            closed = true
        }
        #expect(stray == nil, "a yes after Cancel ran")
        #expect(await client.commands.isEmpty)
        #expect(!closed && !run.isRunning && run.failure == nil && runner.activity.isEmpty)
        #expect(review.phase == .loaded && store.snapshot == Self.edited)

        // Asked again, then the yes.
        let second: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) { closed = true }
        #expect(second == nil && review.overwriteQuestion != nil)
        if all {
            review.closeOverwriteQuestion()
            #expect(review.overwriteQuestion == nil)
        }
        let yes: Task<Void, Never>? = review.confirmUpdate(question, with: run, in: store, runner: runner) {
            closed = true
        }
        let task = try #require(yes, "the yes started no run")
        #expect(review.overwriteQuestion == nil)
        let twice: Task<Void, Never>? = review.confirmUpdate(question, with: run, in: store, runner: runner) {}
        #expect(twice == nil, "a second yes ran again")
        await task.value
        #expect(closed && run.phase == .succeeded)
        #expect(await count(of: command) == 1)
        #expect(runner.activity.count == 1)
    }

    /// The question is read from the scope as it is when Update is pressed: an edit made while the sheet was open
    /// is asked about, and one put back meanwhile is not.
    @Test(.timeLimit(.minutes(1))) func updateReadsTheScopeAsItIsNow() async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: false, store: store)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        store.preload(snapshot: Self.edited)
        let asked: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) {}
        #expect(asked == nil)
        let restores: [LockRestore] = review.overwriteQuestion?.restores ?? []
        #expect(restores.map(\.skill).contains("commit-message"))
        review.cancelUpdate()

        store.preload(snapshot: DesignFixtures.api)
        await client.lines(review.updateCommand, in: scope, [])
        await scriptRefresh()
        let started: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) {}
        let task = try #require(started)
        #expect(review.overwriteQuestion == nil)
        await task.value
        #expect(await count(of: review.updateCommand) == 1)
    }
}
