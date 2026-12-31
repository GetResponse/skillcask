import Foundation
import Observation
import SkillcaskCore
import SkillcaskDomain

/// The window's root state: whether the CLI is usable, the scopes in the sidebar, which one is selected,
/// and one `ScopeStore` per visited scope. Lives as long as the app; never recreated on a scope switch, so
/// switching back is instant and the previous snapshot shows while it refreshes.
@MainActor @Observable public final class AppStore {
    /// Where the app stands with the binary (S13): a sheet covers everything until `.ready`.
    public enum CLIState: Hashable, Sendable {
        case locating
        case missing(searched: [String])
        case tooOld(found: Version, needs: Version)
        case ready(Capabilities)
    }

    /// One sidebar row: the scope, its name and the path shown under it (nil for the personal row, which the
    /// board draws on one line).
    public struct ScopeItem: Identifiable, Hashable, Sendable {
        public let scope: Scope
        /// "My Skills", or the project's folder name.
        public let name: String
        /// The project's `~`-abbreviated path; nil for the personal row (one line on the board).
        public let subtitle: String?
        /// A project folder has a skills.toml (else `.noManifest`, the Set Up block); always true for the
        /// personal scope here (its `init -g` state is only known from `status -g`).
        public let isSetUp: Bool
        /// The project's folder cannot be found (deleted, moved, its volume not mounted, or inside a folder the
        /// user may not open): never set up, and nothing to set up either. Always false for the personal scope.
        public let isMissing: Bool

        public var id: Scope { scope }

        public init(scope: Scope, name: String, subtitle: String?, isSetUp: Bool = true, isMissing: Bool = false) {
            self.scope = scope
            self.name = name
            self.subtitle = subtitle
            self.isSetUp = isSetUp && !isMissing
            self.isMissing = isMissing
        }
    }

    /// What the toolbar, menus, rows and detail ask the window to present over the selected scope, through
    /// `request(_:)`. `MainWindow` shows every case but `.remove` and `.sync` as a sheet through `SheetHost`
    /// (`presentedSheet`); `.remove` is the system alert of S10 (`removal`), `.sync` the confirmation in front of a
    /// Sync that replaces edited files (`syncRequest`, asked through `sync(_:runner:)`). Each case carries what its
    /// destination needs to open: Review Update (S7), Add Skill (S8), Adopt and Remove (S9, S10), Find Projects
    /// (Flow-F1 step 4).
    public enum Sheet: Identifiable, Hashable, Sendable {
        /// Review one package's update. `target` is the version the row or strip offered; nil lets `diff` choose
        /// the newest inside the range. `reviewOnly` is set when the tag moved (Q3): the sheet then never makes
        /// Update its default button.
        case update(package: String, target: String?, reviewOnly: Bool)
        /// Review every package with an update inside its range.
        case updateAll
        /// Search and add, starting from what `start` puts in the field.
        case addSkill(AddSkillStart)
        /// Adopt not-managed skills: one from a row or the detail, several from the Not managed filter.
        case adopt(skills: [String])
        /// Remove skills: a system alert, not a sheet.
        case remove(skills: [String])
        /// Sync of the whole scope when it would replace a skill changed on disk: a confirmation, not a sheet,
        /// with the question as it stood when Sync was asked for.
        case sync(SyncQuestion)
        /// Find Projects in Folder…: `projects` under `root`, then the checklist of the folders it found. App-level:
        /// the scope it is pinned to is only where the window was.
        case findProjects(root: URL)

        public var id: String {
            switch self {
            case .update(let package, let target, _): "update-\(package)-\(target ?? "")"
            case .updateAll: "update-all"
            case .addSkill(let start): "add-\(start.text ?? "")"
            case .adopt(let skills): "adopt-\(skills.joined(separator: ","))"
            case .remove(let skills): "remove-\(skills.joined(separator: ","))"
            case .sync: "sync"
            case .findProjects(let root): "find-projects-\(root.path)"
            }
        }

        /// Presented as an alert or a confirmation rather than a sheet.
        public var isAlert: Bool {
            switch self {
            case .remove, .sync: true
            case .update, .updateAll, .addSkill, .adopt, .findProjects: false
            }
        }

        /// Add Skill from the app; `query` pre-fills the field ("Find “…” in sources").
        public static func addSkill(query: String?) -> Sheet {
            .addSkill(.query(query))
        }

        /// Update… for `entry`: its package (the skill id for a package-less row), the version it offers, and
        /// review-only when its tag moved (`DetailActions.isTagMoved`).
        public static func update(for entry: SkillEntry) -> Sheet {
            .update(
                package: entry.package ?? entry.id, target: DetailActions.updateTarget(of: entry),
                reviewOnly: DetailActions.isTagMoved(entry))
        }

        /// Review one package from a place that knows no entry (Overview's Updates card): `diff` chooses.
        public static func update(package: String) -> Sheet {
            .update(package: package, target: nil, reviewOnly: false)
        }
    }

    /// What the Add Skill sheet opens with.
    public enum AddSkillStart: Hashable, Sendable {
        /// From a button or menu item of the app: the text is searched or previewed at once; nil leaves the field
        /// empty.
        case query(String?)
        /// From a link, which any web page can offer: nothing runs for its package before a click in the app.
        /// `loadsPreview` says that click was already made (Show Preview on the waiting link).
        case link(package: String, loadsPreview: Bool)

        /// What the field holds at first.
        var text: String? {
            switch self {
            case .query(let query): query
            case .link(let package, _): package
            }
        }
    }

    /// A request on screen: the sheet or alert, the scope it was asked for (pinned, so switching the sidebar or
    /// Open Recent never rebinds it), and an identity so a close clears only its own presentation.
    public struct Presentation: Identifiable, Hashable, Sendable {
        public let id: UUID
        public let sheet: Sheet
        public let scope: Scope
    }

    /// The settings the sidebar (recents) and the boot (binary path, open-at-launch) read.
    public let settings: SettingsStore
    /// The environment every child gets: the live client reads it at every spawn (through `environmentSource`),
    /// and `manifest(of:)` and `configFile()` resolve through it, so a Settings override reaches all three from the
    /// next run on. Starts from the policy given plus Settings › Advanced's table; `setEnvironmentVariables(_:)`
    /// changes it.
    public private(set) var environment: EnvironmentPolicy {
        didSet { environmentSource.policy = environment }
    }
    /// The live policy `ProcessRunner` reads; shared by reference so no client needs rebuilding.
    @ObservationIgnored private let environmentSource: EnvironmentSource
    /// The policy the app was built with, before Settings' table: a table edit rebuilds `environment` from it, so
    /// removing a row restores a base override of the same name rather than wiping it.
    @ObservationIgnored private let baseEnvironment: EnvironmentPolicy
    /// Settings' CLI-side state (S14: skills.sh in config.toml, the GitHub token); app-lifetime, so this session's
    /// sign-in survives closing the Settings window.
    public let cliSettings = CLISettingsStore()
    /// The Settings window's selected tab: shared, so Open Settings can land on the tab that helps
    /// (`showSettings(_:open:)`); ⌘, opens the one used last.
    public var settingsTab = SettingsView.Tab.general
    /// The one mutation queue of the app, shared with `ActionRunner`.
    public let queue: MutationQueue
    /// Watches the selected scope's files and refreshes it when something outside the app changes them.
    @ObservationIgnored public let liveRefresh: LiveRefresh
    private let locator: Locator
    private let makeClient: @Sendable (URL) -> any CLIClient
    private let textReader: ScopeStore.TextReader
    private let manifestExists: @Sendable (URL) -> Bool
    private let folderExists: @Sendable (URL) -> Bool

    // MARK: - State

    public private(set) var cli: CLIState = .locating
    /// Why the last boot failed, for the onboarding sheet's Details (S13).
    public private(set) var bootError: CLIError?
    /// Project roots without a skills.toml, from the last manifest check (`refreshSetUp`).
    public private(set) var notSetUp: Set<URL> = []
    /// The ones among `notSetUp` whose folder is not on disk, from the same check.
    public private(set) var missingFolders: Set<URL> = []
    public var selectedScope: Scope? {
        didSet {
            settings.lastScope = selectedScope
            // A row that reads "Folder not found" is looked for again when it is opened: the folder may be back.
            if let selectedScope, selectedScope != oldValue, item(for: selectedScope)?.isMissing == true {
                missingRecheck = Task { await refreshSetUp() }
            }
        }
    }
    /// The check a selected missing project asked for; tests await it.
    @ObservationIgnored private(set) var missingRecheck: Task<Void, Never>?
    /// Counts the manifest checks started (`refreshSetUp`), so an answer that lands after a newer check began is
    /// dropped.
    @ObservationIgnored private var setUpGeneration = 0
    /// Tests: answers the manifest check in place of the one off the main actor, so a test decides when each
    /// overlapping check ends. Nil reads the disk through `manifestExists` and `folderExists`.
    @ObservationIgnored var setUpChecker: (@Sendable ([URL]) async -> SetUpCheck)?
    /// The check started last, which the calls it replaced wait for.
    @ObservationIgnored private var setUpCheck: Task<Void, Never>?
    /// The sheet or alert on screen; see `request(_:)` and `dismiss(_:)`.
    public private(set) var presentation: Presentation? {
        didSet {
            switch presentation?.sheet {
            case nil:
                links.sheetMovedOn()
                searchAwaitingPreview = nil
            case .addSkill: links.sheetOpened()
            case .update, .updateAll, .adopt, .remove, .sync, .findProjects: break
            }
        }
    }
    /// The link that waits for the app or the user, and the one the Add Skill sheet shows (`AppStore+Links`).
    var links = LinkInbox()
    /// The open Add Skill sheet's search while its link's preview waits for a click, for Show Link Preview.
    weak var searchAwaitingPreview: SearchStore?
    /// Ends the time in which the held link may open Add Skill by itself (`LinkInbox.openingLimit`).
    @ObservationIgnored var linkDeadline: Task<Void, Never>?
    /// Whether a file panel is up, asked when the held link would open: `LinkReceiver.isBehindPanel`, set by
    /// `MainWindow` before it takes the first link. The panel is AppKit's, so no state here tells of it.
    @ObservationIgnored var isBehindPanel: @MainActor () -> Bool = { false }
    /// A detection failed and none has succeeded since: the S13 onboarding sheet stays up, also while Try Again
    /// or Locate… re-detects (`cli` is `.locating` then), until the CLI is ready.
    public private(set) var detectionFailed = false
    /// Try Again or Locate… is running: a second press while one runs is ignored, so a double click detects once.
    /// Set on the main actor before the first `await`, so two presses can never both pass the check.
    public private(set) var isRedetecting = false

    /// The S13 onboarding sheet covers the window: the CLI is missing or too old, or being re-detected
    /// after such a failure.
    public var isOnboarding: Bool {
        detectionFailed && !isReady
    }

    /// The app-update sheet or its alert is up (`AppUpdateStore.isPresenting`, mirrored by `MainWindow`): it has a
    /// presenter of its own, so this keeps a scope sheet from stacking on it.
    public var isAppUpdatePresenting = false

    /// A sheet, the Remove alert, Sync's confirmation, the onboarding sheet or the app-update sheet is up, or a
    /// Sync, a "Reinstall from lock" or a Retry is reading its scope before it asks or runs (`isDeciding`): every
    /// other request is refused and the commands that make one are disabled. A sheet opened during that read would
    /// either swallow the question or have the run start underneath it.
    public var isPresenting: Bool {
        presentation != nil || isOnboarding || isAppUpdatePresenting || isDeciding
    }

    /// A Sync, a "Reinstall from lock" or a Retry is reading its scope before it asks or runs
    /// (`decide(_:in:runner:then:)`). The runner counts that read as a run in flight (`ActionRunner.reading`), so
    /// every button a run disables is disabled; this adds the sheets and alerts (`isPresenting`), the binary
    /// (`canChangeBinary`) and the scope's sidebar row (`canRemoveFromSidebar`).
    public var isDeciding: Bool {
        deciding != nil
    }

    /// The read in flight in front of a Sync, a "Reinstall from lock" or a Retry, as the views see it: the scope
    /// it reads, and whether the banner's Retry started it. Observed, unlike `decision`, so the controls it
    /// disables are drawn disabled.
    public struct Deciding: Hashable, Sendable {
        public let scope: Scope
        public let isRetry: Bool
    }

    /// Nil while no such read is in flight.
    public private(set) var deciding: Deciding?

    /// The banner's Retry is reading its scope: the banner shows the wait on that button (`FailureBanner`).
    public var isRetrying: Bool {
        deciding?.isRetry == true
    }

    /// The presentation when it is a sheet, for `.sheet(item:)`.
    public var presentedSheet: Presentation? {
        presentation.flatMap { $0.sheet.isAlert ? nil : $0 }
    }

    /// The presentation when it is the Remove alert.
    public var removal: Presentation? {
        guard let presentation, case .remove = presentation.sheet else { return nil }
        return presentation
    }

    /// The presentation when it is the confirmation in front of Sync.
    public var syncRequest: Presentation? {
        guard let presentation, case .sync = presentation.sheet else { return nil }
        return presentation
    }

    /// The question `syncRequest` asks; nil while none is up.
    public var syncQuestion: SyncQuestion? {
        guard case .sync(let question)? = presentation?.sheet else { return nil }
        return question
    }

    /// The one entry point for a sheet or the alert, over the selected scope. Refused (false) while another is up,
    /// so a menu shortcut can never replace a running sheet or pop the alert over it, and without a scope or its
    /// store (the CLI not ready).
    @discardableResult public func request(_ sheet: Sheet) -> Bool {
        guard !isPresenting, let scope = selectedScope, store(for: scope) != nil else { return false }
        presentation = Presentation(id: UUID(), sheet: sheet, scope: scope)
        return true
    }

    /// Sync of `store`'s scope, as the toolbar, the Scope menu, the Overview's Health card and the detail header
    /// start it. `install` keeps no copy of edited files (Q15), so the scope is read again first
    /// (`decide(_:in:runner:then:)`: the snapshot on screen may be older than an edit) and then one question is
    /// asked, built from that read, or none:
    /// - from the detail header of `skill`, while Sync touches more than that skill: the header's "Sync the whole
    ///   scope?", naming every skill it puts back, the edited ones among them (`SyncQuestion.skillSync`);
    /// - a locked skill is changed on disk: "Sync and replace edited files?" (`SyncQuestion.scopeSync`);
    /// - otherwise Sync starts;
    /// - the read failed: nothing runs and the user is told (`SheetCopy.localChangesNotChecked`). Running blind
    ///   could replace an edit made since the last snapshot, the very case the read is for.
    ///
    /// The question goes up pinned to the scope and `confirmSync(_:runner:)` starts the run. Nothing was asked
    /// before the read, so the yes answers the list that was shown and no dialog follows another.
    ///
    /// Returns the task of the read and of the run it starts, if any; nil when nothing was started
    /// (`decide(_:in:runner:then:)`).
    @discardableResult public func sync(
        _ store: ScopeStore, runner: ActionRunner, of skill: SkillEntry.ID? = nil
    ) -> Task<Void, Never>? {
        decide(.sync, in: store, runner: runner) { read in
            guard read else {
                Self.notify(Self.notChecked(failure: ActionCopy.couldNotSync), through: runner)
                return nil
            }
            let snapshot = store.snapshot
            let question =
                if let skill {
                    SyncQuestion.skillSync(of: Self.entry(skill, in: snapshot), in: snapshot)
                } else {
                    SyncQuestion.scopeSync(in: snapshot)
                }
            if let question {
                self.ask(question, in: store.scope, as: .sync, runner: runner)
                return nil
            }
            return self.start(.sync, in: store, runner: runner)
        }
    }

    /// The Security tab's "Reinstall from lock" and "Install from lock" of `skill` (`install --frozen`). As Sync,
    /// it reads the scope again first and then asks once, from that read: the tab's "Reinstall … from the lock?"
    /// naming every skill the run puts back (`SyncQuestion.reinstall`), which is asked also when nothing is
    /// changed on disk. Returns as `sync(_:runner:of:)` does.
    @discardableResult public func restore(
        _ store: ScopeStore, runner: ActionRunner, of skill: SkillEntry.ID
    ) -> Task<Void, Never>? {
        decide(.restore, in: store, runner: runner) { read in
            guard read else {
                Self.notify(Self.notChecked(failure: ActionCopy.couldNotRestore), through: runner)
                return nil
            }
            let snapshot = store.snapshot
            if let question = SyncQuestion.reinstall(of: Self.entry(skill, in: snapshot), in: snapshot) {
                self.ask(question, in: store.scope, as: .restore, runner: runner)
                return nil
            }
            return self.start(.restoreFromLock, in: store, runner: runner)
        }
    }

    /// The row `skill` as `snapshot` holds it, nil when the read no longer lists it.
    private static func entry(_ skill: SkillEntry.ID, in snapshot: ScopeSnapshot?) -> SkillEntry? {
        snapshot?.entries.first { $0.id == skill }
    }

    /// The banner's Retry: a failed Sync or "Reinstall from lock" is decided as a new one is, since a skill may
    /// have been edited since it was started: the scope of the failed run is read again, then the Retry asks
    /// (`SyncQuestion.scopeSync`, `SyncQuestion.restore`) or, with nothing changed on disk, runs. Every other
    /// failed run is re-run at once and told to replace nothing (`ActionRunner.retry()`): names a question listed
    /// before the failure are not sent again, the CLI refuses over a skill that is still edited, and that refusal
    /// is asked about (`askRefused(runner:)`). When the Retry cannot run after the read,
    /// a toast says why, so the banner and its Retry stay: the read failed, another run is in flight, or the failed
    /// run is no longer the last failure. Returns as `sync(_:runner:of:)` does.
    @discardableResult public func retry(runner: ActionRunner) -> Task<Void, Never>? {
        let restores = runner.failedRestore != nil
        guard let store = runner.failedSync ?? runner.failedRestore else {
            return asking(after: runner.retry(), runner: runner)
        }
        return decide(.retry, in: store, runner: runner) { read in
            guard read else {
                Self.say(SheetCopy.localChangesNotChecked, through: runner)
                return nil
            }
            guard !runner.isRunning else {
                Self.say(SheetCopy.anotherRunInFlight, through: runner)
                return nil
            }
            guard (restores ? runner.failedRestore : runner.failedSync) === store else {
                Self.say(SheetCopy.retryNoLongerApplies, through: runner)
                return nil
            }
            let question =
                restores ? SyncQuestion.restore(in: store.snapshot) : SyncQuestion.scopeSync(in: store.snapshot)
            // Nothing is changed on disk by this read, so the new run is told to replace nothing.
            guard let question else { return self.asking(after: runner.retry(force: []), runner: runner) }
            self.ask(question, in: store.scope, as: .retry, runner: runner)
            return nil
        }
    }

    /// A read in flight in front of a Sync, a "Reinstall from lock" or a Retry: what was asked for, where, and the
    /// task of the read and of what it ends in.
    private struct Decision {
        /// What the read decides about. Also what a question was asked for (`askedSync`).
        enum Kind: Hashable {
            case sync
            case restore
            case retry
            /// A run the CLI refused over edited skills (`askRefused(runner:)`).
            case refused
        }

        let kind: Kind
        let scope: Scope
        let task: Task<Void, Never>
    }

    /// The decision in flight; nil once the scope was read (`deciding` is its observed shadow).
    @ObservationIgnored private var decision: Decision?

    /// Reads `store`'s scope (`ScopeStore.refreshBeforeReplacing()`), then calls `act` with whether the read
    /// answered; `act` asks, runs (and returns the run's task) or tells the user why it does neither.
    ///
    /// The read counts as busy everywhere a run or a presentation does: the runner holds it as a run in flight
    /// (`ActionRunner.reading`), so the toolbar, the menus, the Overview, the header and the banner's Retry are
    /// disabled and no sheet's command starts, and `isDeciding` makes `request(_:)` refuse every sheet and alert.
    /// Both end before `act` runs, so `act` can ask and start.
    ///
    /// A second request while a read is in flight: the same request (same kind, same scope: a double click) starts
    /// nothing and gets the task of the first; any other, which those disabled buttons should not let through, and
    /// any request while a run is in flight, starts nothing and a toast says that another command is running.
    /// `act` is not called when the scope left the sidebar or lost its store during the read: nothing of it is on
    /// screen to act on or to tell about.
    private func decide(
        _ kind: Decision.Kind, in store: ScopeStore, runner: ActionRunner,
        then act: @escaping @MainActor (_ read: Bool) -> Task<Void, Never>?
    ) -> Task<Void, Never>? {
        if let decision, decision.kind == kind, decision.scope == store.scope {
            return decision.task
        }
        guard decision == nil, let reading = runner.beginReading(in: store.scope) else {
            Self.say(SheetCopy.anotherRunInFlight, through: runner)
            return nil
        }
        deciding = Deciding(scope: store.scope, isRetry: kind == .retry)
        let task = Task {
            let read = await store.refreshBeforeReplacing()
            runner.endReading(reading)
            self.decision = nil
            self.deciding = nil
            guard self.isCurrent(store) else { return }
            await act(read)?.value
        }
        decision = Decision(kind: kind, scope: store.scope, task: task)
        return task
    }

    /// `store` is still the store of its scope, and the scope still in the sidebar.
    private func isCurrent(_ store: ScopeStore) -> Bool {
        hasStore(for: store.scope) && stores[store.scope] === store
    }

    /// Starts `action` in `store`. While another run is in flight (the read holds the runner, so this is a second
    /// line of defence) nothing starts and a toast says so. `force` names the edited skills the question listed
    /// and the user said yes to (`SyncQuestion.forced`); none when nothing was asked.
    private func start(
        _ action: ActionRunner.Action, in store: ScopeStore, runner: ActionRunner, force: [String] = []
    ) -> Task<Void, Never>? {
        guard !runner.isRunning else {
            Self.say(SheetCopy.anotherRunInFlight, through: runner)
            return nil
        }
        return asking(after: runner.start(action, in: store, force: force), runner: runner)
    }

    // MARK: - A run refused over edited skills (D76)

    /// `run`, then the question about it when the CLI refused it over edited skills (`askRefused(runner:)`).
    private func asking(after run: Task<Void, Never>?, runner: ActionRunner) -> Task<Void, Never>? {
        guard let run else { return nil }
        return Task {
            await run.value
            self.askRefused(runner: runner)
        }
    }

    /// Asks about the window's last run when the CLI refused it over skills edited in place (exit 6, spec D76:
    /// `ActionRunner.refusedRun`): the folders the CLI listed, and whether to replace them and run again
    /// (`SyncQuestion.refused`). It happens when a skill was edited after the read in front of a Sync, and to a
    /// run nothing asks about first when it changes the lock entry of an edited skill (a Remove after which a
    /// dependency resolves to another version). The question lists every skill the new run replaces
    /// (`ActionRunner.RefusedRun.replaces`). The yes runs the same command again with `--force=` those skills
    /// (`confirmSync(_:runner:)`), the no forgets the run: nothing is reported as a failure. Nothing when no run
    /// was refused, or its question is up already. When the question cannot be asked (another sheet is up, the
    /// scope left the sidebar), the refusal shows as the failure banner instead.
    ///
    /// Called after every run this store starts, and by the window whenever a run was refused
    /// (`ActionRunner.refusalCount`), which covers a run started elsewhere (Remove, from its alert).
    public func askRefused(runner: ActionRunner) {
        guard let refused = runner.refusedRun else { return }
        // Asked once: a question that left the screen without an answer is not put up again.
        guard !refused.asked else { return }
        let question = SyncQuestion.refused(refused.skills, confirmed: refused.force, rerunning: refused.title)
        guard isCurrent(refused.store), present(question, in: refused.store.scope, as: .refused) else {
            runner.reportRefusal()
            return
        }
        runner.markRefusalAsked()
    }

    /// The message of a run that did not start because the scope could not be read for local changes.
    nonisolated static func notChecked(failure: String) -> UserMessage {
        UserMessage(title: failure, reason: SheetCopy.localChangesNotChecked, severity: .neutral)
    }

    /// Shows `message` as the banner, unless a banner is up: that one is a failure with its own Retry, or an
    /// integrity failure that stays until dismissed, so it is left alone and a toast carries the reason.
    private static func notify(_ message: UserMessage, through runner: ActionRunner) {
        guard runner.banner == nil else {
            say(message.reason ?? message.title, through: runner)
            return
        }
        runner.outcome = .banner(message, id: UUID())
    }

    /// A warning toast beside whatever banner is up (`ActionRunner.toast`, which leaves the banner alone): a Retry
    /// that did not run keeps the failure it was asked about, and its Retry button.
    private static func say(_ text: String, through runner: ActionRunner) {
        runner.toast = ToastMessage(text: text, showsDetails: false, tone: .warning)
    }

    /// The question last asked and not answered yet, and what asked it. Kept apart from `presentation`, which
    /// SwiftUI may clear (`closeSyncQuestion()`) before the yes arrives: the yes is checked against this, so it
    /// runs whichever comes first, and once.
    @ObservationIgnored private var askedSync: (request: Presentation, kind: Decision.Kind)?

    /// Puts the confirmation up over `scope`. Asked about another scope than the selected one (the Retry of a
    /// failed run, whose banner shows in every scope, or a Sync whose scope the sidebar left during the read), the
    /// question names its scope. While a sheet or an alert is up (the onboarding or the app-update sheet came up
    /// during the read: nothing else can) it is not asked, nothing runs, and a toast says so.
    private func ask(_ question: SyncQuestion, in scope: Scope, as kind: Decision.Kind, runner: ActionRunner) {
        if !present(question, in: scope, as: kind) {
            Self.say(SheetCopy.couldNotAsk, through: runner)
        }
    }

    /// `ask` without the toast: false, and nothing changes, while a sheet or an alert is up.
    private func present(_ question: SyncQuestion, in scope: Scope, as kind: Decision.Kind) -> Bool {
        guard !isPresenting else { return false }
        let named = scope == selectedScope ? question : question.asked(in: ShellCopy.name(of: scope))
        let request = Presentation(id: UUID(), sheet: .sync(named), scope: scope)
        presentation = request
        askedSync = (request, kind)
        return true
    }

    /// The yes to `question`: closes the confirmation and starts the run in the scope it was asked for: Sync,
    /// "Reinstall from lock" or, for a question the banner's Retry asked, that Retry (`ActionRunner.retry()`, which
    /// also clears the banner). Nil, and nothing runs, when `question` is not the one last asked, was answered
    /// already, or its scope has no store any more (nothing of it is on screen to tell about). Nil too when the
    /// run cannot start any more, which a toast says: another run is in flight, or the failed run the Retry was
    /// asked about is no longer the last failure, because another run ended while the question was open
    /// (`SheetCopy.retryNoLongerApplies`).
    ///
    /// The scope is not read again here: the yes answers the list that was shown, and the run is told to replace
    /// exactly the skills that list names as changed on disk (`SyncQuestion.forced`, `--force=<skill>,…`). A CLI
    /// with the guard of spec D76 then refuses a skill edited after the read behind that list, and that refusal is
    /// asked about in turn (`askRefused(runner:)`); an older CLI replaces it, the window this confirmation leaves
    /// open there (DESIGN.md, Q15).
    @discardableResult public func confirmSync(_ question: SyncQuestion, runner: ActionRunner) -> Task<Void, Never>? {
        guard let asked = askedSync, asked.request.sheet == .sync(question) else { return nil }
        askedSync = nil
        dismiss(asked.request)
        let scope = asked.request.scope
        guard hasStore(for: scope), let store = store(for: scope) else { return nil }
        switch asked.kind {
        case .sync:
            return start(.sync, in: store, runner: runner, force: question.forced)
        case .restore:
            return start(.restoreFromLock, in: store, runner: runner, force: question.forced)
        case .refused:
            guard !runner.isRunning else {
                Self.say(SheetCopy.anotherRunInFlight, through: runner)
                return nil
            }
            // Only the refused run that was asked about is run again, with the skills its question listed.
            guard let refused = runner.refusedRun, refused.store === store, refused.replaces == question.forced
            else {
                Self.say(SheetCopy.retryNoLongerApplies, through: runner)
                return nil
            }
            return asking(after: runner.retryReplacing(question.forced), runner: runner)
        case .retry:
            // `failedSync` and `failedRestore` are nil while a run is in flight: that is not a replaced failure.
            guard !runner.isRunning else {
                Self.say(SheetCopy.anotherRunInFlight, through: runner)
                return nil
            }
            // Only the failed run that was asked about is run again; anything else is not what was confirmed.
            guard (runner.failedSync ?? runner.failedRestore) === store, question.run == Self.run(failedIn: runner)
            else {
                Self.say(SheetCopy.retryNoLongerApplies, through: runner)
                return nil
            }
            return asking(after: runner.retry(force: question.forced), runner: runner)
        }
    }

    /// The question a Retry of the runner's failed run asks: Sync's, or "Reinstall from lock"'s.
    private static func run(failedIn runner: ActionRunner) -> SyncQuestion.Run {
        runner.failedRestore != nil ? .restore : .scopeSync
    }

    /// The confirmation's Cancel: nothing runs, and a yes that comes after it runs nothing either. For the
    /// question about a refused run (`askRefused(runner:)`), `runner` also forgets that run, so nothing of it is
    /// left to report or to retry.
    public func cancelSync(runner: ActionRunner? = nil) {
        if askedSync?.kind == .refused {
            runner?.dropRefusal()
        }
        askedSync = nil
        closeSyncQuestion()
    }

    /// The confirmation left the screen (SwiftUI set its binding back, for a button or Esc): the presentation is
    /// dropped. The question stays the one last asked, so the button's own action still finds it, whenever it
    /// comes. A question about a refused run that no button answers leaves that run inert
    /// (`ActionRunner.markRefusalAsked()`), and `runner` says so in a toast
    /// (`ActionRunner.sayRefusalUnanswered()`), which a button's action that still comes takes down.
    public func closeSyncQuestion(runner: ActionRunner? = nil) {
        if let request = syncRequest {
            dismiss(request)
        }
        if askedSync?.kind == .refused {
            runner?.sayRefusalUnanswered()
        }
    }

    /// Closes the sheet or alert whose pinned scope has no store any more (the CLI went away, or the scope left
    /// the sidebar), so `isPresenting` cannot stick behind an empty sheet or an alert that never shows.
    /// `MainWindow` calls it whenever the presentation, the CLI state or the sidebar's projects change.
    /// Asks `hasStore(for:)`, not `store(for:)`: the check must not build (or bring back) a store as a side effect.
    public func dropOrphanedPresentation() {
        if let orphan = Self.orphan(presentation, hasStore: { hasStore(for: $0) }) {
            dismiss(orphan)
        }
    }

    /// `presentation` when its scope has no store; nil otherwise.
    nonisolated static func orphan(_ presentation: Presentation?, hasStore: (Scope) -> Bool) -> Presentation? {
        presentation.flatMap { hasStore($0.scope) ? nil : $0 }
    }

    /// Closes `presentation` if it is still the one on screen; a stale close (a late `onSuccess`) does nothing.
    public func dismiss(_ presentation: Presentation) {
        if self.presentation?.id == presentation.id {
            self.presentation = nil
        }
    }
    /// Where the located binary is, for Settings › General.
    public private(set) var binary: Locator.Choice?
    @ObservationIgnored private var client: (any CLIClient)?
    /// Internal, not private, so tests can leave stale stores behind a CLI that is not ready.
    @ObservationIgnored var stores: [Scope: ScopeStore] = [:]
    /// The badges of the projects not opened yet: one background `status` each (Flow-F5).
    public let summaries = ScopeSummaries()
    /// Where every scope store records the reads the user starts (S15): `ActionRunner.record(_:)`, set by `Boot`.
    @ObservationIgnored public var recordActivity: ActionRunner.ActivitySink?

    /// The live app: locates the binary on `boot()` and talks to it through `makeClient`.
    public init(
        settings: SettingsStore, queue: MutationQueue = MutationQueue(), locator: Locator = Locator(),
        environment: EnvironmentPolicy = .default, makeClient: (@Sendable (URL) -> any CLIClient)? = nil,
        textReader: @escaping ScopeStore.TextReader = ScopeStore.readText,
        manifestExists: @escaping @Sendable (URL) -> Bool = GuardedClient.manifestOnDisk,
        folderExists: @escaping @Sendable (URL) -> Bool = GuardedClient.folderOnDisk,
        liveRefresh: LiveRefresh = LiveRefresh(watcher: FSEventsWatcher())
    ) {
        self.settings = settings
        self.queue = queue
        self.liveRefresh = liveRefresh
        self.locator = locator
        let policy = Self.policy(environment, with: settings)
        let source = EnvironmentSource(policy)
        self.environment = policy
        environmentSource = source
        baseEnvironment = environment
        // The live client refuses commands a folder without skills.toml would send to a parent project, and times
        // out reads (`GuardedClient`); an injected `makeClient` (tests) is used as given.
        self.makeClient =
            makeClient ?? {
                GuardedClient(ProcessRunner(executable: $0, source: source), manifestExists: manifestExists)
            }
        self.textReader = textReader
        self.manifestExists = manifestExists
        self.folderExists = folderExists
        liveRefresh.app = self
        followToken()
    }

    /// A ready app over a known client: tests and the fixture boot skip the location and the version gate. Every
    /// project folder counts as on disk unless `folderExists` says otherwise, so sample paths need not exist.
    public init(
        settings: SettingsStore, queue: MutationQueue = MutationQueue(), client: any CLIClient,
        capabilities: Capabilities, environment: EnvironmentPolicy = .default,
        textReader: @escaping ScopeStore.TextReader = ScopeStore.readText,
        manifestExists: @escaping @Sendable (URL) -> Bool = GuardedClient.manifestOnDisk,
        folderExists: @escaping @Sendable (URL) -> Bool = { _ in true },
        liveRefresh: LiveRefresh = LiveRefresh(watcher: NoFileWatcher())
    ) {
        self.settings = settings
        self.queue = queue
        self.liveRefresh = liveRefresh
        let policy = Self.policy(environment, with: settings)
        self.environment = policy
        environmentSource = EnvironmentSource(policy)
        baseEnvironment = environment
        locator = Locator()
        makeClient = { _ in client }
        self.textReader = textReader
        self.manifestExists = manifestExists
        self.folderExists = folderExists
        self.client = client
        cli = .ready(capabilities)
        liveRefresh.app = self
        followToken()
    }

    // MARK: - Derived

    /// Personal first, then the recent projects in order (Settings).
    public var scopes: [ScopeItem] {
        [ScopeItem(scope: .personal, name: ShellCopy.personalScope, subtitle: nil)]
            + settings.recentProjects.map {
                ScopeItem(
                    scope: .project($0), name: Self.name(of: $0), subtitle: Self.subtitle(of: $0),
                    isSetUp: !notSetUp.contains($0.standardizedFileURL),
                    isMissing: missingFolders.contains($0.standardizedFileURL))
            }
    }

    /// The project rows alone, in sidebar order.
    public var projects: [ScopeItem] {
        scopes.filter { !$0.scope.isPersonal }
    }

    /// The CLI was located and passed the version gate.
    public var isReady: Bool {
        if case .ready = cli { true } else { false }
    }

    /// The located CLI's capabilities; nil until ready.
    public var capabilities: Capabilities? {
        if case .ready(let capabilities) = cli { capabilities } else { nil }
    }

    /// The selected scope's store, once the CLI is ready.
    public var selectedStore: ScopeStore? {
        selectedScope.flatMap { store(for: $0) }
    }

    /// The store of `scope`, created on first use and kept: nil until the CLI is ready.
    public func store(for scope: Scope) -> ScopeStore? {
        guard let client, let capabilities else { return nil }
        if let store = stores[scope] {
            return store
        }
        let store = ScopeStore(
            scope: scope, client: client, capabilities: capabilities, settings: settings, queue: queue,
            textReader: textReader)
        store.recordActivity = recordActivity
        store.onLearnedForce = { [weak self] in self?.learnForce() }
        store.onManifestMissing = { [weak self] in
            Task { await self?.refreshSetUp() }
        }
        store.onTokenAnswer = { [weak self, weak store] answer in
            // A store dropped with its client or its project no longer speaks for the token.
            guard let self, let store, self.stores[scope] === store else { return }
            self.cliSettings.note(answer, in: scope)
        }
        stores[scope] = store
        return store
    }

    /// Whether `scope` has, or may get, a store that belongs on screen, without building one: the CLI is ready
    /// (`store(for:)`'s guard comes first, so a store left from an old client does not count) and the scope is
    /// still in the sidebar (My Skills always is). A project removed from the sidebar has none, even though
    /// `store(for:)` would build it again.
    func hasStore(for scope: Scope) -> Bool {
        client != nil && capabilities != nil && isListed(scope)
    }

    /// My Skills, or a project in the sidebar.
    func isListed(_ scope: Scope) -> Bool {
        scope.isPersonal || scopes.contains { $0.scope == scope }
    }

    /// Whether `scope` has a skills.toml as the last manifest check saw it (`ScopeItem.isSetUp`); a scope not in
    /// the sidebar counts as set up (nothing in the window acts on it). The toolbar and the Skill and Scope menus
    /// act only on a set-up scope.
    public func isSetUp(_ scope: Scope) -> Bool {
        item(for: scope)?.isSetUp ?? true
    }

    /// The store of `scope` only when the scope was visited.
    public func visitedStore(for scope: Scope) -> ScopeStore? {
        stores[scope]
    }

    /// The sidebar badge of `scope`: its store's snapshot once visited, else its background `status` summary
    /// (red and amber rows only: `outdated` runs on an explicit Check); nil draws no badge.
    public func attention(for scope: Scope) -> Attention? {
        stores[scope]?.snapshot?.attention ?? summaries.attention[scope]
    }

    // MARK: - Settings

    /// Selects `tab`, then opens the Settings window with `open` (SwiftUI's `openSettings`), or brings it forward.
    func showSettings(_ tab: SettingsView.Tab, open: () -> Void) {
        settingsTab = tab
        open()
    }

    /// A token saved or removed in Settings ends every scope's refusal of the old one.
    private func followToken() {
        cliSettings.onTokenChanged = { [weak self] in
            for store in self?.stores.values.map({ $0 }) ?? [] {
                store.tokenChanged()
            }
        }
    }

    /// `environment` with Settings' table on top of its overrides.
    private static func policy(_ environment: EnvironmentPolicy, with settings: SettingsStore) -> EnvironmentPolicy {
        var policy = environment
        policy.overrides.merge(settings.environmentOverrides) { _, table in table }
        return policy
    }

    /// Settings › Advanced: stores the table and applies the rows the policy allows to every run that starts
    /// after this call (running ones keep the environment they started with).
    public func setEnvironmentVariables(_ rows: [SettingsStore.EnvironmentVariable]) {
        settings.environmentVariables = rows
        environment = Self.policy(baseEnvironment, with: settings)
    }

    /// The CLI's config.toml, resolved in the children's environment (Settings › Advanced, Open config.toml).
    public func configFile(base: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        CLIConfig.file(
            environment: environment.environment(from: base), home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// What the app-update check runs with (`AppUpdateStore.Context`): the ready client, where the binary was found
    /// (the bundled helper passes `SelfCheckGate` whatever it reports) and its capabilities; nil until ready.
    public var updateContext: AppUpdateStore.Context? {
        guard let client, let capabilities else { return nil }
        return AppUpdateStore.Context(client: client, binary: binary, capabilities: capabilities)
    }

    /// What Settings' own commands (skills.sh, `auth`) run with; nil until the CLI is ready.
    public var cliContext: CLISettingsStore.Context? {
        guard let client, let capabilities else { return nil }
        return CLISettingsStore.Context(client: client, capabilities: capabilities)
    }

    /// Settings › General, "Use the detected one": forgets the chosen binary and detects again (bundled, then
    /// `PATH`). The scope stores built over the old client are dropped so every later run uses the new one.
    /// Refused while a sheet or the Remove alert is up (`canChangeBinary`): it holds a store this would drop.
    public func useDetectedBinary() async {
        guard !isRedetecting, canChangeBinary else { return }
        isRedetecting = true
        defer { isRedetecting = false }
        settings.binaryPath = nil
        binary = nil
        client = nil
        stores.removeAll()
        cliSettings.forgetChecks()
        summaries.reset()
        cli = .locating
        await boot()
    }

    /// The CLI's config directory (config.toml, the personal manifest), resolved in the children's environment.
    public func configDirectory(base: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        Scope.configDirectory(
            environment: environment.environment(from: base), home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// The skills.toml the CLI reads for `scope`, resolved in the children's environment (`environment`).
    public func manifest(of scope: Scope, base: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        scope.manifest(environment: environment.environment(from: base))
    }

    /// Whether `scope` has a folder to show in Finder or open in Terminal (the toolbar's Reveal skills.toml and
    /// Open in Terminal): not a project whose folder the last check did not find, where both would do nothing.
    public func hasFolder(_ scope: Scope) -> Bool {
        item(for: scope)?.isMissing != true
    }

    /// The sidebar row of `scope`; nil when the scope is not listed.
    public func item(for scope: Scope) -> ScopeItem? {
        scopes.first { $0.scope == scope }
    }

    // MARK: - Boot

    /// Try Again (S13): detects again unless Try Again or Locate… is already running.
    public func tryAgain() async {
        guard !isRedetecting else { return }
        isRedetecting = true
        defer { isRedetecting = false }
        await boot()
    }

    /// Locate → `--version` → `Capabilities`, then the scope Settings asks for. Runs again after "Try again" or a
    /// binary path change; a ready app only re-selects.
    public func boot() async {
        if !isReady {
            await locate()
        }
        guard isReady else { return }
        await refreshSetUp()
        if selectedScope == nil {
            selectedScope = initialScope
        }
        summarizeProjects()
    }

    private func locate() async {
        cli = .locating
        bootError = nil
        switch await find(configured: settings.binaryPath) {
        case .failure(let error):
            fail(error, searched: [])
            return
        case .success(let choice):
            binary = choice
            do {
                let (client, capabilities) = try await probe(choice.url)
                self.client = client
                cli = .ready(capabilities)
                detectionFailed = false
            } catch {
                fail(error, searched: [choice.url.path])
            }
        }
    }

    /// Locate… (S13) and Settings' Choose…: `url` goes through the same locator and `--version` gate as a boot.
    /// Only a binary that passes is written to Settings (`binaryPath`) and boots the app, and the scope stores are
    /// rebuilt over it; a refused one leaves Settings and `cli` as they were. Returns why it was refused, nil when the app is ready, `.cancelled` when a detection was already
    /// running. `url` is stored as given (the symlink the user picked, not the file it resolves to), so a Homebrew
    /// upgrade that moves the Cellar target keeps working.
    /// Refused (`.cancelled`, nothing changes) while a sheet or the Remove alert is up: dropping the stores would
    /// pull the store out from under it (Settings is a window of its own, so it stays usable meanwhile).
    @discardableResult public func locate(executable url: URL) async -> CLIError? {
        guard !isRedetecting, canChangeBinary else { return .cancelled }
        isRedetecting = true
        defer { isRedetecting = false }
        let path = url.path
        switch await find(configured: path) {
        case .failure(let error):
            return error
        case .success(let choice):
            do {
                let (client, capabilities) = try await probe(choice.url)
                settings.binaryPath = path
                binary = choice
                self.client = client
                // Built over the old client: dropped so every open scope's next command runs the chosen tool.
                stores.removeAll()
                cliSettings.forgetChecks()
                summaries.reset()
                bootError = nil
                cli = .ready(capabilities)
                detectionFailed = false
            } catch {
                return error
            }
        }
        await boot()
        return nil
    }

    /// Choose… and "Use the detected one" may rebuild the stores: not while a presentation holds one, or a read
    /// in front of a run does (`isDeciding`).
    public var canChangeBinary: Bool {
        presentation == nil && !isDeciding
    }

    /// `Locator.locate` off the main actor: the file checks never block the window.
    private func find(configured: String?) async -> Result<Locator.Choice, CLIError> {
        let locator = locator
        let located: Result<Locator.Choice, CLIError> =
            await Task.detached {
                do {
                    return .success(try locator.locate(configured: configured))
                } catch let error as CLIError {
                    return .failure(error)
                } catch {
                    return .failure(.launchFailed(String(describing: error)))
                }
            }
            .value
        return located
    }

    /// `--version` through the gate on a client for `url`, then, once per binary, whether it has `--force` (spec
    /// D76): its `install --help` is asked, not its version, since a build between two releases reports the
    /// release before it. The answer is part of the app's `Capabilities`, so every scope shares it. A probe that
    /// fails or times out means no: the app then behaves as with a CLI from before the guard.
    private func probe(_ url: URL) async throws(CLIError) -> (any CLIClient, Capabilities) {
        let client = makeClient(url)
        let minimum = Capabilities(version: Capabilities.minimum)
        let probe = try Invocation(.version, in: .personal, capabilities: minimum)
        let capabilities = try await client.capabilities(via: probe)
        let help = try Invocation(.installHelp, in: .personal, capabilities: minimum)
        return (client, await client.knowsForce(via: help) ? capabilities.adding(.force) : capabilities)
    }

    /// The CLI refused a run over skills edited in place (exit 6), which only a CLI with `--force` does: the
    /// fallback for a probe that did not answer. Learned for the binary, so for the app and every scope's store.
    func learnForce() {
        guard case .ready(let capabilities) = cli, !capabilities.supports(.force) else { return }
        cli = .ready(capabilities.adding(.force))
        for store in stores.values {
            store.learnForce()
        }
    }

    private func fail(_ error: CLIError, searched: [String]) {
        bootError = error
        detectionFailed = true
        switch error {
        case .binaryMissing(let paths): cli = .missing(searched: paths)
        case .binaryIsApp(let path): cli = .missing(searched: [path])
        case .tooOld(let found, let needs): cli = .tooOld(found: found, needs: needs)
        default: cli = .missing(searched: searched)
        }
    }

    private var initialScope: Scope {
        switch settings.openAtLaunch {
        case .personal:
            return .personal
        case .lastScope:
            if let last = settings.lastScope, scopes.contains(where: { $0.scope == last }) {
                return last
            }
            return .personal
        }
    }

    // MARK: - Scopes

    /// Adds `folder` to the sidebar (first in the recents) and opens it.
    public func open(folder: URL) {
        open(folders: [folder])
    }

    /// Adds `folders` to the sidebar in their order, ahead of the other recents, and selects the first: Open
    /// Folder…, a drop on the sidebar and Find Projects' Add all come here. A folder without skills.toml shows the
    /// Set Up block once the manifest check returned. Returns that check (and the badges after it), for tests; nil
    /// (nothing added) for no folder or while the CLI is not ready, when every way in is disabled.
    @discardableResult public func open(folders: [URL]) -> Task<Void, Never>? {
        guard isReady, let first = folders.first else { return nil }
        for folder in folders.reversed() {
            settings.remember(project: folder)
        }
        selectedScope = .project(first.standardizedFileURL)
        return Task {
            await refreshSetUp()
            summarizeProjects()
        }
    }

    /// A drop on the sidebar: the directories among `urls` open as Open Folder… would (`open(folders:)`), the first
    /// selected; files, symlinks and anything not on disk are ignored. Nil (the drop is refused) when none is a
    /// directory or the CLI is not ready.
    @discardableResult public func open(
        dropped urls: [URL], isDirectory: (URL) -> Bool = AppStore.isDirectory
    ) -> Task<Void, Never>? {
        open(folders: urls.filter { $0.isFileURL && isDirectory($0) })
    }

    /// Whether `url` is a real directory on disk. A symlink to one is not (`isDirectoryKey` does not follow the last
    /// component), as the CLI refuses a symlinked project directory.
    public nonisolated static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// Which recent projects have a skills.toml, through `manifestExists` off the main actor, so the
    /// sidebar can draw the not-set-up rows and the detail the Set Up block; and, for those without one, whether
    /// the folder itself is on disk (`folderExists`), so a deleted or moved project reads "Folder not found"
    /// rather than offering Set Up. Runs on boot, after Open Folder…, after Find Projects, on ⌘R and, while a
    /// listed folder is missing, when the app becomes active or that project is selected, so a folder that is
    /// back is found; the fixture boot injects checks that never touch the disk.
    ///
    /// The callers overlap (activation, a selected missing project, ⌘R, Set Up), and a check may be slow (a
    /// folder on a volume that stopped answering): only the check started last writes its answer, and an earlier
    /// one that ends after it is dropped. A call whose check was replaced returns once the newest one has
    /// answered, so what its caller reads next (⌘R, activation) is that answer. Only folders still listed are
    /// written: a project removed from the sidebar while its check ran is not marked again.
    public func refreshSetUp() async {
        setUpGeneration += 1
        let generation = setUpGeneration
        let roots = settings.recentProjects.map(\.standardizedFileURL)
        let (manifestExists, folderExists) = (manifestExists, folderExists)
        let checker =
            setUpChecker ?? { roots in await Task.detached { SetUpCheck(roots, manifestExists, folderExists) }.value }
        let task = Task {
            let check = await checker(roots)
            guard generation == setUpGeneration else { return }
            let listed = Set(settings.recentProjects.map(\.standardizedFileURL))
            notSetUp = check.notSetUp.intersection(listed)
            missingFolders = check.missing.intersection(listed)
        }
        setUpCheck = task
        await task.value
        var seen = generation
        while seen != setUpGeneration {
            seen = setUpGeneration
            await setUpCheck?.value
        }
    }

    /// Previews: the manifest check's answer at once, without the hop off the main actor (fixture checks only).
    func preloadSetUp() {
        let check = SetUpCheck(settings.recentProjects.map(\.standardizedFileURL), manifestExists, folderExists)
        notSetUp = check.notSetUp
        missingFolders = check.missing
    }

    /// One manifest check: the roots without a skills.toml and, among them, those whose folder is gone. A folder
    /// with a skills.toml is never asked about again: it exists.
    struct SetUpCheck: Sendable {
        let notSetUp: Set<URL>
        let missing: Set<URL>

        init(notSetUp: Set<URL>, missing: Set<URL>) {
            self.notSetUp = notSetUp
            self.missing = missing
        }

        init(_ roots: [URL], _ manifestExists: (URL) -> Bool, _ folderExists: (URL) -> Bool) {
            notSetUp = Set(roots.filter { !manifestExists($0) })
            missing = notSetUp.filter { !folderExists($0) }
        }
    }

    /// Set Up (Overview-States "Folder without skills.toml"): `init` through the runner, whose refresh fills the
    /// store, then the manifest check again, so the row drops "Not set up" and the list shows "No skills yet"
    /// without a restart (Flow-F1 "Empty after Set Up"). The check runs whatever `init` said: the disk decides,
    /// also that the folder went away since the last check.
    public func setUp(_ store: ScopeStore, runner: ActionRunner) async {
        await runner.setUp(in: store)
        await refreshSetUp()
    }

    /// Drops a project from the sidebar and forgets its store and badge; the personal row cannot be removed, and
    /// neither can a project a sheet or the Remove alert is pinned to (Settings › General's Clear Recent can be
    /// pressed while the main window shows one). Returns whether it was removed.
    @discardableResult public func removeFromSidebar(_ scope: Scope) -> Bool {
        guard case .project(let url) = scope, canRemoveFromSidebar(scope) else { return false }
        settings.forget(project: url)
        missingFolders.remove(url.standardizedFileURL)
        stores.removeValue(forKey: scope)
        cliSettings.note(.forgotten, in: scope)
        summaries.forget(scope)
        if selectedScope == scope {
            selectedScope = .personal
        }
        return true
    }

    /// No presentation is pinned to `scope`, and no read in front of a run is reading it.
    public func canRemoveFromSidebar(_ scope: Scope) -> Bool {
        presentation?.scope != scope && deciding?.scope != scope
    }

    /// `projects --json -- <root>`: the folders under `root` with a skills.toml, for the Find Projects sheet.
    public func projects(under root: URL) async -> Result<[URL], CLIError> {
        guard let client, let capabilities else { return .failure(.cancelled) }
        do {
            let invocation = try Invocation(.projects(roots: [root]), in: .project(root), capabilities: capabilities)
            let document = try await client.document(ProjectsDocument.self, for: invocation)
            return .success(
                document.projects.map {
                    URL(fileURLWithPath: ($0.path as NSString).expandingTildeInPath).standardizedFileURL
                })
        } catch {
            return .failure(error)
        }
    }

    /// Starts the badge reads of My Skills and the set-up projects that have no store yet (the selected one gets
    /// its store).
    private func summarizeProjects() {
        guard let client, let capabilities else { return }
        let unopened = scopes.filter { $0.isSetUp && stores[$0.scope] == nil && $0.scope != selectedScope }
            .map(\.scope)
        summaries.summarize(unopened, client: client, capabilities: capabilities)
    }

    // MARK: - Names

    /// The sidebar name of a project: its folder name.
    public nonisolated static func name(of root: URL) -> String {
        root.lastPathComponent
    }

    /// The path under a project's name, with the home directory as `~`.
    public nonisolated static func subtitle(of root: URL) -> String {
        (root.path as NSString).abbreviatingWithTildeInPath
    }
}
