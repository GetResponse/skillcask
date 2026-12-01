import Foundation
import SkillcaskDomain
import Testing
import os

@testable import SkillcaskCore
@testable import SkillcaskUI

/// A project whose folder is not on disk is its own state, not "Not set up": the sidebar row, the Overview and its
/// buttons, the failure of a run whose folder went away, and the way back when the folder returns. And My Skills
/// before its first Set Up is not drawn as a project folder.
@Suite @MainActor struct MissingFolderTests {
    let client = FakeCLIClient()
    let capabilities = Capabilities(version: Capabilities.minimum)

    /// An app over the fake client whose folder check reads the disk, as the live app's does.
    func app(_ settings: SettingsStore) -> AppStore {
        AppStore(
            settings: settings, client: client, capabilities: capabilities, folderExists: GuardedClient.folderOnDisk)
    }

    // MARK: - The check

    @Test func theCheckTellsAMissingFolderFromOneWithoutAManifest() async throws {
        let root = try FlowTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let bare = root.appending(path: "bare")
        let gone = root.appending(path: "gone")
        let ready = root.appending(path: "ready")
        for folder in [bare, ready] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("[policy]\n".utf8).write(to: ready.appending(path: "skills.toml"))
        let settings = FlowTests.settings()
        settings.recentProjects = [bare, gone, ready]
        let app = app(settings)
        #expect(app.projects.map(\.isMissing) == [false, false, false], "nothing is marked before the check")
        await app.boot()
        #expect(app.projects.map(\.isMissing) == [false, true, false])
        #expect(app.projects.map(\.isSetUp) == [false, false, true], "a missing folder is never set up")
        #expect(app.item(for: .personal)?.isMissing == false)
        #expect(app.missingFolders == [gone.standardizedFileURL])
        let row = AppStore.ScopeItem(scope: .project(gone), name: "gone", subtitle: "", isSetUp: true, isMissing: true)
        #expect(!row.isSetUp, "whatever the manifest check said")
    }

    @Test func aFileAtTheProjectPathIsAMissingFolder() async throws {
        let root = try FlowTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "notes.txt")
        try Data("x".utf8).write(to: file)
        #expect(!GuardedClient.folderOnDisk(file) && GuardedClient.folderOnDisk(root))
    }

    /// The folder comes back (a disk mounted again, a rename undone): the next check drops "Folder not found", and
    /// offers Set Up or the project as the folder's content says.
    @Test func aFolderThatReturnsRecoversOnTheNextCheck() async throws {
        let root = try FlowTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appending(path: "project")
        let scope = Scope.project(project)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let app = app(settings)
        await app.boot()
        #expect(app.item(for: scope)?.isMissing == true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        await app.refreshSetUp()
        #expect(app.item(for: scope)?.isMissing == false && app.item(for: scope)?.isSetUp == false)
        try Data("[policy]\n".utf8).write(to: project.appending(path: "skills.toml"))
        await app.refreshSetUp()
        #expect(app.item(for: scope)?.isSetUp == true)
        try FileManager.default.removeItem(at: project)
        await app.refreshSetUp()
        #expect(app.item(for: scope)?.isMissing == true, "and goes missing again")
    }

    /// Nothing watches a folder that is not there, so coming back to the app looks for it again.
    @Test(.timeLimit(.minutes(1))) func activationLooksForTheSelectedMissingFolderAgain() async {
        let project = URL(fileURLWithPath: "/tmp/missing-folder-tests/project")
        let scope = Scope.project(project)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let onDisk = ManifestFlag()
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities, manifestExists: { _ in false },
            folderExists: { _ in onDisk.value })
        await app.refreshSetUp()
        app.selectedScope = scope
        #expect(app.item(for: scope)?.isMissing == true)
        onDisk.value = true
        await app.liveRefresh.activated()
        #expect(app.item(for: scope)?.isMissing == false)
        #expect(await client.invocations.isEmpty, "a folder without skills.toml still runs nothing")
    }

    /// Also a project that is not the selected one: its row would otherwise read "Folder not found" until ⌘R.
    @Test(.timeLimit(.minutes(1))) func activationLooksForAMissingFolderThatIsNotSelected() async {
        let project = URL(fileURLWithPath: "/tmp/missing-folder-tests/elsewhere")
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let onDisk = ManifestFlag()
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities, manifestExists: { _ in false },
            folderExists: { _ in onDisk.value })
        await app.refreshSetUp()
        app.selectedScope = .personal
        #expect(app.item(for: .project(project))?.isMissing == true)
        onDisk.value = true
        await app.liveRefresh.activated()
        #expect(app.item(for: .project(project))?.isMissing == false)
    }

    /// Activation is frequent: with every folder in place it asks the disk nothing.
    @Test(.timeLimit(.minutes(1))) func activationChecksNoFolderWhileNoneIsMissing() async {
        let settings = FlowTests.settings()
        settings.recentProjects = [URL(fileURLWithPath: "/tmp/missing-folder-tests/bare")]
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities,
            manifestExists: { _ in
                checks.withLock { $0 += 1 }
                return false
            },
            folderExists: { _ in
                checks.withLock { $0 += 1 }
                return true
            })
        await app.refreshSetUp()
        let before = checks.withLock { $0 }
        #expect(before == 2 && app.missingFolders.isEmpty)
        app.selectedScope = .personal
        await app.liveRefresh.activated()
        #expect(checks.withLock { $0 } == before)
    }

    /// Opening a row that reads "Folder not found" looks for the folder again; opening any other row does not.
    @Test(.timeLimit(.minutes(1))) func selectingAMissingProjectLooksForItAgain() async {
        let project = URL(fileURLWithPath: "/tmp/missing-folder-tests/selected")
        let scope = Scope.project(project)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let onDisk = ManifestFlag()
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities, manifestExists: { _ in false },
            folderExists: { _ in onDisk.value })
        await app.refreshSetUp()
        app.selectedScope = .personal
        #expect(app.missingRecheck == nil, "My Skills asks for no check")
        onDisk.value = true
        app.selectedScope = scope
        await app.missingRecheck?.value
        #expect(app.missingRecheck != nil && app.item(for: scope)?.isMissing == false)
    }

    /// Checks overlap (activation, a selection, ⌘R). An earlier one that answers last, here one that found no
    /// folder, does not undo what a later one found.
    @Test(.timeLimit(.minutes(1))) func aSlowEarlierCheckDoesNotOverwriteANewerOne() async {
        let project = URL(fileURLWithPath: "/tmp/missing-folder-tests/overlap").standardizedFileURL
        let scope = Scope.project(project)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let app = AppStore(settings: settings, client: client, capabilities: capabilities)
        let gate = CheckGate()
        app.setUpChecker = { _ in await gate.check() }
        let older = Task { await app.refreshSetUp() }
        await gate.wait(for: 1)
        let newer = Task { await app.refreshSetUp() }
        await gate.wait(for: 2)
        gate.answer(2, AppStore.SetUpCheck(notSetUp: [project], missing: []))
        await newer.value
        #expect(app.item(for: scope)?.isMissing == false, "the newer check found the folder")
        gate.answer(1, AppStore.SetUpCheck(notSetUp: [project], missing: [project]))
        await older.value
        #expect(app.item(for: scope)?.isMissing == false, "the older answer is dropped")
        #expect(app.missingFolders.isEmpty && app.notSetUp == [project])
    }

    /// A check that a newer one replaced returns only once that one has answered: ⌘R and activation read the row
    /// right after their check, and must not act on the state from before both.
    @Test(.timeLimit(.minutes(1))) func aReplacedCheckReturnsWithTheNewerAnswer() async {
        let project = URL(fileURLWithPath: "/tmp/missing-folder-tests/replaced").standardizedFileURL
        let scope = Scope.project(project)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let app = AppStore(settings: settings, client: client, capabilities: capabilities)
        let gate = CheckGate()
        app.setUpChecker = { _ in await gate.check() }
        let gone = AppStore.SetUpCheck(notSetUp: [project], missing: [project])
        let first = Task { await app.refreshSetUp() }
        await gate.wait(for: 1)
        gate.answer(1, gone)
        await first.value
        #expect(app.item(for: scope)?.isMissing == true)

        let older = Task {
            await app.refreshSetUp()
            return app.item(for: scope)?.isMissing
        }
        await gate.wait(for: 2)
        let newer = Task { await app.refreshSetUp() }
        await gate.wait(for: 3)
        // The older check ends first and is dropped; its call is given every turn it needs to return, were it
        // not waiting for the newer one. The gate and the store share the main actor, so the turns are in order.
        gate.answer(2, gone)
        for _ in 0..<100 {
            await Task.yield()
        }
        gate.answer(3, AppStore.SetUpCheck(notSetUp: [project], missing: []))
        await newer.value
        #expect(app.item(for: scope)?.isMissing == false)
        #expect(await older.value == false, "the older call saw the newer answer, not the state before both")
    }

    /// A project removed from the sidebar while a check that saw it is in flight is not marked again: a mark left
    /// behind would keep every activation checking folders.
    @Test(.timeLimit(.minutes(1))) func aCheckInFlightDoesNotMarkARemovedProject() async {
        let kept = URL(fileURLWithPath: "/tmp/missing-folder-tests/kept").standardizedFileURL
        let removed = URL(fileURLWithPath: "/tmp/missing-folder-tests/removed-in-flight").standardizedFileURL
        let settings = FlowTests.settings()
        settings.recentProjects = [kept, removed]
        let app = AppStore(settings: settings, client: client, capabilities: capabilities)
        let gate = CheckGate()
        app.setUpChecker = { _ in await gate.check() }
        let check = Task { await app.refreshSetUp() }
        await gate.wait(for: 1)
        #expect(app.removeFromSidebar(.project(removed)))
        gate.answer(1, AppStore.SetUpCheck(notSetUp: [kept, removed], missing: [removed]))
        await check.value
        #expect(app.missingFolders.isEmpty, "\(app.missingFolders)")
        #expect(app.notSetUp == [kept], "the answer for the folders still listed is kept")
    }

    /// The toolbar's Reveal skills.toml and Open in Terminal need a folder: both are off for a project that reads
    /// "Folder not found", and on for one that only lacks skills.toml and for My Skills.
    @Test func aMissingFolderHasNothingToRevealOrOpenInTerminal() async {
        let bare = URL(fileURLWithPath: "/tmp/missing-folder-tests/bare")
        let gone = URL(fileURLWithPath: "/tmp/missing-folder-tests/gone")
        let settings = FlowTests.settings()
        settings.recentProjects = [bare, gone]
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities, manifestExists: { _ in false },
            folderExists: { $0 != gone.standardizedFileURL })
        await app.refreshSetUp()
        #expect(!app.hasFolder(.project(gone)))
        #expect(app.hasFolder(.project(bare)) && app.hasFolder(.personal))
        #expect(app.hasFolder(.project(URL(fileURLWithPath: "/tmp/missing-folder-tests/unlisted"))))
    }

    /// A project removed while missing leaves no mark: the same path added again does not start as "Folder not
    /// found" before its check ran.
    @Test func removingAMissingProjectForgetsThatItWasMissing() async {
        let project = URL(fileURLWithPath: "/tmp/missing-folder-tests/removed")
        let scope = Scope.project(project)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities, manifestExists: { _ in false },
            folderExists: { _ in false })
        await app.refreshSetUp()
        #expect(app.item(for: scope)?.isMissing == true)
        #expect(app.removeFromSidebar(scope) && app.missingFolders.isEmpty)
        settings.remember(project: project)
        #expect(app.item(for: scope)?.isMissing == false)
    }

    /// Nothing under a missing project is watched (its parent may be the whole work folder); once the folder is
    /// back and the window follows again, its root is, so `skillcask init` in a terminal is seen.
    @Test(.timeLimit(.minutes(1))) func aFolderThatReturnsIsWatchedAgain() async throws {
        let root = try FlowTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appending(path: "project")
        let canonical = WatchPlan.canonical(project.standardizedFileURL.path)
        let settings = FlowTests.settings()
        settings.recentProjects = [project]
        let watcher = FakeWatcher()
        let app = AppStore(
            settings: settings, client: client, capabilities: capabilities, folderExists: GuardedClient.folderOnDisk,
            liveRefresh: LiveRefresh(watcher: watcher, debounce: .zero))
        await app.refreshSetUp()
        app.selectedScope = .project(project)
        await app.missingRecheck?.value
        app.liveRefresh.attach()
        defer { app.liveRefresh.detach() }
        #expect(watcher.roots?.contains { $0 == canonical || $0.hasPrefix(canonical + "/") } == false)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        await app.liveRefresh.activated()
        #expect(app.item(for: .project(project))?.isMissing == false)
        app.liveRefresh.follow()
        #expect(watcher.roots?.contains(canonical) == true, "\(watcher.roots ?? [])")
    }

    // MARK: - What the window says

    @Test func theRowSaysFolderNotFoundInThePathsPlace() {
        #expect(ShellCopy.rowState(isSetUp: true, isMissing: false) == nil)
        #expect(ShellCopy.rowState(isSetUp: false, isMissing: false) == "Not set up")
        #expect(ShellCopy.rowState(isSetUp: false, isMissing: true) == "Folder not found")
    }

    @Test func theOverviewOfAMissingFolderIsItsOwnState() {
        func state(_ snapshot: ScopeSnapshot?, _ presentation: Presentation, isMissing: Bool) -> OverviewState {
            OverviewState.resolve(
                snapshot: snapshot, presentation: presentation, isSetUp: false, isMissing: isMissing,
                isPersonal: false, hasProjects: true)
        }
        #expect(state(nil, .noManifest, isMissing: true) == .folderMissing)
        #expect(state(nil, .loading, isMissing: true) == .folderMissing)
        #expect(state(DesignFixtures.api, .ready, isMissing: true) == .folderMissing, "an old snapshot is not shown")
        #expect(state(nil, .noManifest, isMissing: false) == .notSetUp)
        #expect(OverviewState.folderMissing.strip().sentence == "Folder not found")
        #expect(OverviewState.folderMissing.strip().segments.first?.dot == .notSetUp)
    }

    /// No Set Up for a folder that is not there: `init` has nowhere to write.
    @Test func theMissingFolderBlockOffersOpenFolderAndRemoveButNoSetUp() {
        let block = SetUpBlock.folderMissing(path: "~/work/api")
        #expect(block.actions == [.openFolder, .removeFromSidebar])
        #expect(block.title == "Folder not found")
        #expect(
            EmptyCopy.plain(block.body)
                == "~/work/api can’t be found or opened: it may have been moved, renamed or deleted, or its disk is "
                + "not connected. Put it back, or open the folder from where it is now.")
        #expect(block.body.hasPrefix("`~/work/api`"), "the path is drawn in mono")
        #expect(EmptyCopy.folderMissingBody(path: "a`b").hasPrefix("a`b can"), "a backtick in the path ends no run")
    }

    @Test func aProjectWithoutAManifestKeepsItsSetUpBlock() {
        let block = SetUpBlock.notSetUp(.project(at: "/p/app"), manifest: "/p/app/skills.toml")
        #expect(block.actions == [.setUp, .removeFromSidebar])
        #expect(block.title == EmptyCopy.notSetUpTitle && block.body == EmptyCopy.notSetUpBody(agents: []))
    }

    // MARK: - A run whose folder went away

    @Test func aMissingFolderIsNotBlamedOnTheToolsPath() {
        let path = NSHomeDirectory() + "/work/api"
        let message = ErrorCopy.message(
            for: .folderMissing(path: path, reason: "Operation not permitted"), title: "Couldn’t set up api.")
        #expect(message.title == "Couldn’t set up api.")
        #expect(message.reason == "This project’s folder can’t be found or opened.")
        #expect(message.action == "Put it back at ~/work/api, or remove the project from the sidebar.")
        #expect(message.monoFragment == "~/work/api" && message.remedy == nil && message.severity == .error)
        #expect(message.details == "Operation not permitted", "Details tell not found from not permitted")
        let launch = ErrorCopy.message(for: .launchFailed("Permission denied"))
        #expect(launch.action == ErrorCopy.launchFailedAction, "a tool that cannot start still points at Settings")
        #expect(message.action != launch.action)
    }

    /// My Skills runs in the home folder: no project to name and no sidebar row to remove.
    @Test func aMissingHomeFolderIsNotCalledAProject() {
        let home = Scope.personal.root.path
        let message = ErrorCopy.message(for: .folderMissing(path: home, reason: "No such file or directory"))
        #expect(message.title == "Your home folder can’t be found or opened.")
        #expect(message.action == "Check that it is available, then try again.")
        #expect(message.details == "No such file or directory" && message.remedy == nil)
        for word in ["project", "sidebar"] {
            let text = message.title + " " + (message.action ?? "")
            #expect(!text.localizedCaseInsensitiveContains(word), "\(word)")
        }
        let project = ErrorCopy.message(for: .folderMissing(path: home + "/work/api", reason: ""))
        #expect(project.title == ErrorCopy.folderMissingTitle && project.details == nil)
    }

    /// The folder goes away between the check and Set Up: the banner names the folder, the run is recorded as not
    /// run, and the row and the Overview turn to "Folder not found" without another refresh.
    @Test(.timeLimit(.minutes(1))) func aFolderGoneBeforeSetUpRunsEndsInFolderNotFound() async throws {
        let root = try FlowTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = Scope.project(root)
        let settings = FlowTests.settings()
        settings.recentProjects = [root]
        let app = app(settings)
        await app.boot()
        #expect(app.item(for: scope)?.isMissing == false && app.item(for: scope)?.isSetUp == false)
        try FileManager.default.removeItem(at: root)
        // What `ProcessRunner` answers when the working directory is gone (`ProcessRunnerTests`).
        await client.script(
            .initialize, in: scope, .error(.folderMissing(path: root.path, reason: "No such file or directory")))
        let runner = ActionRunner(queue: app.queue)
        let store = try #require(app.store(for: scope))
        await app.setUp(store, runner: runner)
        #expect(runner.banner?.reason == ErrorCopy.folderMissingTitle)
        // Retry would run `init` in the same missing folder: the banner does not offer it.
        #expect(runner.banner.map(FailureBanner.showsRetry) == false)
        // The run printed nothing: the Activity row's Details and Copy show what the system said.
        let entry = try #require(runner.activity.first)
        #expect(ActivityCopy.transcriptLines(of: entry) == ["No such file or directory"])
        #expect(ActivityCopy.copyText(of: entry).contains("No such file or directory"))
        #expect(runner.banner?.action?.contains("Settings") == false)
        #expect(runner.activity.first?.ending == .notRun)
        #expect(app.item(for: scope)?.isMissing == true)
    }

    // MARK: - My Skills before its first Set Up

    /// Its own words, the file `init --global` writes, and Set Up alone: Remove from Sidebar does nothing for the
    /// personal scope.
    @Test func myNotSetUpSkillsAreNotCalledAFolderAndCannotBeRemoved() {
        let block = SetUpBlock.notSetUp(.personal, manifest: "~/.config/skillcask/skills.toml")
        #expect(block.actions == [.setUp])
        #expect(block.title == "My Skills isn’t set up yet")
        #expect(
            EmptyCopy.plain(block.body)
                == "Set Up creates ~/.config/skillcask/skills.toml for your personal skills. Nothing is downloaded.")
        for word in ["folder", "project"] {
            #expect(!(block.title + block.body).localizedCaseInsensitiveContains(word), "\(word)")
        }
    }

    /// Nothing to search, sort or filter before the first Set Up; a loading or failed scope keeps its controls.
    @Test func theListHasNoControlsOverAScopeNeverSetUp() {
        #expect(!ListState.showsControls(snapshot: nil, presentation: .noManifest))
        #expect(ListState.showsControls(snapshot: nil, presentation: .loading))
        #expect(ListState.showsControls(snapshot: nil, presentation: .error(.noDocument)))
        #expect(ListState.showsControls(snapshot: DesignFixtures.personal, presentation: .ready))
        #expect(ListState.showsControls(snapshot: DesignFixtures.personal, presentation: .noManifest))
    }

    // MARK: - Fixtures

    /// The states the previews draw: My Skills as the CLI answers before `init --global`, and infra-playbooks with
    /// its folder gone.
    @Test(.timeLimit(.minutes(1))) func theFixtureBootDrawsBothStates() async throws {
        let first = Boot.fixtures(selecting: .personal, selection: nil, personalSetUp: false)
        let personal = try #require(first.app.store(for: .personal))
        #expect(personal.presentation == .noManifest && personal.snapshot == nil)
        await personal.refresh()
        #expect(personal.presentation == .noManifest && personal.snapshot == nil, "a refresh keeps it not set up")
        let overview = OverviewState.resolve(
            snapshot: personal.snapshot, presentation: personal.presentation, isSetUp: true, isPersonal: true,
            hasProjects: false)
        #expect(overview == .notSetUp)

        let infra = Boot.infraScope.root
        let gone = Boot.fixtures(selecting: Boot.infraScope, selection: nil, folderExists: { $0 != infra })
        gone.app.preloadSetUp()
        #expect(gone.app.projects.map(\.isMissing) == [false, false, true])
        #expect(Boot.fixtures().app.projects.map(\.isMissing) == [false, false, false])
    }
}

/// Holds each overlapping manifest check of a test until the test answers it, by call number: no thread waits.
/// On the main actor, like the store, so every step of a test runs in one order.
@MainActor final class CheckGate {
    private var pending: [CheckedContinuation<AppStore.SetUpCheck, Never>] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// A check: suspends until `answer(_:_:)` names it.
    func check() async -> AppStore.SetUpCheck {
        await withCheckedContinuation { continuation in
            pending.append(continuation)
            let ready = waiters.filter { $0.count <= pending.count }
            waiters.removeAll { $0.count <= pending.count }
            for waiter in ready {
                waiter.continuation.resume()
            }
        }
    }

    /// Returns once `count` checks have started.
    func wait(for count: Int) async {
        guard pending.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    /// Ends check number `call` (from 1, in the order they started) with `check`.
    func answer(_ call: Int, _ check: AppStore.SetUpCheck) {
        pending[call - 1].resume(returning: check)
    }
}
