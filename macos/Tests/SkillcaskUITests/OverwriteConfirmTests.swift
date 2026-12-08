import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// Sync and Update ask before they replace an edited skill (DESIGN.md Interaction, Q15): plain `install` and
/// `update` both put back every locked skill whose folder differs from skills.lock. The Sync of the whole scope
/// (`AppStore.sync`, which the toolbar, the Scope menu and the Overview call) and the Review Update sheet's Update
/// (`ReviewStore.requestUpdate`, one package or Update All) ask first while a locked skill is changed on disk, name
/// the skills restored, run nothing on Cancel and run once on the yes; a scope without local changes is not asked.
/// The yes carries the question it answers, so it runs whether SwiftUI sets the dialog's binding back before or
/// after the button's action.
///
/// The snapshot on screen may be older than an edit, so each of them reads the scope again before it decides
/// (`ScopeStore.refreshBeforeReplacing()`): the stores here show one snapshot and the scripted client answers that
/// read with another. A read that fails runs nothing and says so, and a second click during the read starts
/// nothing. Everything here is state: no window, no waiting (`OverwriteConfirmHostTests` presses the Review Update
/// sheet's button).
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

    /// The trio as the CLI answers it for the api fixture, with commit-message changed on disk when `edited`: what
    /// the read in front of a Sync, a Retry or an Update gets. `gate` holds its `status`.
    func scriptScope(edited: Bool, gate: Gate? = nil) async {
        let states: [String: String] = edited ? ["commit-message": "modified"] : [:]
        await client.json(.status, in: scope, DetailFixTests.statusJSON("status.api", states: states), gate: gate)
        await client.json(.audit, in: scope, DesignFixtures.text("audit.api", "json"))
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
    }

    /// The commands run so far that are not a refresh's reads.
    func mutations() async -> [Invocation.Command] {
        let commands: [Invocation.Command] = await client.commands
        let reads: [Invocation.Command] = [.status, .audit, .doctor(fix: false)]
        return commands.filter { !reads.contains($0) }
    }

    /// A failed Sync of the clean api scope: the banner with its Retry is up, and `install` ran once.
    func failedSync(in app: AppStore, runner: ActionRunner) async throws -> ScopeStore {
        await client.script(
            Self.sync, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptScope(edited: false)
        await scriptRefresh()
        let store = try store(of: app, DesignFixtures.api)
        await app.sync(store, runner: runner)?.value
        #expect(runner.banner != nil && runner.failedSync === store && runner.failedRestore == nil)
        #expect(await count(of: Self.sync) == 1)
        return store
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
    /// `install`, after one read of the scope.
    @Test(.timeLimit(.minutes(1))) func syncOfACleanScopeStartsAtOnce() async throws {
        await client.lines(Self.sync, in: scope, ["installed sql-review (acme/sql-review 0.9.2)"])
        await scriptScope(edited: false)
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        let task = try #require(started)
        await task.value
        #expect(app.presentation == nil && app.syncQuestion == nil && !app.isPresenting, "a clean scope was asked")
        #expect(await count(of: Self.sync) == 1)
        #expect(await count(of: .status) == 2, "one read in front of Sync, one after it")
        #expect(runner.activity.count == 1 && runner.banner == nil)
    }

    /// The snapshot on screen is older than the edit (it shows a clean scope), and Sync still asks: the scope is
    /// read again first. The question is the window's one presentation, pinned to the scope, and nothing runs.
    /// Cancel leaves everything as it was, and a yes after it runs nothing.
    @Test(.timeLimit(.minutes(1))) func syncAsksBeforeItReplacesEditedFilesAndCancelRunsNothing() async throws {
        await scriptScope(edited: true)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        #expect(SyncQuestion.scopeSync(in: store.snapshot) == nil, "the snapshot on screen knows no edit")
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion, "Sync did not ask about an edit made since the last snapshot")
        #expect(question == SyncQuestion.scopeSync(in: Self.edited) && question.scope == nil)
        #expect(question.message == Self.syncMessage)
        #expect(app.syncRequest?.scope == scope && app.isPresenting)
        #expect(app.presentedSheet == nil && app.removal == nil, "a confirmation, neither a sheet nor Remove's alert")
        #expect(!app.request(.updateAll), "nothing opens over the question")
        #expect(await mutations().isEmpty, "Sync started without asking")

        // A second Sync while the question is up (nothing in the window can start one) neither runs nor replaces
        // it, and says that it could not ask.
        await scriptScope(edited: true)
        let asked = app.presentation
        await app.sync(store, runner: runner)?.value
        #expect(app.presentation == asked)
        #expect(await mutations().isEmpty)
        #expect(runner.toast?.text == SheetCopy.couldNotAsk)
        runner.toast = nil

        app.cancelSync()
        #expect(app.presentation == nil && app.syncQuestion == nil)
        let stray: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(stray == nil, "a yes after Cancel ran")
        #expect(await mutations().isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning && runner.toast == nil && runner.banner == nil)
        #expect(SyncQuestion.scopeSync(in: store.snapshot) == question, "the store shows what was read")
    }

    /// The yes closes the question and runs `install` once, in the scope it was asked for: whether the dialog's
    /// binding was set back before the button's action (`bindingFirst`) or after it, and never for another question.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func theYesRunsSyncOnce(bindingFirst: Bool) async throws {
        await client.lines(Self.sync, in: scope, ["installed commit-message (acme/commit 3.0.2)"])
        await scriptScope(edited: true)
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        #expect(await mutations().isEmpty, "nothing runs before the yes")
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
        await scriptScope(edited: true)
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        await ScopeToolbar(app: app, runner: runner, store: store).sync()?.value
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited))
        #expect(await mutations().isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning)
    }

    /// Esc, or any dismissal that is neither button: SwiftUI only sets the dialog's binding back
    /// (`closeSyncQuestion`). The question goes, nothing runs, the window takes requests again, and the next Sync
    /// asks anew.
    @Test(.timeLimit(.minutes(1))) func dismissingTheQuestionRunsNothing() async throws {
        await scriptScope(edited: true)
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        app.closeSyncQuestion()
        #expect(app.presentation == nil && app.syncQuestion == nil && !app.isPresenting)
        #expect(await mutations().isEmpty)
        #expect(runner.activity.isEmpty && !runner.isRunning && runner.banner == nil)

        await scriptScope(edited: true)
        await app.sync(store, runner: runner)?.value
        #expect(app.syncQuestion == question, "the next Sync did not ask again")
        #expect(await mutations().isEmpty)
        app.cancelSync()
    }

    /// The sidebar moves to another scope while the question is open: the question stays up, pinned to the scope it
    /// was asked for, which cannot leave the sidebar meanwhile; Cancel runs nothing.
    @Test(.timeLimit(.minutes(1))) func aScopeChangeLeavesTheQuestionWithItsScope() async throws {
        await scriptScope(edited: true)
        let app = app()
        let store = try store(of: app, Self.edited)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        app.selectedScope = .personal
        app.dropOrphanedPresentation()
        #expect(app.syncQuestion == question && app.syncRequest?.scope == scope)
        #expect(!app.request(.addSkill(query: nil)), "a sheet of the other scope opened over the question")
        #expect(!app.removeFromSidebar(scope), "the scope the question is pinned to left the sidebar")
        app.cancelSync()
        #expect(app.presentation == nil)
        #expect(await mutations().isEmpty)
    }

    // MARK: - The read in front of the run

    /// The scope cannot be read (`status` fails, or `audit`, which alone names some edits): nothing runs, nothing
    /// is asked, and the banner says why. Not even a snapshot that shows no edit lets Sync run blind.
    @Test(.timeLimit(.minutes(1)), arguments: ["status", "audit"])
    func syncRunsNothingWhenTheScopeCannotBeRead(failing: String) async throws {
        if failing == "audit" {
            await client.json(.status, in: scope, DetailFixTests.statusJSON("status.api"))
            await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
        }
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        #expect(await mutations().isEmpty, "Sync ran without knowing whether a skill was edited")
        #expect(app.presentation == nil)
        #expect(runner.banner?.title == ActionCopy.couldNotSync)
        #expect(runner.banner?.reason == SheetCopy.localChangesNotChecked)
        #expect(runner.activity.isEmpty && !runner.isRunning)

        // The next click reads again, and runs.
        await client.lines(Self.sync, in: scope, [])
        await scriptScope(edited: false)
        await scriptRefresh()
        await app.sync(store, runner: runner)?.value
        #expect(await count(of: Self.sync) == 1)
    }

    /// A second click while the scope is read starts nothing: both clicks are the one read, and `install` runs
    /// once. The list shows the read as a refresh meanwhile.
    @Test(.timeLimit(.minutes(1))) func aSecondSyncDuringTheReadRunsOnce() async throws {
        let held = Gate()
        await scriptScope(edited: false, gate: held)
        await client.lines(Self.sync, in: scope, [])
        await scriptRefresh()
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let first: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        #expect(store.isRefreshing && runner.isRunning && runner.current == nil, "the read is busy, and no run")
        let second: Task<Void, Never>? = app.sync(store, runner: runner)
        let retried: Task<Void, Never>? = app.retry(runner: runner)
        #expect(first != nil && second == first, "the second click started a read of its own")
        #expect(retried == nil, "nothing has failed: Retry has nothing to run")
        await held.open()
        await first?.value
        #expect(await count(of: Self.sync) == 1)
        #expect(await count(of: .status) == 2, "one read in front of Sync, one after it")
        #expect(runner.activity.count == 1)
    }

    /// The scope cannot leave the sidebar while it is read; should its store go all the same (the stores are
    /// rebuilt), the Sync that was clicked for it does not run behind it.
    @Test(.timeLimit(.minutes(1))) func aScopeThatLostItsStoreDuringTheReadIsNotSynced() async throws {
        let held = Gate()
        await scriptScope(edited: false, gate: held)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        #expect(!app.removeFromSidebar(scope), "the scope left the sidebar while it was read")
        app.stores.removeValue(forKey: scope)
        await held.open()
        await started?.value
        #expect(await mutations().isEmpty)
        #expect(app.presentation == nil && runner.activity.isEmpty)
        #expect(runner.banner == nil && runner.toast == nil && !runner.isRunning && !app.isDeciding)
    }

    /// The detail header's Sync asks nothing before the read and once after it, with its own question built from
    /// what the read found: an edit made since the snapshot on screen is named in it, the yes runs Sync, and no
    /// second question follows. A row the read finds installed goes by the whole scope's rule.
    @Test(.timeLimit(.minutes(1))) func theHeadersSyncAsksOnceAfterTheRead() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try store(of: app, DesignFixtures.api)
        let skill = DesignFixtures.entry("sql-review", in: DesignFixtures.api).id

        await scriptScope(edited: true)
        await app.sync(store, runner: runner, of: skill)?.value
        let question = try #require(app.syncQuestion, "the header's Sync ran without its question")
        #expect(question.run == .skillSync && question.title == "Sync the whole scope?")
        #expect(question.message == DetailFixTests.editedMessage, "the edit the read found is not in the question")
        #expect(question.isDestructive)
        #expect(await mutations().isEmpty, "Sync ran before the yes")

        await client.lines(Self.sync, in: scope, [])
        await scriptRefresh()
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        let task = try #require(yes, "the yes started no run")
        await task.value
        #expect(app.presentation == nil, "a second question followed the first")
        #expect(await count(of: Self.sync) == 1)

        // The read finds the header's skill installed and nothing edited: nothing to ask.
        store.preload(snapshot: DesignFixtures.api)
        await client.lines(Self.sync, in: scope, [])
        await scriptScope(edited: false)
        await scriptRefresh()
        let installed = DesignFixtures.entry("commit-message", in: DesignFixtures.api).id
        await app.sync(store, runner: runner, of: installed)?.value
        #expect(app.presentation == nil)
        #expect(await count(of: Self.sync) == 2)

        // A row the read no longer lists, and another skill edited: the whole scope's question.
        store.preload(snapshot: DesignFixtures.api)
        await scriptScope(edited: true)
        await app.sync(store, runner: runner, of: "no-such-skill")?.value
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited))
        #expect(await count(of: Self.sync) == 2)
        app.cancelSync()
    }

    // MARK: - Retry

    /// The banner's Retry of a failed Sync is a Sync: with nothing changed on disk it runs as before; when a skill
    /// was edited since (the snapshot on screen does not know), it asks, Cancel runs nothing, and the yes is that
    /// Retry (the old banner goes at once).
    @Test(.timeLimit(.minutes(1))) func theRetryOfAFailedSyncAsksToo() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try await failedSync(in: app, runner: runner)

        // Nothing changed on disk: Retry runs as before (and fails again here).
        await client.script(
            Self.sync, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptScope(edited: false)
        await scriptRefresh()
        let plain: Task<Void, Never>? = app.retry(runner: runner)
        let retried = try #require(plain, "Retry of a clean scope did not run")
        await retried.value
        #expect(app.presentation == nil && runner.banner != nil)
        #expect(await count(of: Self.sync) == 2)

        store.preload(snapshot: DesignFixtures.api)
        await scriptScope(edited: true)
        await app.retry(runner: runner)?.value
        let question = try #require(app.syncQuestion, "Retry replaced edited files without asking")
        #expect(question == SyncQuestion.scopeSync(in: Self.edited))
        app.cancelSync()
        let stray: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(stray == nil && runner.banner != nil)
        #expect(await count(of: Self.sync) == 2)

        await client.lines(Self.sync, in: scope, [])
        await scriptScope(edited: true)
        await scriptRefresh()
        await app.retry(runner: runner)?.value
        #expect(app.syncQuestion == question)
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

        await scriptScope(edited: true)
        await app.retry(runner: runner)?.value
        let question = try #require(app.syncQuestion, "Retry replaced edited files without asking")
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

    /// The Retry's read fails: nothing runs, a toast says why, and the failure's banner stays with its Retry.
    @Test(.timeLimit(.minutes(1))) func theRetryRunsNothingWhenTheScopeCannotBeRead() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try await failedSync(in: app, runner: runner)
        let banner = runner.banner
        await app.retry(runner: runner)?.value
        #expect(await count(of: Self.sync) == 1, "Retry ran without knowing whether a skill was edited")
        #expect(app.presentation == nil)
        #expect(runner.toast?.text == SheetCopy.localChangesNotChecked && runner.toast?.tone == .warning)
        #expect(runner.banner == banner && runner.failedSync === store, "the failure and its Retry went")
    }

    /// The Retry was asked about, and before the yes another run ended, so the failed Sync is no longer what Retry
    /// would run: the yes runs nothing, and a toast says so instead of the dialog just closing.
    @Test(.timeLimit(.minutes(1))) func aYesToARetryThatNoLongerAppliesSaysSo() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try await failedSync(in: app, runner: runner)
        await scriptScope(edited: true)
        await app.retry(runner: runner)?.value
        let question = try #require(app.syncQuestion)

        // Check ends while the question is open: the last run is no failed Sync any more.
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
        await scriptRefresh()
        await runner.check(in: store)
        #expect(runner.failedSync == nil)

        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(yes == nil, "the yes ran something that was not asked about")
        #expect(app.presentation == nil)
        #expect(runner.toast?.text == SheetCopy.retryNoLongerApplies && runner.toast?.tone == .warning)
        #expect(await count(of: Self.sync) == 1)
    }

    /// A failed run's banner shows in every scope. Its Retry, asked from another scope than the failed run's, names
    /// that scope first; asked from its own scope, the question names none.
    @Test(.timeLimit(.minutes(1))) func aRetryAskedFromAnotherScopeNamesItsScope() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        _ = try await failedSync(in: app, runner: runner)
        let name = ShellCopy.name(of: scope)
        #expect(name == "overwrite-confirm-tests")

        await scriptScope(edited: true)
        await app.retry(runner: runner)?.value
        #expect(app.syncQuestion?.scope == nil && app.syncQuestion?.message == Self.syncMessage)
        app.cancelSync()

        app.selectedScope = .personal
        await scriptScope(edited: true)
        await app.retry(runner: runner)?.value
        let question = try #require(app.syncQuestion)
        #expect(question.scope == name && app.syncRequest?.scope == scope)
        #expect(question.title == "Sync and replace edited files?")
        #expect(
            question.message
                == "This runs in overwrite-confirm-tests, not in the scope shown.\n\n" + Self.syncMessage)

        // Its yes is that Retry, in the scope it names.
        await client.lines(Self.sync, in: scope, [])
        await scriptRefresh()
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        let task = try #require(yes, "the yes started no run")
        await task.value
        #expect(await count(of: Self.sync) == 2)
        #expect(runner.activity.first?.scope == scope)
    }

    // MARK: - Update and Update All

    /// Update of one package and Update All in a scope without local changes: no question, one `update`.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func updateOfACleanScopeStartsAtOnce(all: Bool) async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: all, store: store)
        let command = review.updateCommand
        await client.lines(command, in: scope, [])
        await scriptScope(edited: false)
        await scriptRefresh()
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false
        let started: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) { closed = true }
        let task = try #require(started)
        await task.value
        #expect(review.overwriteQuestion == nil, "a clean scope was asked about")
        #expect(closed && run.phase == .succeeded)
        #expect(await count(of: command) == 1)
    }

    /// With a skill changed on disk, which the snapshot the sheet opened over does not know, Update (one package or
    /// Update All) asks first and names the skills restored. Cancel runs nothing and leaves the sheet as it was;
    /// the yes runs `update` once, for the reviewed packages, also when the dialog's binding was set back before
    /// the button's action (tried for Update All).
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func updateAsksBeforeItReplacesEditedFiles(all: Bool) async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: all, store: store)
        let command = review.updateCommand
        #expect(command == .update(packages: all ? ["anthropics/skills", "acme/review-pr"] : ["anthropics/skills"]))
        await client.lines(command, in: scope, [])
        await scriptScope(edited: true)
        await scriptScope(edited: true)
        await scriptRefresh()
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false

        await review.requestUpdate(with: run, in: store, runner: runner) { closed = true }?.value
        let question = try #require(review.overwriteQuestion, "Update did not ask about an edit made since")
        #expect(question == SyncQuestion.update(in: Self.edited))
        #expect(question.restores.map(\.skill) == ["jira-syntax", "sql-review", "commit-message"])
        #expect(question.message == Self.updateMessage)
        #expect(await mutations().isEmpty, "nothing runs before the yes")
        #expect(!review.isCheckingOverwrite)

        review.cancelUpdate()
        #expect(review.overwriteQuestion == nil)
        let stray: Task<Void, Never>? = review.confirmUpdate(question, with: run, in: store, runner: runner) {
            closed = true
        }
        #expect(stray == nil, "a yes after Cancel ran")
        #expect(await mutations().isEmpty)
        #expect(!closed && !run.isRunning && run.failure == nil && runner.activity.isEmpty)
        #expect(review.phase == .loaded)

        // Asked again, then the yes.
        await review.requestUpdate(with: run, in: store, runner: runner) { closed = true }?.value
        #expect(review.overwriteQuestion == question)
        if all {
            // Esc, or SwiftUI setting the binding back before the button's action.
            review.closeOverwriteQuestion()
            #expect(review.overwriteQuestion == nil)
            #expect(await mutations().isEmpty, "dismissing the question ran something")
            #expect(!run.isRunning)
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

    /// The question is read from the scope as it is when Update is pressed: an edit put back since the snapshot
    /// was taken is not asked about.
    @Test(.timeLimit(.minutes(1))) func updateReadsTheScopeAsItIsNow() async throws {
        let store = scopeStore(Self.edited)
        let review = review(all: false, store: store)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        #expect(SyncQuestion.update(in: store.snapshot) != nil, "the snapshot on screen still shows the edit")
        await client.lines(review.updateCommand, in: scope, [])
        await scriptScope(edited: false)
        await scriptRefresh()
        await review.requestUpdate(with: run, in: store, runner: runner) {}?.value
        #expect(review.overwriteQuestion == nil)
        #expect(await count(of: review.updateCommand) == 1)
    }

    /// The read in front of Update fails: nothing runs, nothing is asked, and the sheet says why in the place of a
    /// failed update; Update can be pressed again.
    @Test(.timeLimit(.minutes(1))) func updateRunsNothingWhenTheScopeCannotBeRead() async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: false, store: store)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false
        await review.requestUpdate(with: run, in: store, runner: runner) { closed = true }?.value
        #expect(await mutations().isEmpty, "Update ran without knowing whether a skill was edited")
        #expect(review.overwriteQuestion == nil && !review.isCheckingOverwrite && !closed)
        #expect(run.failure?.title == "Couldn’t update pdf.")
        #expect(run.failure?.reason == SheetCopy.localChangesNotChecked)
        #expect(run.failedEntry == nil && runner.activity.isEmpty)
        let button = review.primaryButton(isRunning: run.isRunning, failure: run.failure)
        #expect(button == .update(isDefault: true, isEnabled: true), "Update cannot be pressed again")
    }

    /// A second click on Update while the scope is read starts nothing: `update` runs once.
    @Test(.timeLimit(.minutes(1))) func aSecondUpdateDuringTheReadRunsOnce() async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: false, store: store)
        let command = review.updateCommand
        let held = Gate()
        await scriptScope(edited: false, gate: held)
        await client.lines(command, in: scope, [])
        await scriptRefresh()
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        let first: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) {}
        await held.arrived()
        #expect(review.isCheckingOverwrite && !run.isRunning)
        #expect(runner.isRunning && runner.reading?.scope == scope, "nothing else may start under the sheet")
        let second: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) {}
        #expect(first != nil && second == first, "the second click started a read of its own")
        await held.open()
        await first?.value
        #expect(!review.isCheckingOverwrite)
        #expect(await count(of: command) == 1)
        #expect(await count(of: .status) == 2, "one read in front of Update, one after it")
    }

    /// The sheet closes while the scope is read (`cancelUpdate`, from its `onDisappear`): nothing is asked and
    /// nothing runs once the read ends. The read itself is not cancelled: it lands like any refresh, and the
    /// refresh it replaced (a ⌘R still in flight) keeps its Activity row.
    @Test(.timeLimit(.minutes(1))) func closingTheSheetDuringTheReadRunsNothing() async throws {
        let store = scopeStore(DesignFixtures.api)
        let review = review(all: false, store: store)
        var rows: [ActionRunner.ActivityEntry] = []
        store.recordActivity = { rows.append($0) }
        let early = Gate()
        await scriptScope(edited: false, gate: early)
        let refresh = Task { await store.refresh() }
        await early.arrived()
        let held = Gate()
        await scriptScope(edited: true, gate: held)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        let started: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) {}
        await held.arrived()
        review.cancelUpdate()
        #expect(!review.isCheckingOverwrite && !runner.isRunning, "the closed sheet still holds the runner")
        await held.open()
        await started?.value
        #expect(review.overwriteQuestion == nil && run.failure == nil && !run.isRunning)
        #expect(await mutations().isEmpty)
        #expect(SyncQuestion.update(in: store.snapshot) != nil, "the read was cancelled with the sheet")
        #expect(rows.count == 1, "the refresh the read replaced lost its Activity row")
        await early.open()
        await refresh.value
        #expect(rows.count == 1)
    }

    // MARK: - Busy while the scope is read

    /// While the scope is read nothing else opens or starts: every sheet and alert is refused, a sheet's command is
    /// refused as during a run, the binary and the scope's sidebar row stay. All of it ends with the read.
    @Test(.timeLimit(.minutes(1))) func nothingOpensOrRunsDuringTheRead() async throws {
        let held = Gate()
        await scriptScope(edited: true, gate: held)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        #expect(app.isDeciding && app.isPresenting && runner.isRunning && runner.current == nil)
        #expect(runner.reading?.scope == scope)
        #expect(!app.request(.addSkill(query: nil)), "Add Skill opened during the read")
        #expect(!app.request(.updateAll), "Review Update opened during the read")
        #expect(!app.request(.remove(skills: ["pdf"])), "the Remove alert opened during the read")
        #expect(app.presentation == nil && !app.canChangeBinary && !app.canRemoveFromSidebar(scope))
        let sheetRun = SheetRun()
        let other: Task<Void, Never>? = sheetRun.start(
            .update(packages: ["anthropics/skills"]), title: "Updating…", outcome: { _ in "" }, in: store,
            runner: runner, onSuccess: {})
        #expect(other == nil && sheetRun.failure?.reason == SheetCopy.anotherRunInFlight)
        await runner.check(in: store)
        #expect(runner.activity.isEmpty, "Check ran during the read")

        await held.open()
        await started?.value
        #expect(!app.isDeciding && runner.reading == nil && !runner.isRunning)
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited), "the question did not come up")
        #expect(await mutations().isEmpty)
        app.cancelSync()
        #expect(app.canChangeBinary && app.canRemoveFromSidebar(scope))
        #expect(app.request(.addSkill(query: nil)), "sheets stayed refused after the read")
    }

    /// The one sheet that can still come up during the read is not the window's to refuse (the app-update sheet):
    /// the question cannot be asked over it, so nothing runs and a toast says so.
    @Test(.timeLimit(.minutes(1))) func aQuestionThatCannotBeAskedSaysSo() async throws {
        let held = Gate()
        await scriptScope(edited: true, gate: held)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        app.isAppUpdatePresenting = true
        await held.open()
        await started?.value
        #expect(app.presentation == nil && app.syncQuestion == nil)
        #expect(runner.toast?.text == SheetCopy.couldNotAsk && runner.toast?.tone == .warning)
        #expect(await mutations().isEmpty)
    }

    /// Only the same request is the same click. During a Sync's read, a Sync of another scope and the banner's
    /// Retry start nothing, read nothing, and say that another command is running; they are not handed the first
    /// Sync's task as if they had been done.
    @Test(.timeLimit(.minutes(1))) func anotherRequestDuringTheReadIsRefusedAloud() async throws {
        let other = Scope.project(URL(fileURLWithPath: "/tmp/overwrite-confirm-other"))
        let app = app()
        app.settings.remember(project: other.root)
        let runner = ActionRunner(queue: app.queue)
        let store = try await failedSync(in: app, runner: runner)
        let second = try #require(app.store(for: other))
        second.preload(snapshot: DesignFixtures.api)
        let banner = runner.banner

        let held = Gate()
        await scriptScope(edited: false, gate: held)
        await client.lines(Self.sync, in: scope, [])
        await scriptRefresh()
        let first: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        let same: Task<Void, Never>? = app.sync(store, runner: runner)
        #expect(first != nil && same == first && runner.toast == nil)

        let elsewhere: Task<Void, Never>? = app.sync(second, runner: runner)
        #expect(elsewhere == nil, "another scope's Sync was taken for this one")
        #expect(runner.toast?.text == SheetCopy.anotherRunInFlight && runner.toast?.tone == .warning)
        runner.toast = nil
        let retried: Task<Void, Never>? = app.retry(runner: runner)
        #expect(retried == nil, "the Retry was taken for the Sync")
        #expect(runner.toast?.text == SheetCopy.anotherRunInFlight)
        #expect(runner.banner == banner, "the failure's banner went")

        await held.open()
        await first?.value
        #expect(await count(of: Self.sync) == 2, "the failed Sync, then this one, once")
        let invocations: [Invocation] = await client.invocations
        #expect(invocations.filter { $0.scope == other }.isEmpty, "the other scope was read or synced")
    }

    /// A Sync whose scope the sidebar left during the read asks about a scope that is not shown any more, and says
    /// which.
    @Test(.timeLimit(.minutes(1))) func aSyncWhoseScopeIsNoLongerShownNamesIt() async throws {
        let held = Gate()
        await scriptScope(edited: true, gate: held)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        app.selectedScope = .personal
        await held.open()
        await started?.value
        let question = try #require(app.syncQuestion)
        #expect(question.scope == "overwrite-confirm-tests" && app.syncRequest?.scope == scope)
        #expect(question.message.hasPrefix("This runs in overwrite-confirm-tests, not in the scope shown.\n\n"))
        app.cancelSync()
    }

    /// The failed read's notice never takes a banner's place: the failure that is up keeps its banner and its
    /// Retry (and an integrity failure stays until dismissed), and a toast carries the reason.
    @Test(.timeLimit(.minutes(1))) func aFailedReadLeavesTheBannerThatIsUp() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try await failedSync(in: app, runner: runner)
        let banner = runner.banner
        await app.sync(store, runner: runner)?.value
        #expect(runner.banner == banner && runner.failedSync === store, "the failure and its Retry went")
        #expect(runner.toast?.text == SheetCopy.localChangesNotChecked && runner.toast?.tone == .warning)
        #expect(await count(of: Self.sync) == 1)
    }

    // MARK: - Which read counts

    /// A refresh already in flight when Sync is clicked does not answer for it (it may have read the files before
    /// the edit): Sync reads again, and asks about what that read finds.
    @Test(.timeLimit(.minutes(1))) func aRefreshInFlightBeforeTheClickDoesNotCount() async throws {
        let early = Gate()
        await scriptScope(edited: false, gate: early)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let refresh = Task { await store.refresh() }
        await early.arrived()
        await scriptScope(edited: true)
        await app.sync(store, runner: runner)?.value
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited), "the earlier read answered for Sync")
        #expect(await mutations().isEmpty)
        await early.open()
        await refresh.value
        #expect(SyncQuestion.scopeSync(in: store.snapshot) != nil, "the earlier read landed over the later one")
        app.cancelSync()
    }

    /// A refresh that starts after the click and replaces Sync's read (⌘R) does count: Sync waits for it to end
    /// and decides from it, instead of saying that the skills could not be checked.
    @Test(.timeLimit(.minutes(1))) func aRefreshThatReplacesTheReadAnswersForIt() async throws {
        let (ours, later) = (Gate(), Gate())
        await scriptScope(edited: false, gate: ours)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await ours.arrived()
        await scriptScope(edited: true, gate: later)
        let refresh = Task { await store.refresh() }
        await later.arrived()
        // Sync's own read ends first, replaced: nothing is decided until the later one has ended.
        await ours.open()
        #expect(app.isDeciding && app.syncQuestion == nil && runner.banner == nil)
        await later.open()
        await refresh.value
        await started?.value
        #expect(runner.banner == nil && runner.toast == nil, "a replaced read was reported as a failed one")
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited))
        #expect(await mutations().isEmpty)
        app.cancelSync()
    }

    /// The read is not a refresh anybody asked for: it leaves the last Repair's result in the Health popover, and
    /// when it replaces a refresh the user started, that refresh still gets its Activity row.
    @Test(.timeLimit(.minutes(1))) func theReadKeepsWhatARefreshOwes() async throws {
        let store = scopeStore(DesignFixtures.api)
        let repaired = #"{"ok":true,"passed":[],"problems":[],"fixed":["links: relinked pdf"],"warnings":[]}"#
        await scriptScope(edited: false)
        await store.refreshAfterMutation(repair: DesignFixtures.decode(DoctorDocument.self, json: repaired))
        let shown = try #require(store.snapshot?.doctor)
        await scriptScope(edited: false)
        #expect(await store.refreshBeforeReplacing())
        #expect(store.snapshot?.doctor == shown, "the read dropped the Repair's result")

        var rows: [ActionRunner.ActivityEntry] = []
        store.recordActivity = { rows.append($0) }
        let early = Gate()
        await scriptScope(edited: false, gate: early)
        let refresh = Task { await store.refresh() }
        await early.arrived()
        await scriptScope(edited: false)
        #expect(await store.refreshBeforeReplacing())
        #expect(rows.count == 1, "the refresh the user started lost its Activity row")
        await early.open()
        await refresh.value
        #expect(rows.count == 1)
    }

    // MARK: - Reinstall from lock

    /// The `status --json` of a scope with two locked skills: pdf, and notes in `notes`.
    static func twoSkills(notes: String) -> String {
        #"{"ok":false,"entries":["#
            + #"{"package":"acme/pdf","skill":"pdf","version":"1.2.0","state":"ok","ok":true},"#
            + #"{"package":"acme/notes","skill":"notes","version":"1.0.0","state":"\#(notes)","ok":\#(notes == "ok")}],"#
            + #""policy":{},"repositories":[]}"#
    }

    /// Its `audit --json`: pdf was modified after it was installed, which is what the Security tab's restore
    /// button stands on. notes is never named here: `status` alone says when it is changed on disk.
    static let pdfModified =
        #"{"ok":false,"skills":[{"skill":"pdf","kind":"package","path":".agents/skills/pdf","#
        + #""package":"acme/pdf","version":"1.2.0","findings":[{"rule":"modified","#
        + #""path":".agents/skills/pdf","line":null,"message":"modified after skillcask installed it"}],"#
        + #""commands":[],"network":[],"paths":[],"env":[],"scripts":[]}]}"#

    static func twoSkillsSnapshot(notes: String, audit: String = pdfModified) -> ScopeSnapshot {
        ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, json: twoSkills(notes: notes)),
            audit: DesignFixtures.decode(AuditDocument.self, json: audit), doctor: nil, outdated: nil)
    }

    func scriptTwoSkills(notes: String, audit: String = pdfModified) async {
        await client.json(.status, in: scope, Self.twoSkills(notes: notes))
        await client.json(.audit, in: scope, audit)
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
    }

    /// The Security tab's "Reinstall from lock" asks nothing before the read and once after it: the question names
    /// the tab's own skill first and every other skill the read found, so a skill edited after the tab was drawn
    /// (one only `status` calls changed, here) is shown before the yes, and nothing is asked twice.
    @Test(.timeLimit(.minutes(1))) func reinstallFromLockAsksOnceAfterTheRead() async throws {
        let restore = Invocation.Command.install(frozen: true)
        let shown = Self.twoSkillsSnapshot(notes: "ok")
        let read = Self.twoSkillsSnapshot(notes: "modified")
        #expect(SecurityContent(entry: DesignFixtures.entry("pdf", in: shown), snapshot: shown).restores.count == 1)
        #expect(read.lockRestores.map(\.skill) == ["pdf"], "audit names one skill")
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try store(of: app, shown)
        let skill = DesignFixtures.entry("pdf", in: shown).id

        // The read fails.
        await app.restore(store, runner: runner, of: skill)?.value
        #expect(await mutations().isEmpty, "Reinstall ran without knowing whether a skill was edited")
        #expect(runner.banner?.title == ActionCopy.couldNotRestore)
        #expect(runner.banner?.reason == SheetCopy.localChangesNotChecked)
        #expect(app.presentation == nil)
        runner.dismissBanner()

        // The read finds notes edited since the tab was drawn.
        await scriptTwoSkills(notes: "modified")
        await app.restore(store, runner: runner, of: skill)?.value
        let question = try #require(app.syncQuestion, "Reinstall ran without its question")
        #expect(question.run == .reinstall)
        #expect(question.restores.map(\.skill) == ["pdf", "notes"], "the tab's own skill first, then the others")
        #expect(question.restores.map(\.reason) == [.changed, .changed])
        #expect(question.title == "Reinstall 2 skills from the lock?" && question.confirm == "Reinstall")
        #expect(question.message == SecurityCopy.restoreMessage(question.restores) && question.isDestructive)
        #expect(await mutations().isEmpty, "Reinstall ran before the yes")

        await client.lines(restore, in: scope, [])
        await scriptRefresh()
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        let task = try #require(yes, "the yes started no run")
        await task.value
        #expect(app.presentation == nil, "a second question followed the first")
        #expect(await count(of: restore) == 1)
        #expect(await count(of: Self.sync) == 0, "the yes ran a plain Sync")
    }

    /// The tab's question is asked also when no edit is lost and for one skill alone, as it always was; a row the
    /// read finds with nothing left to restore asks only when another skill is changed on disk.
    @Test(.timeLimit(.minutes(1))) func reinstallFromLockAsksAlsoWithoutOtherEdits() async throws {
        let restore = Invocation.Command.install(frozen: true)
        let shown = Self.twoSkillsSnapshot(notes: "ok")
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try store(of: app, shown)
        let skill = DesignFixtures.entry("pdf", in: shown).id

        await scriptTwoSkills(notes: "ok")
        await app.restore(store, runner: runner, of: skill)?.value
        let alone = try #require(app.syncQuestion, "Reinstall ran without its question")
        #expect(alone.run == .reinstall && alone.restores.map(\.skill) == ["pdf"])
        #expect(alone.title == "Reinstall pdf from the lock?" && alone.message == SecurityCopy.reinstallNote)
        #expect(await mutations().isEmpty)
        app.cancelSync()
        #expect(await mutations().isEmpty, "Cancel ran the restore")

        // The read finds pdf as the lock has it, and notes edited: the Retry's words, which name no "this one".
        await scriptTwoSkills(notes: "modified", audit: ScopeStoreTests.emptyAudit)
        await app.restore(store, runner: runner, of: skill)?.value
        let other = try #require(app.syncQuestion, "an edit was replaced unasked")
        #expect(other.run == .restore && other.restores.map(\.skill) == ["notes"])
        app.cancelSync()

        // The read finds nothing that differs from the lock: nothing to ask, and nothing is replaced.
        await client.lines(restore, in: scope, [])
        await scriptTwoSkills(notes: "ok", audit: ScopeStoreTests.emptyAudit)
        await scriptRefresh()
        await app.restore(store, runner: runner, of: skill)?.value
        #expect(app.presentation == nil)
        #expect(await count(of: restore) == 1)
    }

    // MARK: - The detail header

    /// The header's Sync of a skill that is all Sync would touch, as the snapshot on screen has it: pressed, it
    /// reads the scope, and an edit made since that snapshot makes it ask, naming the edited skill.
    @Test(.timeLimit(.minutes(1))) func theHeadersSyncWithoutAQuestionReadsTheScopeToo() async throws {
        let shown = DetailFixTests.snapshot("status.api", audit: "audit.api", without: ["jira-syntax"])
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        let store = try store(of: app, shown)
        let entry = DesignFixtures.entry("sql-review", in: shown)
        let header = SkillDetailView.header(
            for: entry, store: store, runner: runner, tab: .constant(.overview), app: app
        ) { _ in }
        let fix = try #require(header.fix)
        #expect(fix.isEnabled)

        let status = DetailFixTests.statusJSON(
            "status.api", without: ["jira-syntax"], states: ["commit-message": "modified"])
        await client.json(.status, in: scope, status)
        await client.json(.audit, in: scope, DesignFixtures.text("audit.api", "json"))
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
        fix.start()
        // The press is a Sync in flight: the same request again is that one.
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion, "the header's Sync replaced an edit unasked")
        #expect(question.run == .skillSync && question.restores.first?.skill == "sql-review")
        #expect(question.restores.contains { $0.skill == "commit-message" && $0.reason == .changed })
        #expect(await mutations().isEmpty)
        app.cancelSync()
    }

    /// The Retry's question is open and another run is in flight when the yes comes: nothing runs, and the toast
    /// says that a command is running, not that the failed run was replaced.
    @Test(.timeLimit(.minutes(1))) func aYesToARetryDuringARunSaysThatACommandIsRunning() async throws {
        let app = app()
        let runner = ActionRunner(queue: app.queue)
        _ = try await failedSync(in: app, runner: runner)
        await scriptScope(edited: true)
        await app.retry(runner: runner)?.value
        let question = try #require(app.syncQuestion)
        runner.preloadRunning(title: ActionCopy.checking, in: scope)
        let yes: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(yes == nil)
        #expect(runner.toast?.text == SheetCopy.anotherRunInFlight && runner.toast?.tone == .warning)
        #expect(await count(of: Self.sync) == 1)
    }

    // MARK: - Refreshes around the read

    /// A Repair has ended and its own refresh is still in flight when Sync is clicked (the buttons are enabled
    /// again by then): the read replaces that refresh and carries the Repair's result on, so the Health popover
    /// shows it also when the question is cancelled.
    @Test(.timeLimit(.minutes(1))) func aReadThatReplacesARepairsRefreshKeepsItsResult() async throws {
        let repaired = #"{"ok":true,"passed":[],"problems":[],"fixed":["links: relinked pdf"],"warnings":[]}"#
        await client.json(.doctor(fix: true), in: scope, repaired)
        let held = Gate()
        await scriptScope(edited: true, gate: held)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let repair = Task { await runner.repair(in: store) }
        await held.arrived()
        #expect(!runner.isRunning, "the Repair's refresh still holds the runner")

        await scriptScope(edited: true)
        await app.sync(store, runner: runner)?.value
        #expect(app.syncQuestion != nil)
        app.cancelSync()
        let expected = ScopeSnapshot(
            status: DesignFixtures.decode(StatusDocument.self, json: DetailFixTests.statusJSON("status.api")),
            audit: nil, doctor: DesignFixtures.decode(DoctorDocument.self, json: repaired), outdated: nil
        )
        .doctor
        #expect(expected != nil && store.snapshot?.doctor == expected, "the Repair's result was lost to the read")
        await held.open()
        await repair.value
        #expect(store.snapshot?.doctor == expected)
        #expect(await mutations() == [.doctor(fix: true)])
    }

    /// A refresh replaces the read and is then cancelled (the list's task of a scope that was selected and left
    /// again): nothing failed, so the read is run again and Sync decides from it.
    @Test(.timeLimit(.minutes(1))) func aReplacingRefreshThatIsCancelledIsReadAgain() async throws {
        let (ours, replacing) = (Gate(), Gate())
        await scriptScope(edited: false, gate: ours)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await ours.arrived()
        await scriptScope(edited: false, gate: replacing)
        let left = Task { await store.refresh() }
        await replacing.arrived()
        left.cancel()
        await scriptScope(edited: true)
        await ours.open()
        await replacing.open()
        await left.value
        await started?.value
        #expect(runner.banner == nil && runner.toast == nil, "a cancelled refresh was reported as a failed read")
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited))
        #expect(await count(of: .status) == 3, "the read, the refresh that replaced it, the read again")
        #expect(await mutations().isEmpty)
        app.cancelSync()
    }

    /// Two refreshes replace the read, one after the other: Sync waits for the last and decides from that one.
    @Test(.timeLimit(.minutes(1))) func aChainOfReplacingRefreshesEndsInTheLast() async throws {
        let (ours, second, third) = (Gate(), Gate(), Gate())
        await scriptScope(edited: false, gate: ours)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await ours.arrived()
        await scriptScope(edited: false, gate: second)
        let first = Task { await store.refresh() }
        await second.arrived()
        await scriptScope(edited: true, gate: third)
        let last = Task { await store.refresh() }
        await third.arrived()
        await ours.open()
        await second.open()
        await first.value
        #expect(app.isDeciding && app.syncQuestion == nil && runner.banner == nil, "decided before the last one")
        await third.open()
        await last.value
        await started?.value
        #expect(runner.banner == nil && runner.toast == nil)
        #expect(app.syncQuestion == SyncQuestion.scopeSync(in: Self.edited))
        #expect(await count(of: .status) == 3)
        app.cancelSync()
    }

    /// While a Sync reads its scope, the Review Update sheet's Update is refused as during a run: it reads nothing
    /// and says that another command is running.
    @Test(.timeLimit(.minutes(1))) func updateIsRefusedWhileAnotherReadHoldsTheRunner() async throws {
        let held = Gate()
        await scriptScope(edited: true, gate: held)
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        let started: Task<Void, Never>? = app.sync(store, runner: runner)
        await held.arrived()
        let review = review(all: false, store: store)
        let run = SheetRun()
        let update: Task<Void, Never>? = review.requestUpdate(with: run, in: store, runner: runner) {}
        #expect(update == nil && !review.isCheckingOverwrite && review.overwriteQuestion == nil)
        #expect(run.failure?.title == "Couldn’t update pdf.")
        #expect(run.failure?.reason == SheetCopy.anotherRunInFlight)
        #expect(await count(of: .status) == 1, "the refused Update read the scope")
        await held.open()
        await started?.value
        #expect(await mutations().isEmpty)
        app.cancelSync()
    }

    // MARK: - What the read counts as an answer

    /// `status` answers and `audit` fails: the read knows nothing of the edits only `audit` names, so it does not
    /// count and Sync runs nothing.
    @Test(.timeLimit(.minutes(1))) func aReadWhoseAuditFailsRunsNothing() async throws {
        let failure = CLIError.failed(code: .network, message: "audit failed", hint: nil, stderr: "")
        func scriptFailingAudit() async {
            await client.json(.status, in: scope, DetailFixTests.statusJSON("status.api"))
            await client.script(.audit, in: scope, .error(failure))
            await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
        }
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let runner = ActionRunner(queue: app.queue)
        await scriptFailingAudit()
        let read: Bool = await store.refreshBeforeReplacing()
        #expect(!read, "a read without audit counted as an answer")
        #expect(await count(of: .status) == 1)
        #expect(await count(of: .audit) == 1)

        await scriptFailingAudit()
        await app.sync(store, runner: runner)?.value
        #expect(runner.banner?.title == ActionCopy.couldNotSync)
        #expect(runner.banner?.reason == SheetCopy.localChangesNotChecked)
        #expect(app.presentation == nil)
        #expect(await mutations().isEmpty, "Sync ran without audit's answer")
    }

    /// Every read is replaced by a refresh that is then cancelled: after `ScopeStore.rereads` more reads the read
    /// gives up and says that nothing was checked, instead of reading for ever.
    @Test(.timeLimit(.minutes(1))) func theReadGivesUpWhenEveryRereadIsReplacedAndCancelled() async throws {
        let app = app()
        let store = try store(of: app, DesignFixtures.api)
        let rounds = ScopeStore.rereads + 1
        var gates: [(read: Gate, replacing: Gate)] = []
        for _ in 0..<rounds {
            let pair = (read: Gate(), replacing: Gate())
            gates.append(pair)
            await scriptScope(edited: false, gate: pair.read)
            await scriptScope(edited: false, gate: pair.replacing)
        }
        let read = Task { await store.refreshBeforeReplacing() }
        for pair in gates {
            await pair.read.arrived()
            let replacing = Task { await store.refresh() }
            await pair.replacing.arrived()
            replacing.cancel()
            await pair.read.open()
            await pair.replacing.open()
            await replacing.value
        }
        let answered: Bool = await read.value
        #expect(!answered, "a read that never landed counted as an answer")
        #expect(await count(of: .status) == 2 * rounds, "the read went on after its last reread")
        #expect(await mutations().isEmpty)
    }
}
