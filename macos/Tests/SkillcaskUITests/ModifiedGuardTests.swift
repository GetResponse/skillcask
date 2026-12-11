import Foundation
import SkillcaskCore
import SkillcaskDomain
import Testing

@testable import SkillcaskUI

/// The app's half of spec D76. A CLI with the guard refuses to replace a skill edited in place (exit 6) unless
/// `--force` names it, so: the yes to a question tells the run to replace exactly the skills that question listed
/// (`--force=<skill>,…`, never the bare flag, and never to a CLI without it); and a run the CLI refuses all the same
/// (an edit after the question's read, or a run nothing asks about) ends in the same kind of question about the
/// folders the CLI listed, whose yes runs it again and whose no reports nothing. Everything here is state: the
/// dialogs are not pressed.
@Suite @MainActor struct ModifiedGuardTests {
    let client: FakeCLIClient
    let scope = Scope.project(URL(fileURLWithPath: "/tmp/modified-guard-tests"))

    init(client: FakeCLIClient = FakeCLIClient()) {
        self.client = client
    }

    static let sync = Invocation.Command.install(frozen: false)
    static let restore = Invocation.Command.install(frozen: true)
    static let update = Invocation.Command.update(packages: ["anthropics/skills"])
    static let old = Capabilities(version: Capabilities.minimum)
    static let guarded = Capabilities(version: Capabilities.minimum).adding(.force)

    /// Exit 6 as the CLI words it for `skills` (`tests/modified.rs`), read through `StderrReport`.
    static func refusal(_ skills: [String]) -> CLIError {
        let lines: [String] = skills.map { ".agents/skills/\($0) (acme/\($0) 1.0.0)" }
        return .failed(
            code: .modified,
            message: "\(skills.count) skill(s) modified after skillcask installed them; nothing was changed:\n"
                + lines.joined(separator: "\n"),
            hint: "copy what you want to keep, then run again with --force (--force=<skill>,… for some) to replace "
                + "them with what skills.lock pins",
            stderr: "")
    }

    /// A ready app whose sidebar lists `scope`, selected, over a CLI with `capabilities`.
    func makeApp(_ capabilities: Capabilities) -> AppStore {
        let defaults = UserDefaults(suiteName: "ModifiedGuardTests-\(UUID().uuidString)") ?? .standard
        let settings = SettingsStore(defaults: defaults)
        settings.remember(project: scope.root)
        let app = AppStore(settings: settings, client: client, capabilities: capabilities)
        app.selectedScope = scope
        return app
    }

    /// The app's store of `scope`, showing the api fixture.
    func appStore(of app: AppStore) throws -> ScopeStore {
        let store = try #require(app.store(for: scope))
        store.preload(snapshot: DesignFixtures.api)
        return store
    }

    /// A store of `scope` outside any app, as a sheet works on.
    func scopeStore(_ capabilities: Capabilities) -> ScopeStore {
        let store = ScopeStore(scope: scope, client: client, capabilities: capabilities) { _ in
            SkillText.parse("# fake")
        }
        store.preload(snapshot: DesignFixtures.api)
        return store
    }

    /// The trio of the api fixture with `edited` changed on disk: a read in front of a run, or a refresh after one.
    func scriptScope(edited: [String] = []) async {
        var states: [String: String] = [:]
        for name in edited {
            states[name] = "modified"
        }
        await client.json(.status, in: scope, DetailFixTests.statusJSON("status.api", states: states))
        await client.json(.audit, in: scope, DesignFixtures.text("audit.api", "json"))
        await client.json(.doctor(fix: false), in: scope, ScopeStoreTests.cleanDoctor)
    }

    /// The command lines of the mutations run so far, in order.
    func mutations() async -> [[String]] {
        let invocations: [Invocation] = await client.invocations
        return invocations.filter(\.isMutation).map(\.argv)
    }

    // MARK: - The yes names its skills

    /// The yes to Sync's question replaces exactly the skills it listed as changed on disk: the missing ones need
    /// no flag, and the bare flag is never sent.
    @Test(.timeLimit(.minutes(1))) func theYesToSyncForcesTheSkillsTheQuestionListed() async throws {
        await scriptScope(edited: ["commit-message", "pdf"])
        await client.lines(Self.sync, in: scope, ["installed pdf (anthropics/skills 1.2.0)"])
        await scriptScope()
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        #expect(question.restores.map(\.skill) == ["pdf", "jira-syntax", "sql-review", "commit-message"])
        #expect(question.forced == ["pdf", "commit-message"], "only what the question calls changed on disk")
        #expect(await mutations().isEmpty)
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install", "--force=pdf,commit-message"]])
        #expect(runner.activity.first?.command == "skillcask install --force=pdf,commit-message")
        #expect(runner.banner == nil && app.syncQuestion == nil && runner.refusedRun == nil)
    }

    /// A CLI from before the guard does not know the flag and replaces edited skills as the question said: it gets
    /// the plain command.
    @Test(.timeLimit(.minutes(1))) func anOlderCLIIsNotSentTheFlag() async throws {
        await scriptScope(edited: ["commit-message"])
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        let app = makeApp(Self.old)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install"]])
        #expect(!store.capabilities.supports(.force) && runner.banner == nil)
    }

    /// "Reinstall from lock" is `install --frozen`, which refuses the same way: its yes names its skills too.
    @Test(.timeLimit(.minutes(1))) func theYesToReinstallFromLockForcesItsSkills() async throws {
        await scriptScope(edited: ["commit-message"])
        await client.lines(Self.restore, in: scope, [])
        await scriptScope()
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.restore(store, runner: runner, of: "commit-message")?.value
        let question = try #require(app.syncQuestion)
        #expect(question.forced == ["commit-message"])
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install", "--force=commit-message", "--frozen"]])
    }

    /// The banner's Retry reads the scope again and asks again: the new run is told what the new question listed,
    /// not what the failed run was told.
    @Test(.timeLimit(.minutes(1))) func theRetryForcesWhatItsOwnQuestionListed() async throws {
        await scriptScope(edited: ["commit-message"])
        await client.script(
            Self.sync, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptScope(edited: ["commit-message"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        await app.confirmSync(try #require(app.syncQuestion), runner: runner)?.value
        #expect(runner.banner != nil && runner.failedSync === store)

        // By the Retry, commit-message was put back by hand and pdf was edited.
        await scriptScope(edited: ["pdf"])
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        await app.retry(runner: runner)?.value
        let again = try #require(app.syncQuestion)
        #expect(again.forced == ["pdf"])
        await app.confirmSync(again, runner: runner)?.value
        #expect(await mutations() == [["install", "--force=commit-message"], ["install", "--force=pdf"]])
        #expect(runner.banner == nil)
    }

    // MARK: - A run the CLI refuses

    /// A skill edited after the read in front of Sync: the CLI refuses (exit 6). No failure is shown; the app asks
    /// about the folder the CLI listed, and the yes runs Sync again, told to replace it.
    @Test(.timeLimit(.minutes(1))) func aRefusedSyncAsksAndTheYesRunsItAgain() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.old)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        #expect(await mutations() == [["install"]], "nothing is changed on disk by the read: no question, no flag")
        #expect(runner.banner == nil && runner.toast == nil, "a refusal is not reported as a failure")
        let question = try #require(app.syncQuestion, "the refusal did not ask")
        #expect(
            question
                == SyncQuestion.refused(
                    ModifiedSkills(folders: [Self.folder("pdf")]), rerunning: "Syncing with skills.lock…"))
        #expect(question.title == "Replace edited files and run again?" && question.isDestructive)
        #expect(
            question.message
                == "Syncing with skills.lock stopped before it changed anything: the command-line tool found skills "
                + "that were edited after they were installed.\nChanged on disk: pdf.\n\nRunning it again replaces "
                + "the edited files with the version skills.lock pins. Your changes are not kept; copy them first if "
                + "you need them.")
        #expect(question.confirm == "Replace and Run Again" && question.forced == ["pdf"])
        #expect(app.isPresenting && app.syncRequest?.scope == scope)
        #expect(runner.refusedRun?.store === store && runner.refusedRun?.skills.replaced == ["pdf"])
        #expect(store.capabilities.supports(.force), "a CLI that exits 6 has the flag, whatever its version says")
        #expect(app.capabilities?.supports(.force) == true, "learned for the binary, not for one scope")
        let other = Scope.project(URL(fileURLWithPath: "/tmp/modified-guard-tests-other"))
        #expect(app.store(for: other)?.capabilities.supports(.force) == true, "a scope opened later has it too")
        #expect(app.store(for: .personal)?.capabilities.supports(.force) == true)
        #expect(runner.activity.first?.ending == .failed(.modified), "the refused run stays in Activity")

        // Asking again while the question is up changes nothing.
        let asked = app.presentation
        app.askRefused(runner: runner)
        #expect(app.presentation == asked && runner.banner == nil)

        await client.lines(Self.sync, in: scope, ["installed pdf (acme/pdf 1.0.0)"])
        await scriptScope()
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install"], ["install", "--force=pdf"]])
        #expect(app.syncQuestion == nil && runner.banner == nil && runner.refusedRun == nil)
        #expect(runner.toast?.tone == .success)
        let twice: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(twice == nil, "a second yes ran again")
    }

    static func folder(_ skill: String) -> ModifiedSkills.Folder {
        .init(skill: skill, path: ".agents/skills/\(skill)", package: "acme/\(skill)", version: "1.0.0")
    }

    /// The no: nothing runs, nothing is reported as a failure, and nothing of the run is left to retry.
    @Test(.timeLimit(.minutes(1))) func cancellingTheQuestionOfARefusedRunReportsNothing() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        app.cancelSync(runner: runner)
        #expect(app.presentation == nil && app.syncQuestion == nil)
        #expect(runner.banner == nil && runner.toast == nil && runner.refusedRun == nil)
        #expect(runner.failedSync == nil, "the banner's Retry has nothing to run")
        let stray: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(stray == nil, "a yes after Cancel ran")
        #expect(await mutations() == [["install"]])
        #expect(runner.activity.count == 1)
    }

    /// The yes to the first question stands: a run refused over one more skill is told to replace that one too.
    @Test(.timeLimit(.minutes(1))) func aRefusalAfterAYesKeepsWhatWasConfirmed() async throws {
        await scriptScope(edited: ["commit-message"])
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["commit-message", "pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        await app.confirmSync(try #require(app.syncQuestion), runner: runner)?.value
        let second = try #require(app.syncQuestion)
        #expect(second.run == .refused)
        #expect(second.forced == ["commit-message", "pdf"], "everything the new run replaces is listed")
        #expect(second.message.contains("Changed on disk: commit-message, pdf."), "\(second.message)")
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        await app.confirmSync(second, runner: runner)?.value
        #expect(
            await mutations() == [["install", "--force=commit-message"], ["install", "--force=commit-message,pdf"]])
    }

    /// A folder that left skills.lock is listed by the CLI but did not stop the command: it is neither asked about
    /// nor forced, so the run keeps it as it does without the flag.
    @Test(.timeLimit(.minutes(1))) func aFolderThatLeftTheLockIsNotForced() throws {
        let skills = try #require(
            ModifiedSkills(
                message: "2 skill(s) modified after skillcask installed them; nothing was changed:\n"
                    + ".agents/skills/one (acme/one 1.0.0)\n.agents/skills/two (no longer in skills.lock)"))
        let question = SyncQuestion.refused(skills)
        #expect(question.restores == [LockRestore(skill: "one", reason: .changed, message: "")])
        #expect(question.forced == ["one"])
    }

    /// Remove asks nothing first and runs from the window: refused, it asks, and the yes removes with the flag.
    @Test(.timeLimit(.minutes(1))) func aRefusedRemoveAsksToo() async throws {
        let remove = Invocation.Command.remove(packages: ["acme/review-pr"])
        await client.script(remove, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        let end: ActionRunner.RunEnd? = await runner.run(
            remove, title: "Removing review-pr…", failure: "Couldn’t remove review-pr.",
            outcome: { _ in "Removed review-pr" }, in: store)
        #expect(end != .succeeded && runner.banner == nil)
        app.askRefused(runner: runner)
        let question = try #require(app.syncQuestion)
        #expect(question.run == .refused && question.forced == ["pdf"])
        await client.lines(remove, in: scope, ["removed review-pr"])
        await scriptScope()
        await app.confirmSync(question, runner: runner)?.value
        #expect(
            await mutations() == [
                ["remove", "--", "acme/review-pr"], ["remove", "--force=pdf", "--", "acme/review-pr"],
            ])
        #expect(runner.toast?.text == "Removed review-pr" && runner.banner == nil)
    }

    /// While another sheet is up the question cannot be asked: the refusal then shows as the failure it is, in the
    /// app's words, so the run does not end without a word.
    @Test(.timeLimit(.minutes(1))) func aRefusalThatCannotBeAskedAboutIsShownAsAFailure() async throws {
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf", "review-pr"])))
        await scriptScope(edited: ["pdf", "review-pr"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await runner.start(.sync, in: store).value
        #expect(runner.banner == nil && runner.refusedRun != nil)
        #expect(app.request(.addSkill(query: nil)))
        app.askRefused(runner: runner)
        #expect(app.syncQuestion == nil && runner.refusedRun == nil)
        let banner = try #require(runner.banner)
        #expect(banner.title == "Couldn’t sync.")
        #expect(banner.reason == "pdf and review-pr were edited after they were installed, so nothing was changed.")
        #expect(banner.action == "Copy what you want to keep, then try again." && banner.severity == .warning)
        #expect(banner.remedy == nil && !banner.isIntegrity)
    }

    // MARK: - Copy

    /// Exit 6 is a known code: its own word in Activity, and where no question can be asked the app's sentence in
    /// place of the CLI's list and of its `--force` hint.
    @Test func exitSixHasItsOwnWords() {
        let message = ErrorCopy.message(for: Self.refusal(["pdf"]))
        #expect(message.title == "pdf was edited after it was installed, so nothing was changed.")
        #expect(message.action == ErrorCopy.modifiedAction && message.severity == .warning)
        #expect(ActivityCopy.word(for: .failed(.modified)) == "edited skills")
        // Worded otherwise, it is shown as the CLI said it.
        let other = ErrorCopy.message(
            for: .failed(code: .modified, message: "acme/one was modified", hint: nil, stderr: ""))
        #expect(other.title == "acme/one was modified.")
        // Its action is the app's, with the CLI's hint or without: nobody is told to type a flag.
        let hinted = ErrorCopy.message(
            for: .failed(
                code: .modified, message: "acme/one was modified",
                hint: "copy what you want to keep, then run again with --force", stderr: ""))
        let action = "Details lists the skills. Copy what you want to keep, then Sync: it asks before it replaces them."
        #expect(other.action == action && hinted.action == action)
        #expect(hinted.severity == .warning)
    }

    /// The question names the run that stopped, and says so when the CLI could not tell an older version from an
    /// edit.
    @Test func theQuestionSaysWhatRunsAgainAndWhatItCannotKnow() {
        let unread = ModifiedSkills(folders: [Self.folder("pdf")], historyUnread: true)
        let question = SyncQuestion.refused(unread, rerunning: "Updating pdf…")
        #expect(question.mayBeOutOfDate && question.refusedRun == "Updating pdf…")
        #expect(
            question.message
                == "Updating pdf stopped before it changed anything: the command-line tool found skills that were "
                + "edited after they were installed.\nChanged on disk: pdf.\n\nThe git history of skills.lock could "
                + "not be read, so a skill listed here may only be an older version that was never edited.\n\n"
                + "Running it again replaces the edited files with the version skills.lock pins. Your changes are "
                + "not kept; copy them first if you need them.")
        let plain = SyncQuestion.refused(ModifiedSkills(folders: [Self.folder("pdf")]))
        #expect(plain.message.hasPrefix("Nothing was changed: the command-line tool found"))
        #expect(!plain.message.contains("git history"))
        #expect(question.asked(in: "api").mayBeOutOfDate && question.asked(in: "api").refusedRun == "Updating pdf…")
    }

    /// `status` names `--force` in its hint when a skill is modified (`src/commands.rs` `status_hint`); in the app
    /// that is still Sync, which asks.
    @Test func theStatusHintStaysSync() {
        for hint in [
            "run skillcask install",
            "run skillcask install; a skill edited in place is replaced only with --force=<skill>",
            "run skillcask install; ask the user before adding --force=<skill>, which replaces a skill edited in "
                + "place",
        ] {
            #expect(ErrorCopy.action(forHint: hint) == "Sync this project.", "\(hint)")
        }
    }

    // MARK: - Sheets

    /// A sheet's command the CLI refuses: no failure in the sheet but its question; the yes runs the command again
    /// with the flag and the sheet ends as on any success.
    @Test(.timeLimit(.minutes(1))) func aSheetsRefusedRunAsksInTheSheet() async throws {
        let add = Invocation.Command.add(spec: "acme/new", repository: nil, adopt: false, rename: [:], skills: [])
        await client.script(add, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let store = scopeStore(Self.old)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var successes = 0
        await run.start(
            add, title: "Adding new…", failure: "Couldn’t add new.", outcome: { _ in "Added new" }, in: store,
            runner: runner, onSuccess: { successes += 1 })?
            .value
        let question = try #require(run.question, "the sheet did not ask")
        #expect(question.run == .refused && question.forced == ["pdf"])
        #expect(run.phase == .idle && run.failure == nil && run.failedEntry == nil && run.headline == nil)
        #expect(successes == 0 && runner.banner == nil && runner.refusedRun == nil, "a sheet's run is the sheet's")

        // SwiftUI may set the binding back before the button's action: the yes still finds its question.
        run.closeQuestion()
        #expect(run.question == nil)
        await client.lines(add, in: scope, ["added acme/new = \"^1.0\" (1.0.0)"])
        await scriptScope()
        await run.confirm(question)?.value
        #expect(await mutations() == [["add", "--", "acme/new"], ["add", "--force=pdf", "--", "acme/new"]])
        #expect(successes == 1 && run.phase == .succeeded && run.question == nil)
        let twice: Task<Void, Never>? = run.confirm(question)
        #expect(twice == nil, "a second yes ran again")
    }

    /// The sheet's Cancel: the sheet is as before the run, and a yes that comes after it runs nothing.
    @Test(.timeLimit(.minutes(1))) func cancellingASheetsQuestionLeavesTheSheetAsItWas() async throws {
        await client.script(Self.update, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let store = scopeStore(Self.guarded)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var successes = 0
        await run.start(
            Self.update, title: "Updating pdf…", outcome: { _ in "Updated pdf" }, in: store, runner: runner,
            onSuccess: { successes += 1 })?
            .value
        let question = try #require(run.question)
        run.cancelQuestion()
        #expect(run.question == nil && run.phase == .idle && run.failure == nil && run.canClose)
        let stray: Task<Void, Never>? = run.confirm(question)
        #expect(stray == nil && successes == 0)
        #expect(await mutations() == [["update", "--", "anthropics/skills"]])
    }

    /// A batch (Adopt All) does not ask: a refused item fails in its row, in the app's words.
    @Test(.timeLimit(.minutes(1))) func aRefusedBatchItemFailsInItsRow() async throws {
        let adopt = Invocation.Command.add(
            spec: "github:acme/pdf", repository: nil, adopt: true, rename: [:], skills: [])
        await client.script(adopt, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let store = scopeStore(Self.guarded)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        await run.startBatch(
            ["pdf"], title: "Adopting 1 skill…", command: { _ in adopt }, itemTitle: { "Adopting \($0)…" },
            summary: { done, _ in "Adopted \(done)" }, in: store, runner: runner, onSuccess: {})?
            .value
        #expect(run.question == nil)
        guard case .failed(let message) = run.phase else {
            Issue.record("the batch did not fail: \(run.phase)")
            return
        }
        #expect(message.reason == "pdf was edited after it was installed, so nothing was changed.")
        #expect(
            message.action == "Adopt this skill on its own: the app then asks before it replaces the edited files.",
            "trying the batch again fails the same way")
    }

    // MARK: - Update

    /// The Review Update sheet's model over `store`, for anthropics/skills, with its `diff` loaded.
    func reviewStore(over store: ScopeStore) -> ReviewStore {
        let review = ReviewStore(package: "anthropics/skills", store: store)
        review.preload(DesignFixtures.pdfDiff)
        return review
    }

    /// A CLI with the guard leaves an edited skill of a package `update` does not touch, so Update does not ask
    /// about it and does not force it.
    @Test(.timeLimit(.minutes(1))) func updateDoesNotAskAboutAnEditItLeavesAlone() async throws {
        await scriptScope(edited: ["commit-message"])
        await client.lines(Self.update, in: scope, [])
        await scriptScope(edited: ["commit-message"])
        let store = scopeStore(Self.guarded)
        let review = reviewStore(over: store)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false
        await review.requestUpdate(with: run, in: store, runner: runner) { closed = true }?.value
        #expect(review.overwriteQuestion == nil && closed)
        #expect(await mutations() == [["update", "--", "anthropics/skills"]])
    }

    /// An edited skill of the package it updates is asked about, alone, and the yes forces exactly it.
    @Test(.timeLimit(.minutes(1))) func updateAsksAboutAnEditedSkillOfItsOwnPackage() async throws {
        await scriptScope(edited: ["commit-message", "pdf"])
        await client.lines(Self.update, in: scope, [])
        await scriptScope(edited: ["commit-message"])
        let store = scopeStore(Self.guarded)
        let review = reviewStore(over: store)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        var closed = false
        await review.requestUpdate(with: run, in: store, runner: runner) { closed = true }?.value
        let question = try #require(review.overwriteQuestion)
        #expect(question.run == .updateOwn && question.forced == ["pdf"])
        #expect(question.restores == [LockRestore(skill: "pdf", reason: .changed, message: "")])
        #expect(question.title == "Update and replace edited files?")
        #expect(
            question.message
                == "Changed on disk: pdf.\n\nUpdate replaces the edited files with the version skills.lock pins, "
                + "and removes a skill the new version no longer has. Your changes are not kept; copy them first if "
                + "you need them.")
        #expect(await mutations().isEmpty)
        await review.confirmUpdate(question, with: run, in: store, runner: runner) { closed = true }?.value
        #expect(closed && run.phase == .succeeded)
        #expect(await mutations() == [["update", "--force=pdf", "--", "anthropics/skills"]])
    }

    /// An older CLI replaces every skill that differs from the lock, so there Update still asks about all of them
    /// and sends no flag.
    @Test(.timeLimit(.minutes(1))) func updateWithAnOlderCLIAsksAboutTheWholeScope() async throws {
        await scriptScope(edited: ["commit-message"])
        await client.lines(Self.update, in: scope, [])
        await scriptScope()
        let store = scopeStore(Self.old)
        let review = reviewStore(over: store)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        await review.requestUpdate(with: run, in: store, runner: runner) {}?.value
        let question = try #require(review.overwriteQuestion)
        #expect(question.run == .update && question.forced == ["commit-message"])
        await review.confirmUpdate(question, with: run, in: store, runner: runner) {}?.value
        #expect(await mutations() == [["update", "--", "anthropics/skills"]])
    }

    // MARK: - Whether the CLI has the flag

    static let found = Locator(bundled: URL(fileURLWithPath: "/fake/skillcask")) { _ in true }
    static let guardedHelp = """
        Install exactly what skills.lock pins

        Usage: skillcask install [OPTIONS]

        Options:
              --frozen                   Fail instead of updating skills.lock
              --force[=<SKILL>...]       Replace skills modified after skillcask installed them
        """

    /// An app that locates its CLI on `boot()`: one that reports `version` and answers `install --help` with
    /// `help` (nil: the probe fails).
    func bootedApp(version: String = "skillcask 0.15.0 (abc)\n", help: String?) async -> AppStore {
        await client.script(.version, in: .personal, .result(stdout: version, exit: 0, lines: []))
        if let help {
            await client.script(.installHelp, in: .personal, .result(stdout: help, exit: 0, lines: []))
        }
        let defaults = UserDefaults(suiteName: "ModifiedGuardTests-\(UUID().uuidString)") ?? .standard
        let settings = SettingsStore(defaults: defaults)
        settings.remember(project: scope.root)
        let client = client
        let app = AppStore(
            settings: settings, locator: Self.found, makeClient: { _ in client }, folderExists: { _ in true })
        await app.boot()
        app.selectedScope = scope
        return app
    }

    /// The binary is asked, its version is not: a build whose help lists the flag gets `--force=` from the first
    /// run on, in every scope, though it reports the release before the guard.
    @Test(.timeLimit(.minutes(1))) func aCLIWhoseHelpListsTheFlagIsSentIt() async throws {
        let app = await bootedApp(help: Self.guardedHelp)
        #expect(app.capabilities?.version == Version(0, 15, 0))
        #expect(app.capabilities?.supports(.force) == true)
        #expect(app.store(for: .personal)?.capabilities.supports(.force) == true)
        await scriptScope(edited: ["commit-message"])
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        await app.confirmSync(try #require(app.syncQuestion), runner: runner)?.value
        #expect(await mutations() == [["install", "--force=commit-message"]])
    }

    /// A CLI whose help does not list the flag, whatever version it reports, is one from before the guard: the
    /// plain command, and Update asks about the whole scope, since that CLI replaces every edited skill.
    @Test(.timeLimit(.minutes(1))) func aCLIWhoseHelpLacksTheFlagIsTreatedAsOlder() async throws {
        let app = await bootedApp(
            version: "skillcask 99.0.0 (abc)\n", help: "Usage: skillcask install [OPTIONS]\n\n      --frozen  Fail\n")
        #expect(app.capabilities?.supports(.force) == false)
        await scriptScope(edited: ["commit-message"])
        await client.lines(Self.update, in: scope, [])
        await scriptScope()
        let store = try appStore(of: app)
        let review = reviewStore(over: store)
        let runner = ActionRunner(queue: app.queue)
        let run = SheetRun()
        await review.requestUpdate(with: run, in: store, runner: runner) {}?.value
        let question = try #require(review.overwriteQuestion, "an edit of another package went unasked")
        #expect(question.run == .update && question.forced == ["commit-message"])
        await review.confirmUpdate(question, with: run, in: store, runner: runner) {}?.value
        #expect(await mutations() == [["update", "--", "anthropics/skills"]])
    }

    /// A probe that fails (or times out, which is a failure of the read) means no flag, and the app is ready all
    /// the same.
    @Test(.timeLimit(.minutes(1))) func aFailedProbeMeansNoFlag() async throws {
        let app = await bootedApp(help: nil)
        #expect(app.isReady && app.capabilities?.supports(.force) == false)
        let probes: [[String]] = await client.invocations.map(\.argv)
        #expect(probes.prefix(2) == [["--version"], ["install", "--help"]], "asked once, next to the version")
        await client.script(.installHelp, in: .personal, .result(stdout: Self.guardedHelp, exit: 2, lines: []))
        let help = try Invocation(.installHelp, in: .personal, capabilities: Self.old)
        #expect(await client.knowsForce(via: help) == false, "only exit 0 answers")
    }

    // MARK: - The refusal and what is on screen

    /// A banner an earlier failure left goes when a run is refused: its Retry would run the refused run, and after
    /// Cancel nothing.
    @Test(.timeLimit(.minutes(1))) func aRefusalClearsTheBannerOfAnEarlierFailure() async throws {
        await scriptScope()
        await client.script(
            Self.sync, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptScope()
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        #expect(runner.banner != nil && runner.failedSync === store)
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        await app.sync(store, runner: runner)?.value
        #expect(app.syncQuestion?.run == .refused)
        #expect(runner.banner == nil, "the network failure's banner outlived the run it could retry")
        app.cancelSync(runner: runner)
        #expect(runner.banner == nil && runner.failedSync == nil && runner.refusedRun == nil)
        #expect(await mutations() == [["install"], ["install"]])
    }

    /// An integrity banner stays until dismissed: a refused run leaves it up, and so does the yes to its question,
    /// whose run ends beside it.
    @Test(.timeLimit(.minutes(1))) func theYesToARefusedRunKeepsAnIntegrityBanner() async throws {
        await scriptScope()
        await client.script(
            Self.sync, in: scope,
            .error(.failed(code: .integrity, message: "acme/pdf: hash mismatch", hint: nil, stderr: "")))
        await scriptScope()
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let integrity = try #require(runner.banner)
        #expect(integrity.isIntegrity)

        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion, "the refusal did not ask")
        #expect(runner.banner == integrity, "the refusal took the integrity banner down")

        await client.lines(Self.sync, in: scope, ["installed pdf (acme/pdf 1.0.0)"])
        await scriptScope()
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install"], ["install"], ["install", "--force=pdf"]])
        #expect(runner.banner == integrity, "the yes took the integrity banner down")
        #expect(runner.toast?.tone == .success)
        runner.dismissBanner()
        #expect(runner.banner == nil)
    }

    /// Exit 6 is not the last word: the checks behind the guard (`requires`, exit 4; the downloads, exit 3) run
    /// only in the forced run, whose failure is reported like any other and asks nothing more.
    @Test(.timeLimit(.minutes(1))) func theForcedRunCanStillFail() async throws {
        for code in [ExitCode.integrity, .network] {
            let client = FakeCLIClient()
            let suite = ModifiedGuardTests(client: client)
            await suite.scriptScope()
            await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
            await suite.scriptScope(edited: ["pdf"])
            let app = suite.makeApp(Self.guarded)
            let store = try suite.appStore(of: app)
            let runner = ActionRunner(queue: app.queue)
            await app.sync(store, runner: runner)?.value
            let question = try #require(app.syncQuestion, "the refusal did not ask")

            await client.script(
                Self.sync, in: scope, .error(.failed(code: code, message: "acme/pdf: no", hint: nil, stderr: "")))
            await suite.scriptScope(edited: ["pdf"])
            await app.confirmSync(question, runner: runner)?.value
            #expect(await suite.mutations() == [["install"], ["install", "--force=pdf"]])
            #expect(app.syncQuestion == nil && runner.refusedRun == nil, "\(code): asked again")
            #expect(runner.toast == nil && runner.banner?.isIntegrity == (code == .integrity))
            #expect(runner.activity.first?.ending == .failed(code))
        }
    }

    /// Exit 6 says the CLI has the guard also when its list does not read: the banner sends the user to Sync, and
    /// the yes to Sync's question then reaches the CLI as `--force=`.
    @Test(.timeLimit(.minutes(1))) func anUnreadRefusalStillTeachesTheFlag() async throws {
        await scriptScope()
        await client.script(
            Self.sync, in: scope,
            .error(.failed(code: .modified, message: "some skills were edited", hint: nil, stderr: "")))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.old)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        #expect(app.syncQuestion == nil && runner.refusedRun == nil, "a list that does not read asks nothing")
        #expect(runner.banner?.action == ErrorCopy.modifiedUnreadAction)
        #expect(store.capabilities.supports(.force) && app.capabilities?.supports(.force) == true)

        await scriptScope(edited: ["pdf"])
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion, "Sync did not ask about the edited skill")
        #expect(question.forced == ["pdf"])
        await client.lines(Self.sync, in: scope, ["installed pdf (acme/pdf 1.0.0)"])
        await scriptScope()
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install"], ["install", "--force=pdf"]])
    }

    /// After the yes the refusal is answered at once: asking again before the new run's task has started shows
    /// no second question and no banner.
    @Test(.timeLimit(.minutes(1))) func theQuestionDoesNotComeBackAfterTheYes() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        let rerun: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(runner.refusedRun == nil, "the refusal waited for the new run's task")
        app.askRefused(runner: runner)
        #expect(app.syncQuestion == nil && app.presentation == nil && runner.banner == nil)
        await rerun?.value
        app.askRefused(runner: runner)
        #expect(app.syncQuestion == nil && runner.banner == nil)
        #expect(await mutations() == [["install"], ["install", "--force=pdf"]])
    }

    /// The dialog left the screen and no button answered (a dismissal from code): nothing of the refusal is left
    /// to act on. No banner, no Retry, no second question; the next run replaces it. No deadline decides it.
    @Test(.timeLimit(.minutes(1))) func aDismissalWithoutAButtonLeavesTheRefusalInert() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        #expect(runner.refusedRun?.asked == true)
        app.closeSyncQuestion()
        #expect(app.presentation == nil && runner.banner == nil && runner.toast == nil)
        #expect(runner.failedSync == nil && runner.failedRestore == nil, "a Retry could pick the refused run up")
        let plain: Task<Void, Never>? = runner.retry()
        #expect(plain == nil, "the refused run was re-run without its question")
        let retried: Task<Void, Never>? = app.retry(runner: runner)
        #expect(retried == nil)
        app.askRefused(runner: runner)
        #expect(app.presentation == nil && runner.banner == nil, "asked a second time")
        #expect(await mutations() == [["install"]])

        // The next run replaces the leftover: the old question's yes then finds nothing.
        await scriptScope()
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        await app.sync(store, runner: runner)?.value
        #expect(runner.refusedRun == nil && runner.toast?.tone == .success)
        let late: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(late == nil, "a yes to a question of an earlier run ran")
        #expect(await mutations() == [["install"], ["install"]])
    }

    /// SwiftUI sets the binding back before the button's action runs: the yes that follows still runs, however
    /// much later it comes.
    @Test(.timeLimit(.minutes(1))) func theYesAfterTheBindingWasSetBackStillRuns() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        await client.lines(Self.sync, in: scope, [])
        await scriptScope()
        app.closeSyncQuestion()
        for _ in 0..<20 {
            await Task.yield()
        }
        #expect(runner.refusedRun != nil, "the refusal was dropped before the button's action came")
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install"], ["install", "--force=pdf"]])
        #expect(runner.toast?.tone == .success && runner.banner == nil)
        let twice: Task<Void, Never>? = app.confirmSync(question, runner: runner)
        #expect(twice == nil)
    }

    /// The same for a sheet's question: set back, its yes still runs; left unanswered, it is forgotten when the
    /// sheet's next run begins, so the yes of the gone dialog then runs nothing.
    @Test(.timeLimit(.minutes(1))) func aSheetsUnansweredQuestionEndsWithItsNextRun() async throws {
        await client.script(Self.update, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let store = scopeStore(Self.guarded)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        await run.start(
            Self.update, title: "Updating pdf…", outcome: { _ in "Updated pdf" }, in: store, runner: runner,
            onSuccess: {})?
            .value
        let question = try #require(run.question)
        #expect(question.refusedRun == "Updating pdf…")
        run.closeQuestion()
        #expect(run.question == nil && run.phase == .idle && run.failure == nil && runner.banner == nil)
        await client.lines(Self.update, in: scope, [])
        await scriptScope()
        await run.start(
            Self.update, title: "Updating pdf…", outcome: { _ in "Updated pdf" }, in: store, runner: runner,
            onSuccess: {})?
            .value
        #expect(run.phase == .succeeded)
        let late: Task<Void, Never>? = run.confirm(question)
        #expect(late == nil, "a yes to the question of an earlier run ran")
        let plain = ["update", "--", "anthropics/skills"]
        #expect(await mutations() == [plain, plain])
    }

    /// A sheet's second refusal lists what the first yes covered too, and the rerun sends exactly that list.
    @Test(.timeLimit(.minutes(1))) func aSheetsSecondQuestionListsEverythingItsRerunReplaces() async throws {
        await client.script(Self.update, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let store = scopeStore(Self.old)
        let runner = ActionRunner(queue: MutationQueue())
        let run = SheetRun()
        // Told to replace a skill, but the CLI is not known to have the flag yet: nothing is sent, so the question
        // after the refusal does not claim it either.
        await run.start(
            Self.update, title: "Updating pdf…", outcome: { _ in "Updated pdf" }, force: ["commit-message"],
            in: store, runner: runner, onSuccess: {})?
            .value
        let first = try #require(run.question)
        #expect(first.forced == ["pdf"])
        await client.script(Self.update, in: scope, .error(Self.refusal(["review-pr"])))
        await scriptScope(edited: ["pdf", "review-pr"])
        await run.confirm(first)?.value
        let second = try #require(run.question)
        #expect(second.forced == ["pdf", "review-pr"])
        await client.lines(Self.update, in: scope, [])
        await scriptScope()
        await run.confirm(second)?.value
        #expect(
            await mutations() == [
                ["update", "--", "anthropics/skills"], ["update", "--force=pdf", "--", "anthropics/skills"],
                ["update", "--force=pdf,review-pr", "--", "anthropics/skills"],
            ])
        #expect(run.phase == .succeeded)
    }

    /// The banner's Retry of a run that is no Sync sends none of the names the failed run was told to replace: that
    /// yes is as old as the failure, and a skill edited since would be replaced unasked. The CLI refuses over what
    /// is still edited, and the app asks again before it forces.
    @Test(.timeLimit(.minutes(1))) func aRetryOfAnotherRunForcesNothingUnasked() async throws {
        let remove = Invocation.Command.remove(packages: ["acme/review-pr"])
        await client.script(
            remove, in: scope, .error(.failed(code: .network, message: "no route to host", hint: nil, stderr: "")))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        let end: ActionRunner.RunEnd? = await runner.run(
            remove, title: "Removing review-pr…", failure: "Couldn’t remove review-pr.",
            outcome: { _ in "Removed review-pr" }, in: store, force: ["pdf"])
        #expect(end != .succeeded && runner.banner != nil)

        await client.script(remove, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        await app.retry(runner: runner)?.value
        let plain = ["remove", "--", "acme/review-pr"]
        let forced = ["remove", "--force=pdf", "--", "acme/review-pr"]
        #expect(await mutations() == [forced, plain], "the Retry sent the old names again")
        let question = try #require(app.syncQuestion, "the refused Retry did not ask")
        #expect(question.forced == ["pdf"] && runner.banner == nil)

        await client.lines(remove, in: scope, ["removed review-pr"])
        await scriptScope()
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [forced, plain, forced])
        #expect(runner.banner == nil && app.syncQuestion == nil)
    }

    /// The question about a refused run left the screen and no button answered: a toast says that nothing was
    /// changed and why. The refusal stays inert, and a no that still comes takes the toast down.
    @Test(.timeLimit(.minutes(1))) func aDismissalWithoutAButtonSaysWhatHappened() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        _ = try #require(app.syncQuestion)
        app.closeSyncQuestion(runner: runner)
        let toast = try #require(runner.toast, "the run ended without a word")
        #expect(toast.tone == .warning && toast.text == ErrorCopy.modifiedTitle(["pdf"]))
        #expect(toast.id == runner.activity.first?.id, "Details does not lead to the run's row")
        #expect(app.presentation == nil && runner.banner == nil && runner.refusedRun?.asked == true)
        app.closeSyncQuestion(runner: runner)
        #expect(runner.toast == toast)

        app.cancelSync(runner: runner)
        #expect(runner.toast == nil && runner.refusedRun == nil)
        #expect(await mutations() == [["install"]])
    }

    /// A yes that arrives after the binding was set back still runs, and its run's toast replaces the notice. A
    /// button that answers first leaves nothing to say.
    @Test(.timeLimit(.minutes(1))) func aLateYesReplacesTheNoticeOfADismissal() async throws {
        await scriptScope()
        await client.script(Self.sync, in: scope, .error(Self.refusal(["pdf"])))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        await app.sync(store, runner: runner)?.value
        let question = try #require(app.syncQuestion)
        app.closeSyncQuestion(runner: runner)
        #expect(runner.toast?.tone == .warning)
        await client.lines(Self.sync, in: scope, ["installed pdf (acme/pdf 1.0.0)"])
        await scriptScope()
        await app.confirmSync(question, runner: runner)?.value
        #expect(await mutations() == [["install"], ["install", "--force=pdf"]])
        #expect(runner.toast?.tone == .success)
        app.closeSyncQuestion(runner: runner)
        #expect(runner.toast?.tone == .success, "a close after the answer said something")
    }

    /// An exit 6 whose list does not read sends the user to Sync. After a run that is no Sync the banner also
    /// says to run that again, since Sync alone is not what was asked for.
    @Test(.timeLimit(.minutes(1))) func anUnreadRefusalOfAnotherRunNamesThatRunToo() async throws {
        let unread = CLIError.failed(code: .modified, message: "some skills were edited", hint: nil, stderr: "")
        await client.script(Self.update, in: scope, .error(unread))
        await scriptScope(edited: ["pdf"])
        let app = makeApp(Self.guarded)
        let store = try appStore(of: app)
        let runner = ActionRunner(queue: app.queue)
        let end: ActionRunner.RunEnd? = await runner.run(
            Self.update, title: "Updating skills…", failure: "Couldn’t update skills.", outcome: { _ in "Updated" },
            in: store)
        #expect(end != .succeeded && runner.refusedRun == nil)
        #expect(runner.banner?.action == ErrorCopy.modifiedUnreadOtherAction)
        #expect(ErrorCopy.modifiedUnreadOtherAction != ErrorCopy.modifiedUnreadAction)
    }
}
